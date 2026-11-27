import Foundation

public protocol EmailExtracting: Sendable {
    func extract(_ message: EmailMessage) async throws -> Extraction
}
extension ClaudeExtractor: EmailExtracting {}

public struct PipelineProgress: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case filtering
        case analyzing(done: Int, total: Int)
    }
    public let account: String
    public let phase: Phase
}

public struct PipelineSummary: Equatable, Sendable {
    public var screened = 0
    public var candidates = 0
    public var analyzed = 0
    public var jobRelated = 0
    public var failed = 0
    /// Why the most recent failure happened, for the status line.
    public var lastFailure: String?
    public var backfilledMessages = 0
}

/// Pre-filter → full-body fetch (candidates only) → Claude extraction → cache. Idempotent: every message is processed once.
public actor ExtractionPipeline {
    public static let maxAttempts = 3
    /// This many outage failures in a row ends the run; the rest wait for the next sync.
    static let outageLimit = 5
    /// This many rejected requests with no success means the settings or account are wrong, not the emails.
    static let rejectionLimit = 3

    /// What an extraction failure says about whose fault it was. Only an email's own failures use up its attempts.
    enum FailureKind: Equatable {
        case cancelled
        /// Network, rate limit, server or permission trouble: any email would have failed.
        case outage
        /// HTTP 400: either this email or the setup. Which one depends on whether other emails get through.
        case rejected
        case email
    }

    static func failureKind(_ error: Error) -> FailureKind {
        switch error {
        case is CancellationError: .cancelled
        case let e as URLError: e.code == .cancelled ? .cancelled : .outage
        case let e as HTTPError where e.isRateLimit || [401, 403, 408].contains(e.status) || e.status >= 500: .outage
        case ExtractionError.api(let status, _) where status == 408 || status == 429 || status >= 500: .outage
        case ExtractionError.api(400, _): .rejected
        default: .email
        }
    }

    private let store: RadarStore
    private let makeClient: @Sendable (String) -> GmailClient
    private let extractor: any EmailExtracting
    private let model: String
    private let concurrency: Int
    private var running: Set<String> = []

    public init(store: RadarStore, makeClient: @escaping @Sendable (String) -> GmailClient,
                extractor: any EmailExtracting, model: String, concurrency: Int = 3) {
        self.store = store
        self.makeClient = makeClient
        self.extractor = extractor
        self.model = model
        self.concurrency = concurrency
    }

    public func run(account: String, progress: @escaping @Sendable (PipelineProgress) -> Void = { _ in }) async throws -> PipelineSummary {
        guard running.insert(account).inserted else { return PipelineSummary() }
        defer { running.remove(account) }
        let report: @Sendable (PipelineProgress.Phase) -> Void = { progress(PipelineProgress(account: account, phase: $0)) }
        var summary = PipelineSummary()

        // 1. Local pre-filter (oldest first, so a thread's first job email unlocks its replies).
        report(.filtering)
        var jobThreads = try await store.jobThreadIDs(account: account)
        let unprocessed = try await store.unprocessedMessages(account: account)
        // Verdicts are saved in batches: one transaction per message is slow on a big first sync.
        var verdicts: [(message: EmailMessage, result: PrefilterResult)] = []
        for m in unprocessed {
            let result = PreFilter.evaluate(m, jobThreads: jobThreads)
            verdicts.append((m, result))
            if verdicts.count == 200 {
                try Task.checkCancellation()
                try await store.recordPrefilters(verdicts)
                verdicts.removeAll(keepingCapacity: true)
            }
            summary.screened += 1
            if result.isCandidate { summary.candidates += 1; jobThreads.insert(m.threadId) }
        }
        try await store.recordPrefilters(verdicts)

        // 2+3. Download full bodies and extract, a few at a time.
        let pending = try await store.pendingExtraction(account: account, maxAttempts: Self.maxAttempts)
        let client = makeClient(account)
        let extractor = self.extractor
        let total = pending.count
        var done = 0
        var outagesInARow = 0
        // Rejections seen before anything succeeded: not yet known whether to blame the email.
        var unexplained: [(id: String, reason: String)] = []

        try await withThrowingTaskGroup(of: (EmailMessage, Result<Extraction, Error>).self) { group in
            var iterator = pending.makeIterator()
            func next() {
                guard let m = iterator.next() else { return }
                group.addTask {
                    do {
                        var full = m
                        if !m.hasFullBody {
                            let fetched = EmailMessage(gmail: try await client.message(id: m.id, format: .full), account: account)
                            full.bodyText = fetched.bodyText ?? m.snippet
                            full.calendarText = fetched.calendarText
                            full.hasCalendarInvite = m.hasCalendarInvite || fetched.hasCalendarInvite
                            full.replyTo = fetched.replyTo ?? m.replyTo
                        }
                        return (full, .success(try await extractor.extract(full)))
                    } catch let e as OAuthError {
                        throw e   // stop: the account needs re-auth
                    } catch let e as ExtractionError where e.isConfigurationError {
                        throw e   // stop the run without using up anyone's retry attempts
                    } catch {
                        if Task.isCancelled || Self.failureKind(error) == .cancelled { throw CancellationError() }
                        return (m, .failure(error))
                    }
                }
            }
            for _ in 0..<concurrency { next() }
            while let (message, result) = try await group.next() {
                try Task.checkCancellation()   // nothing may be written once the account is being removed
                done += 1
                switch result {
                case .success(let extraction):
                    try await store.upsert([message])   // persist the downloaded body
                    try await store.recordExtraction(account: account, id: message.id, extraction: extraction, model: model)
                    summary.analyzed += 1
                    if extraction.isJobRelated { summary.jobRelated += 1 }
                    outagesInARow = 0
                    // The setup works, so the earlier rejections were about those emails.
                    try await recordFailures(unexplained, account: account, countsAsAttempt: true)
                    unexplained = []
                case .failure(let error):
                    summary.failed += 1
                    summary.lastFailure = error.localizedDescription
                    let failure = (id: message.id, reason: error.localizedDescription)
                    switch Self.failureKind(error) {
                    case .rejected where summary.analyzed == 0:
                        unexplained.append(failure)
                        if unexplained.count >= Self.rejectionLimit {
                            try await recordFailures(unexplained, account: account, countsAsAttempt: false)
                            throw error
                        }
                    case .outage:
                        try await recordFailures([failure], account: account, countsAsAttempt: false)
                        outagesInARow += 1
                        if outagesInARow >= Self.outageLimit { throw error }
                    case .rejected, .email, .cancelled:
                        try await recordFailures([failure], account: account, countsAsAttempt: true)
                        outagesInARow = 0
                    }
                }
                report(.analyzing(done: done, total: total))
                next()
            }
        }
        try await recordFailures(unexplained, account: account, countsAsAttempt: false)
        try await backfillThreads(account: account, client: client, summary: &summary)
        return summary
    }

    private func recordFailures(_ failures: [(id: String, reason: String)], account: String, countsAsAttempt: Bool) async throws {
        for f in failures {
            try await store.recordExtractionFailure(account: account, id: f.id, error: f.reason, countsAsAttempt: countsAsAttempt)
        }
    }

    /// Fetch each job thread's message list once (headers only) so my replies — and recruiter replies the
    /// inbox query missed — are known. New messages are screened on the next run.
    private func backfillThreads(account: String, client: GmailClient, summary: inout PipelineSummary) async throws {
        let threads = try await store.threadsNeedingBackfill(account: account)
        for id in threads {
            try Task.checkCancellation()
            // A deleted thread has nothing to add; still mark it done so it can't fail every later run.
            let thread = try await GmailClient.ifExists { try await client.thread(id: id, format: .metadata) }
            let messages = (thread?.messages ?? []).map { EmailMessage(gmail: $0, account: account) }
                .filter { !$0.isDiscarded }
            summary.backfilledMessages += try await store.upsert(messages)
            try await store.markThreadBackfilled(account: account, threadID: id)
        }
    }
}
