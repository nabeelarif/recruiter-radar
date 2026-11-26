import Foundation

public protocol EmailExtracting: Sendable {
    func extract(_ message: EmailMessage) async throws -> Extraction
}
extension ClaudeExtractor: EmailExtracting {}

public struct PipelineProgress: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case filtering
        case downloading(done: Int, total: Int)
        case analyzing(done: Int, total: Int)
        case finished(PipelineSummary)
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
    public var backfilledMessages = 0
    public var newJobMessages: [ExtractedMessage] = []
}

/// Pre-filter → full-body fetch (candidates only) → Claude extraction → cache. Idempotent: every message is processed once.
public actor ExtractionPipeline {
    public static let maxAttempts = 3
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
        for m in unprocessed {
            let result = PreFilter.evaluate(m, jobThreads: jobThreads)
            try await store.recordPrefilter(m, result: result)
            summary.screened += 1
            if result.isCandidate { summary.candidates += 1; jobThreads.insert(m.threadId) }
        }

        // 2+3. Download full bodies and extract, a few at a time.
        let pending = try await store.pendingExtraction(account: account, maxAttempts: Self.maxAttempts)
        let client = makeClient(account)
        guard !pending.isEmpty else {
            try await backfillThreads(account: account, client: client, summary: &summary)
            report(.finished(summary))
            return summary
        }
        let extractor = self.extractor
        let total = pending.count
        var done = 0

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
                        return (m, .failure(error))
                    }
                }
            }
            for _ in 0..<concurrency { next() }
            while let (message, result) = try await group.next() {
                done += 1
                switch result {
                case .success(let extraction):
                    try await store.upsert([message])   // persist the downloaded body
                    try await store.recordExtraction(account: account, id: message.id, extraction: extraction, model: model)
                    summary.analyzed += 1
                    if extraction.isJobRelated {
                        summary.jobRelated += 1
                        summary.newJobMessages.append(ExtractedMessage(message: message, extraction: extraction))
                    }
                case .failure(let error):
                    summary.failed += 1
                    try await store.recordExtractionFailure(account: account, id: message.id, error: error.localizedDescription)
                }
                report(.analyzing(done: done, total: total))
                next()
            }
        }
        try await backfillThreads(account: account, client: client, summary: &summary)
        report(.finished(summary))
        return summary
    }

    /// Fetch each job thread's message list once (headers only) so my replies — and recruiter replies the
    /// inbox query missed — are known. New messages are screened on the next run.
    private func backfillThreads(account: String, client: GmailClient, summary: inout PipelineSummary) async throws {
        let threads = try await store.threadsNeedingBackfill(account: account)
        for id in threads {
            let thread = try await client.thread(id: id, format: .metadata)
            let messages = (thread.messages ?? []).map { EmailMessage(gmail: $0, account: account) }
                .filter { !$0.labelIds.contains("SPAM") && !$0.labelIds.contains("TRASH") && !$0.labelIds.contains("DRAFT") }
            summary.backfilledMessages += try await store.upsert(messages)
            try await store.markThreadBackfilled(account: account, threadID: id)
        }
    }
}
