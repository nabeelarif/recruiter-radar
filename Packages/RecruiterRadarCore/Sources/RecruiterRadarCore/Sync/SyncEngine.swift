import Foundation

public enum SyncPhase: Equatable, Sendable {
    case listing
    case fetching(done: Int, total: Int)
}

public struct SyncProgress: Equatable, Sendable {
    public let account: String
    public let phase: SyncPhase
}

public struct SyncResult: Equatable, Sendable {
    public let account: String
    public let mode: Mode
    public let newMessages: [EmailMessage]
    public enum Mode: Equatable, Sendable { case full, incremental }
}

/// Initial sync lists messages in the look-back window; later syncs use the Gmail History API.
public actor SyncEngine {
    private let store: RadarStore
    private let makeClient: @Sendable (String) -> GmailClient
    private let now: @Sendable () -> Date
    private let concurrency: Int
    private var running: Set<String> = []

    public init(store: RadarStore,
                makeClient: @escaping @Sendable (String) -> GmailClient,
                now: @escaping @Sendable () -> Date = Date.init,
                concurrency: Int = 4) {
        self.store = store
        self.makeClient = makeClient
        self.now = now
        self.concurrency = concurrency
    }

    public func sync(account config: GmailAccountConfig,
                     lookbackMonths: Int,
                     narrowToJobMail: Bool = false,
                     progress: @escaping @Sendable (SyncProgress) -> Void = { _ in }) async throws -> SyncResult {
        let account = config.email
        guard running.insert(account).inserted else {
            return SyncResult(account: account, mode: .incremental, newMessages: [])
        }
        defer { running.remove(account) }

        let report: @Sendable (SyncPhase) -> Void = { progress(SyncProgress(account: account, phase: $0)) }
        var state = try await store.syncState(account: account)
        let fingerprint = "\(lookbackMonths)|" + GmailQueryBuilder.scopeClause(for: config, narrowToJobMail: narrowToJobMail)
        let client = makeClient(account)

        do {
            let result: SyncResult
            if let historyID = state.historyID, state.scopeFingerprint == fingerprint {
                do {
                    result = try await incremental(client: client, config: config, since: historyID, narrow: narrowToJobMail, state: &state, report: report)
                } catch GmailError.historyExpired {
                    result = try await full(client: client, config: config, lookbackMonths: lookbackMonths, narrow: narrowToJobMail, state: &state, report: report)
                }
            } else {
                result = try await full(client: client, config: config, lookbackMonths: lookbackMonths, narrow: narrowToJobMail, state: &state, report: report)
            }
            state.scopeFingerprint = fingerprint
            state.lastSyncAt = now()
            state.lastError = nil
            try await store.save(state)
            return result
        } catch {
            // A cancelled sync didn't fail, and its account may be about to be deleted: record nothing.
            if !Task.isCancelled {
                state.lastError = error.localizedDescription
                try? await store.save(state)
            }
            throw error
        }
    }

    private func full(client: GmailClient, config: GmailAccountConfig, lookbackMonths: Int, narrow: Bool,
                      state: inout SyncState, report: @Sendable (SyncPhase) -> Void) async throws -> SyncResult {
        report(.listing)
        // Capture the history id *before* listing so nothing that arrives mid-sync is missed.
        let profile = try await client.profile()
        let after = GmailQueryBuilder.lookbackStart(months: lookbackMonths, now: now())
        let refs = try await client.allMessageRefs(query: GmailQueryBuilder.query(for: config, after: after, narrowToJobMail: narrow))
        let known = try await store.knownIDs(account: config.email)
        let toFetch = refs.filter { !known.contains($0.id) }
        let new = try await fetchAndStore(toFetch, client: client, account: config.email, report: report)
        // The query may skip replies sent since the last sync (they're not in the inbox), so look at job threads again.
        try await store.clearThreadBackfill(account: config.email)
        state.historyID = profile.historyId
        state.lastFullSyncAt = now()
        return SyncResult(account: config.email, mode: .full, newMessages: new)
    }

    private func incremental(client: GmailClient, config: GmailAccountConfig, since: String, narrow: Bool,
                             state: inout SyncState, report: @Sendable (SyncPhase) -> Void) async throws -> SyncResult {
        report(.listing)
        let changes = try await client.changes(since: since)
        let latest = changes.latestHistoryId
        let labelIDs: Set<String> = changes.isEmpty || config.checkAllMail ? [] : try await labelFilter(client: client, config: config)
        let refs = Self.refsWorthFetching(changes, labelIDs: labelIDs)
        let known: Set<String> = refs.isEmpty ? [] : try await store.knownIDs(account: config.email)
        let candidates = refs.filter { !known.contains($0.id) }
        guard !candidates.isEmpty else {
            if let latest { state.historyID = latest }
            return SyncResult(account: config.email, mode: .incremental, newMessages: [])
        }

        // A custom search query can't be evaluated locally, so ask Gmail which recent messages match it.
        var matchedByQuery = Set<String>()
        if !config.checkAllMail, let extra = config.extraQuery {
            let window = (state.lastSyncAt ?? now()).addingTimeInterval(-2 * 86_400)
            let q = "after:\(Int(window.timeIntervalSince1970)) (\(extra))"
            matchedByQuery = Set(try await client.allMessageRefs(query: q, limit: 2_000).map(\.id))
        }

        let fetched = try await fetchMessages(candidates, client: client, account: config.email, report: report)
        let threads = try await store.knownThreadIDs(account: config.email)
        let senders: Set<String> = config.checkAllMail && narrow ? try await store.jobSenders(account: config.email) : []
        let keep = fetched.filter {
            config.checkAllMail
                ? Self.keepFromAllMail($0, narrow: narrow, knownThreads: threads, jobSenders: senders)
                : matchedByQuery.contains($0.id) || Self.keep($0, labelIDs: labelIDs, knownThreads: threads)
        }
        try await store.upsert(keep)
        if let latest { state.historyID = latest }
        return SyncResult(account: config.email, mode: .incremental, newMessages: keep)
    }

    /// New messages, plus older ones that just gained a tracked label or left Spam/Bin.
    /// Other label changes (read, starred…) are frequent and not worth a request.
    static func refsWorthFetching(_ changes: GmailChanges, labelIDs: Set<String>) -> [GmailMessageRef] {
        let labelled = changes.labelsAdded.filter { !labelIDs.isDisjoint(with: $0.labelIds ?? []) }
        let rescued = changes.labelsRemoved.filter { ($0.labelIds ?? []).contains { $0 == "SPAM" || $0 == "TRASH" } }
        var seen = Set<String>()
        return (changes.added + (labelled + rescued).map(\.message)).filter { seen.insert($0.id).inserted }
    }

    /// Keep a History API message if it's in a configured label, or it's a reply (incl. mine) in a thread we already track.
    static func keep(_ m: EmailMessage, labelIDs: Set<String>, knownThreads: Set<String>) -> Bool {
        if m.isDiscarded { return false }
        return !labelIDs.isDisjoint(with: m.labelIds) || knownThreads.contains(m.threadId)
    }

    /// The same choice when checking all mail. Inbox mail and replies in tracked threads are always kept.
    /// With `narrow`, other mail must be a calendar invite (kept in case its sender turns out to be a recruiter) or
    /// pass the local pre-filter, so unrelated mail isn't saved. The pre-filter is the test the
    /// pipeline applies before analysis, and unlike a Gmail search it can't miss mail that isn't indexed yet.
    static func keepFromAllMail(_ m: EmailMessage, narrow: Bool, knownThreads: Set<String>, jobSenders: Set<String>) -> Bool {
        if m.isDiscarded { return false }
        if knownThreads.contains(m.threadId) { return true }
        if m.isFromMe { return false }
        return !narrow || m.labelIds.contains("INBOX") || PreFilter.isCalendarInvite(m)
            || PreFilter.evaluate(m, jobSenders: jobSenders).isCandidate
    }

    private func labelFilter(client: GmailClient, config: GmailAccountConfig) async throws -> Set<String> {
        let onlySystem = config.labels.allSatisfy { GmailQueryBuilder.systemLabels[$0.uppercased()] != nil }
        let available = onlySystem ? [] : try await client.labels()
        return GmailQueryBuilder.labelIDs(for: config, available: available)
    }

    private func fetchAndStore(_ refs: [GmailMessageRef], client: GmailClient, account: String,
                               report: @Sendable (SyncPhase) -> Void) async throws -> [EmailMessage] {
        var all: [EmailMessage] = []
        // Store in chunks so a long first sync survives interruption.
        let chunks = stride(from: 0, to: refs.count, by: 200).map { Array(refs[$0..<min($0 + 200, refs.count)]) }
        var done = 0
        let total = refs.count
        for chunk in chunks {
            let offset = done
            let msgs = try await fetchMessages(chunk, client: client, account: account) { phase in
                if case .fetching(let d, _) = phase { report(.fetching(done: offset + d, total: total)) }
            }
            try await store.upsert(msgs)
            done += chunk.count
            all += msgs
        }
        return all
    }

    private func fetchMessages(_ refs: [GmailMessageRef], client: GmailClient, account: String,
                               report: @Sendable (SyncPhase) -> Void) async throws -> [EmailMessage] {
        guard !refs.isEmpty else { return [] }
        let width = concurrency
        return try await withThrowingTaskGroup(of: EmailMessage?.self) { group in
            var iterator = refs.makeIterator()
            func addNext() {
                guard let ref = iterator.next() else { return }
                group.addTask {
                    try await GmailClient.ifExists { try await client.message(id: ref.id) }
                        .map { EmailMessage(gmail: $0, account: account) }
                }
            }
            for _ in 0..<width { addNext() }
            var out: [EmailMessage] = []
            out.reserveCapacity(refs.count)
            var done = 0
            while let fetched = try await group.next() {
                done += 1
                if let fetched { out.append(fetched) }
                report(.fetching(done: done, total: refs.count))
                addNext()
            }
            return out
        }
    }
}
