import Foundation

public protocol EmailExtracting: Sendable {
    func extract(_ message: EmailMessage) async throws -> Extraction
    /// What my `reply` to an interview invitation did about its time. `earlier` starts with the invitation.
    func checkReply(_ reply: EmailMessage, to earlier: [EmailMessage]) async throws -> ReplyCheck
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
    /// My replies to interview invitations that were checked for an agreed time.
    public var repliesChecked = 0
    public var failed = 0
    /// Why the most recent failure happened, for the status line.
    public var lastFailure: String?
    public var backfilledMessages = 0
    /// Mail turned down earlier that now passes, because its sender turned out to send job mail.
    public var rescreened = 0
    /// Whether another run has more to do.
    public var needsAnotherRun: Bool { backfilledMessages > 0 || rescreened > 0 }
}

/// Pre-filter → full-body fetch (candidates only) → Claude extraction → cache, then my replies to open interview
/// invitations. Idempotent: every message is processed once.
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
    private let now: @Sendable () -> Date
    private var running: Set<String> = []

    public init(store: RadarStore, makeClient: @escaping @Sendable (String) -> GmailClient,
                extractor: any EmailExtracting, model: String, concurrency: Int = 3,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.store = store
        self.makeClient = makeClient
        self.extractor = extractor
        self.model = model
        self.concurrency = concurrency
        self.now = now
    }

    public func run(account: String, progress: @escaping @Sendable (PipelineProgress) -> Void = { _ in }) async throws -> PipelineSummary {
        guard running.insert(account).inserted else { return PipelineSummary() }
        defer { running.remove(account) }
        let report: @Sendable (PipelineProgress.Phase) -> Void = { progress(PipelineProgress(account: account, phase: $0)) }
        var summary = PipelineSummary()

        // 1. Local pre-filter (oldest first, so a thread's first job email unlocks its replies).
        report(.filtering)
        let unprocessed = try await store.unprocessedMessages(account: account)
        // Usually there's nothing new, and then there's nothing to look up either.
        var jobThreads = unprocessed.isEmpty ? [] : try await store.jobThreadIDs(account: account)
        let jobSenders = unprocessed.isEmpty ? [] : try await store.jobSenders(account: account)
        // Verdicts are saved in batches: one transaction per message is slow on a big first sync.
        var verdicts: [(message: EmailMessage, result: PrefilterResult)] = []
        for m in unprocessed {
            let result = PreFilter.evaluate(m, jobThreads: jobThreads, jobSenders: jobSenders)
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
        let total = pending.count
        var done = 0
        var outagesInARow = 0
        // Rejections seen before anything succeeded: not yet known whether to blame the email.
        var unexplained: [(id: String, reason: String)] = []

        try await extractEach(pending, account: account, client: client) { message, result in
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
        }
        try await recordFailures(unexplained, account: account, countsAsAttempt: false)
        // Only analysis can reveal a new job sender. A run cut short leaves mail pending, so the next one gets here.
        if !pending.isEmpty { summary.rescreened = try await rescreenJobSenders(account: account) }
        try await downloadMissingInvites(account: account, client: client, summary: &summary)
        try await checkReplies(account: account, client: client, summary: &summary)
        try await backfillThreads(account: account, client: client, summary: &summary)
        return summary
    }

    /// Downloads and analyses a few emails at a time, handing over each result as it arrives. A success carries the
    /// email with its full body. Errors that end the whole run are thrown rather than handed over.
    private func extractEach(_ emails: [EmailMessage], account: String, client: GmailClient,
                             handle: (EmailMessage, Result<Extraction, Error>) async throws -> Void) async throws {
        let extractor = self.extractor
        try await withThrowingTaskGroup(of: (EmailMessage, Result<Extraction, Error>).self) { group in
            var iterator = emails.makeIterator()
            func next() {
                guard let m = iterator.next() else { return }
                group.addTask {
                    do {
                        let full = try await Self.withFullBody(m, client: client)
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
                try await handle(message, result)
                next()
            }
        }
    }

    /// Fetches calendar invite files that weren't downloaded with their email. Gmail only; nothing goes to Claude.
    private func downloadMissingInvites(account: String, client: GmailClient, summary: inout PipelineSummary) async throws {
        for id in try await store.messagesMissingInvite(account: account) {
            try Task.checkCancellation()
            do {
                // A deleted email has nothing to add; still mark it done so it isn't asked for again.
                let full = try await GmailClient.ifExists { try await client.fullMessage(id: id) }
                try Task.checkCancellation()
                try await store.recordInvite(account: account, id: id, calendarText: full?.calendarText)
            } catch let e as OAuthError {
                throw e
            } catch {
                if Task.isCancelled || Self.failureKind(error) == .cancelled { throw CancellationError() }
                summary.failed += 1
                summary.lastFailure = error.localizedDescription
                return   // the next sync tries again
            }
        }
    }

    /// Looks at my recent replies to interview invitations that gave no time, to see whether I agreed one.
    /// These are the only emails of mine that are sent for analysis.
    private func checkReplies(account: String, client: GmailClient, summary: inout PipelineSummary) async throws {
        let waiting = try await store.repliesAwaitingCheck(account: account, since: ActionRules.cutoff(now: now()),
                                                           maxAttempts: Self.maxAttempts)
        for item in waiting {
            try Task.checkCancellation()
            do {
                let reply = try await Self.withFullBody(item.reply, client: client)
                let check = try await extractor.checkReply(reply, to: item.earlier)
                try Task.checkCancellation()
                try await store.upsert([reply])
                try await store.recordReplyCheck(account: account, id: reply.id, check: check, model: model)
                summary.repliesChecked += 1
            } catch let e as OAuthError {
                throw e
            } catch let e as ExtractionError where e.isConfigurationError {
                throw e
            } catch {
                let kind = Self.failureKind(error)
                if Task.isCancelled || kind == .cancelled { throw CancellationError() }
                summary.failed += 1
                summary.lastFailure = error.localizedDescription
                // As in `run`: an outage, or a rejection before anything has succeeded, isn't this email's fault.
                let isItsFault = kind == .email || kind == .rejected && summary.analyzed + summary.repliesChecked > 0
                try await recordFailures([(item.reply.id, error.localizedDescription)], account: account, countsAsAttempt: isItsFault)
                if kind == .outage { return }
            }
        }
    }

    private static func withFullBody(_ m: EmailMessage, client: GmailClient) async throws -> EmailMessage {
        guard !m.hasFullBody else { return m }
        let fetched = try await client.fullMessage(id: m.id)
        var full = m
        full.bodyText = fetched.bodyText ?? m.snippet
        full.calendarText = fetched.calendarText
        full.hasCalendarInvite = m.hasCalendarInvite || fetched.hasCalendarInvite
        full.replyTo = fetched.replyTo ?? m.replyTo
        return full
    }

    /// Analyses recent job emails again, for results saved before the analysis learned something new.
    /// Run only when asked: each email is another API request. A failure keeps the old result and the email
    /// stays eligible, so running it again picks up what's left.
    public func recheck(account: String, since: Date,
                        progress: @escaping @Sendable (PipelineProgress) -> Void = { _ in }) async throws -> PipelineSummary {
        guard running.insert(account).inserted else { return PipelineSummary() }
        defer { running.remove(account) }
        var summary = PipelineSummary()
        let emails = try await store.recheckCandidates(account: account, since: since)
        var done = 0
        var outagesInARow = 0
        if !emails.isEmpty { progress(PipelineProgress(account: account, phase: .analyzing(done: 0, total: emails.count))) }
        try await extractEach(emails, account: account, client: makeClient(account)) { message, result in
            done += 1
            switch result {
            case .success(let extraction):
                try await store.upsert([message])
                try await store.recordRecheck(account: account, id: message.id, extraction: extraction, model: model)
                summary.analyzed += 1
                outagesInARow = 0
            case .failure(let error):
                summary.failed += 1
                summary.lastFailure = error.localizedDescription
                // As in `run`, one email's own failure says nothing about the next. With no success yet,
                // rejections may be the setup's fault, so they count too.
                let kind = Self.failureKind(error)
                outagesInARow = kind == .outage || kind == .rejected && summary.analyzed == 0 ? outagesInARow + 1 : 0
                if outagesInARow >= Self.outageLimit { throw error }
            }
            progress(PipelineProgress(account: account, phase: .analyzing(done: done, total: emails.count)))
        }
        return summary
    }

    /// A recruiter's first email and their calendar invite can arrive together, before anything shows the sender
    /// sends job mail. So look again once analysis has. Local and free; only mail that now passes is changed.
    private func rescreenJobSenders(account: String) async throws -> Int {
        let senders = try await store.jobSenders(account: account)
        let rejected = try await store.rejectedMessages(account: account, from: senders)
        guard !rejected.isEmpty else { return 0 }
        let jobThreads = try await store.jobThreadIDs(account: account)
        let passing = rejected
            .map { (message: $0, result: PreFilter.evaluate($0, jobThreads: jobThreads, jobSenders: senders)) }
            .filter { $0.result.isCandidate }
        try await store.recordPrefilters(passing)
        return passing.count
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
