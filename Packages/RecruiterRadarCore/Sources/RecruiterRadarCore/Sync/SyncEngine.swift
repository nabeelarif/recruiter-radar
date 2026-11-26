import Foundation

public enum SyncPhase: Equatable, Sendable {
    case idle
    case listing
    case fetching(done: Int, total: Int)
    case finished(newMessages: Int, at: Date)
    case failed(String)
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
                    result = try await incremental(client: client, config: config, since: historyID, state: &state, report: report)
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
            report(.finished(newMessages: result.newMessages.count, at: now()))
            return result
        } catch {
            state.lastError = error.localizedDescription
            try? await store.save(state)
            report(.failed(error.localizedDescription))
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
        state.historyID = profile.historyId
        state.lastFullSyncAt = now()
        return SyncResult(account: config.email, mode: .full, newMessages: new)
    }

    private func incremental(client: GmailClient, config: GmailAccountConfig, since: String,
                             state: inout SyncState, report: @Sendable (SyncPhase) -> Void) async throws -> SyncResult {
        report(.listing)
        let (added, latest) = try await client.messagesAdded(since: since)
        let known = try await store.knownIDs(account: config.email)
        let candidates = added.filter { !known.contains($0.id) }
        guard !candidates.isEmpty else {
            if let latest { state.historyID = latest }
            return SyncResult(account: config.email, mode: .incremental, newMessages: [])
        }

        // A custom search query can't be evaluated locally, so ask Gmail which recent messages match it.
        var matchedByQuery = Set<String>()
        if let extra = config.extraQuery {
            let window = (state.lastSyncAt ?? now()).addingTimeInterval(-2 * 86_400)
            let q = "after:\(Int(window.timeIntervalSince1970)) (\(extra))"
            matchedByQuery = Set(try await client.allMessageRefs(query: q, limit: 2_000).map(\.id))
        }

        let labelIDs = try await labelFilter(client: client, config: config)
        let fetched = try await fetchMessages(candidates, client: client, account: config.email, report: report)
        let threads = try await store.knownThreadIDs(account: config.email)
        let keep = fetched.filter {
            matchedByQuery.contains($0.id) || Self.keep($0, labelIDs: labelIDs, knownThreads: threads)
        }
        try await store.upsert(keep)
        if let latest { state.historyID = latest }
        return SyncResult(account: config.email, mode: .incremental, newMessages: keep)
    }

    /// Keep a History API message if it's in a configured label, or it's a reply (incl. mine) in a thread we already track.
    static func keep(_ m: EmailMessage, labelIDs: Set<String>, knownThreads: Set<String>) -> Bool {
        let labels = Set(m.labelIds)
        if labels.contains("SPAM") || labels.contains("TRASH") || labels.contains("DRAFT") { return false }
        return !labels.isDisjoint(with: labelIDs) || knownThreads.contains(m.threadId)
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
        return try await withThrowingTaskGroup(of: EmailMessage.self) { group in
            var iterator = refs.makeIterator()
            for _ in 0..<min(width, refs.count) {
                if let ref = iterator.next() {
                    group.addTask { EmailMessage(gmail: try await client.message(id: ref.id), account: account) }
                }
            }
            var out: [EmailMessage] = []
            out.reserveCapacity(refs.count)
            while let m = try await group.next() {
                out.append(m)
                report(.fetching(done: out.count, total: refs.count))
                if let ref = iterator.next() {
                    group.addTask { EmailMessage(gmail: try await client.message(id: ref.id), account: account) }
                }
            }
            return out
        }
    }
}
