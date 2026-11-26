import Foundation
import SwiftData

/// Background, Sendable-facing access to the local SwiftData store.
@ModelActor
public actor RadarStore {
    private static let creationLock = NSLock()

    public static func make(url: URL? = nil, inMemory: Bool = false) throws -> RadarStore {
        // SwiftData is fragile when containers are created concurrently; serialise it.
        creationLock.lock()
        defer { creationLock.unlock() }
        let schema = Schema(RadarSchema.models)
        let config: ModelConfiguration
        if inMemory {
            config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        } else if let url {
            config = ModelConfiguration(schema: schema, url: url)
        } else {
            config = ModelConfiguration(schema: schema)
        }
        let container = try ModelContainer(for: schema, configurations: [config])
        return RadarStore(modelContainer: container)
    }

    public static func defaultURL() throws -> URL {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("RecruiterRadar", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("Radar.store")
    }

    // MARK: Messages

    /// Inserts new messages and updates labels/bodies of existing ones. Returns how many were new.
    @discardableResult
    public func upsert(_ messages: [EmailMessage]) throws -> Int {
        var inserted = 0
        for m in messages {
            let key = MessageRecord.key(account: m.account, id: m.id)
            var d = FetchDescriptor<MessageRecord>(predicate: #Predicate { $0.key == key })
            d.fetchLimit = 1
            if let existing = try modelContext.fetch(d).first {
                existing.update(from: m)
            } else {
                modelContext.insert(MessageRecord(m))
                inserted += 1
            }
        }
        try modelContext.save()
        return inserted
    }

    public func message(account: String, id: String) throws -> EmailMessage? {
        let key = MessageRecord.key(account: account, id: id)
        var d = FetchDescriptor<MessageRecord>(predicate: #Predicate { $0.key == key })
        d.fetchLimit = 1
        return try modelContext.fetch(d).first?.message
    }

    public func messages(account: String? = nil, limit: Int? = nil) throws -> [EmailMessage] {
        var d: FetchDescriptor<MessageRecord>
        if let account {
            d = FetchDescriptor(predicate: #Predicate { $0.account == account }, sortBy: [SortDescriptor(\.date, order: .reverse)])
        } else {
            d = FetchDescriptor(sortBy: [SortDescriptor(\.date, order: .reverse)])
        }
        if let limit { d.fetchLimit = limit }
        return try modelContext.fetch(d).map(\.message)
    }

    public func messages(account: String, threadID: String) throws -> [EmailMessage] {
        let d = FetchDescriptor<MessageRecord>(
            predicate: #Predicate { $0.account == account && $0.threadID == threadID },
            sortBy: [SortDescriptor(\.date)])
        return try modelContext.fetch(d).map(\.message)
    }

    public func knownIDs(account: String) throws -> Set<String> {
        let d = FetchDescriptor<MessageRecord>(predicate: #Predicate { $0.account == account })
        return Set(try modelContext.fetch(d).map(\.gmailID))
    }

    public func knownThreadIDs(account: String) throws -> Set<String> {
        let d = FetchDescriptor<MessageRecord>(predicate: #Predicate { $0.account == account })
        return Set(try modelContext.fetch(d).map(\.threadID))
    }

    public func messageCount(account: String? = nil) throws -> Int {
        if let account {
            return try modelContext.fetchCount(FetchDescriptor<MessageRecord>(predicate: #Predicate { $0.account == account }))
        }
        return try modelContext.fetchCount(FetchDescriptor<MessageRecord>())
    }

    // MARK: Sync state

    public func syncState(account: String) throws -> SyncState {
        guard let r = try syncRecord(account) else { return SyncState(account: account) }
        return SyncState(account: r.account, historyID: r.historyID, scopeFingerprint: r.scopeFingerprint,
                         lastSyncAt: r.lastSyncAt, lastFullSyncAt: r.lastFullSyncAt, lastError: r.lastError)
    }

    public func save(_ s: SyncState) throws {
        let r = try syncRecord(s.account) ?? {
            let n = SyncStateRecord(account: s.account)
            modelContext.insert(n)
            return n
        }()
        r.historyID = s.historyID
        r.scopeFingerprint = s.scopeFingerprint
        r.lastSyncAt = s.lastSyncAt
        r.lastFullSyncAt = s.lastFullSyncAt
        r.lastError = s.lastError
        try modelContext.save()
    }

    private func syncRecord(_ account: String) throws -> SyncStateRecord? {
        var d = FetchDescriptor<SyncStateRecord>(predicate: #Predicate { $0.account == account })
        d.fetchLimit = 1
        return try modelContext.fetch(d).first
    }

    // MARK: Processing cache

    private func processingRecord(account: String, id: String) throws -> ProcessingRecord? {
        let key = MessageRecord.key(account: account, id: id)
        var d = FetchDescriptor<ProcessingRecord>(predicate: #Predicate { $0.key == key })
        d.fetchLimit = 1
        return try modelContext.fetch(d).first
    }

    private func state(_ r: ProcessingRecord) -> ProcessingState {
        ProcessingState(account: r.account, gmailID: r.gmailID, threadID: r.threadID, prefilterVersion: r.prefilterVersion,
                        prefilterPassed: r.prefilterPassed, prefilterScore: r.prefilterScore, prefilterReasons: r.prefilterReasons,
                        extraction: r.extractionJSON.flatMap { try? JSONDecoder().decode(Extraction.self, from: $0) },
                        model: r.model, extractedAt: r.extractedAt, lastError: r.lastError, attempts: r.attempts)
    }

    public func processing(account: String, id: String) throws -> ProcessingState? {
        try processingRecord(account: account, id: id).map(state)
    }

    /// Messages with no processing record, or whose pre-filter verdict came from an older rule version.
    public func unprocessedMessages(account: String) throws -> [EmailMessage] {
        let d = FetchDescriptor<ProcessingRecord>(predicate: #Predicate { $0.account == account })
        let current = PreFilter.version
        let done = Set(try modelContext.fetch(d).filter { $0.prefilterVersion == current || $0.extractionJSON != nil }.map(\.gmailID))
        return try messages(account: account).filter { !done.contains($0.id) }.sorted { $0.date < $1.date }
    }

    /// Candidates still waiting for (or retrying) extraction.
    public func pendingExtraction(account: String, maxAttempts: Int) throws -> [EmailMessage] {
        let d = FetchDescriptor<ProcessingRecord>(predicate: #Predicate {
            $0.account == account && $0.prefilterPassed && $0.extractionJSON == nil && $0.attempts < maxAttempts
        })
        let ids = Set(try modelContext.fetch(d).map(\.gmailID))
        return try messages(account: account).filter { ids.contains($0.id) }.sorted { $0.date < $1.date }
    }

    public func recordPrefilter(_ m: EmailMessage, result: PrefilterResult) throws {
        if let r = try processingRecord(account: m.account, id: m.id) {
            r.prefilterVersion = PreFilter.version
            r.prefilterPassed = result.isCandidate || r.prefilterPassed && r.extractionJSON != nil
            r.prefilterScore = result.score
            r.prefilterReasons = result.reasons
        } else {
            modelContext.insert(ProcessingRecord(account: m.account, gmailID: m.id, threadID: m.threadId, prefilter: result))
        }
        try modelContext.save()
    }

    public func recordExtraction(account: String, id: String, extraction: Extraction, model: String, at date: Date = .now) throws {
        guard let r = try processingRecord(account: account, id: id) else { return }
        r.extractionJSON = try JSONEncoder().encode(extraction)
        r.isJobRelated = extraction.isJobRelated
        r.model = model
        r.extractedAt = date
        r.lastError = nil
        r.attempts += 1
        try modelContext.save()
    }

    public func recordExtractionFailure(account: String, id: String, error: String) throws {
        guard let r = try processingRecord(account: account, id: id) else { return }
        r.lastError = error
        r.attempts += 1
        try modelContext.save()
    }

    /// Thread IDs that already contain a job-related email (replies in them skip the keyword test).
    public func jobThreadIDs(account: String) throws -> Set<String> {
        let d = FetchDescriptor<ProcessingRecord>(predicate: #Predicate { $0.account == account && $0.isJobRelated == true })
        return Set(try modelContext.fetch(d).map(\.threadID))
    }

    public func jobRelatedMessages(account: String? = nil) throws -> [ExtractedMessage] {
        let d: FetchDescriptor<ProcessingRecord>
        if let account {
            d = FetchDescriptor(predicate: #Predicate { $0.account == account && $0.isJobRelated == true })
        } else {
            d = FetchDescriptor(predicate: #Predicate { $0.isJobRelated == true })
        }
        return try modelContext.fetch(d).compactMap { r in
            guard let data = r.extractionJSON, let e = try? JSONDecoder().decode(Extraction.self, from: data),
                  let m = try message(account: r.account, id: r.gmailID) else { return nil }
            return ExtractedMessage(message: m, extraction: e)
        }.sorted { $0.message.date > $1.message.date }
    }

    public struct ProcessingStats: Equatable, Sendable {
        public var total = 0, candidates = 0, extracted = 0, jobRelated = 0, failed = 0
        public init() {}
    }

    public func processingStats(account: String) throws -> ProcessingStats {
        let d = FetchDescriptor<ProcessingRecord>(predicate: #Predicate { $0.account == account })
        let rs = try modelContext.fetch(d)
        var s = ProcessingStats()
        s.total = try messageCount(account: account)
        s.candidates = rs.filter(\.prefilterPassed).count
        s.extracted = rs.filter { $0.extractionJSON != nil }.count
        s.jobRelated = rs.filter { $0.isJobRelated == true }.count
        s.failed = rs.filter { $0.extractionJSON == nil && $0.lastError != nil }.count
        return s
    }

    // MARK: Opportunities input

    /// Job emails with extractions, plus every other stored message in the same threads (my replies etc.).
    public func opportunityItems() throws -> [OpportunityBuilder.Item] {
        let jobs = try jobRelatedMessages()
        var items = jobs.map { OpportunityBuilder.Item(message: $0.message, extraction: $0.extraction) }
        let jobKeys = Set(jobs.map { MessageRecord.key(account: $0.message.account, id: $0.message.id) })
        let threads = Set(jobs.map { "\($0.message.account)|\($0.message.threadId)" })
        let all = try modelContext.fetch(FetchDescriptor<MessageRecord>())
        for r in all where threads.contains("\(r.account)|\(r.threadID)") && !jobKeys.contains(r.key) {
            items.append(OpportunityBuilder.Item(message: r.message, extraction: nil))
        }
        return items
    }

    // MARK: Thread backfill

    public func threadsNeedingBackfill(account: String) throws -> [String] {
        let jobThreads = try jobThreadIDs(account: account)
        let done = Set(try modelContext.fetch(FetchDescriptor<ThreadBackfillRecord>()).map(\.key))
        return jobThreads.filter { !done.contains("\(account)|\($0)") }.sorted()
    }

    public func markThreadBackfilled(account: String, threadID: String, at date: Date = .now) throws {
        let key = "\(account)|\(threadID)"
        var d = FetchDescriptor<ThreadBackfillRecord>(predicate: #Predicate { $0.key == key })
        d.fetchLimit = 1
        if try modelContext.fetch(d).isEmpty { modelContext.insert(ThreadBackfillRecord(key: key, fetchedAt: date)) }
        try modelContext.save()
    }

    // MARK: User decisions

    public func decisions() throws -> OpportunityDecisions {
        var d = OpportunityDecisions()
        for r in try modelContext.fetch(FetchDescriptor<UserDecisionRecord>(sortBy: [SortDescriptor(\.date)])) {
            switch r.kind {
            case "merge": d.merges[r.subject] = r.value
            case "different":
                let parts = r.subject.components(separatedBy: "&&")
                if parts.count == 2 { d.different.insert(.init(parts[0], parts[1])) }
            case "detach": d.detached.insert(r.subject)
            case "note": d.notes[r.subject] = r.value
            case "stage": if let s = Stage(rawValue: r.value) { d.stageOverrides[r.subject] = StageOverride(stage: s, at: r.date) }
            default: break
            }
        }
        return d
    }

    private func putDecision(kind: String, subject: String, value: String, date: Date) throws {
        let key = "\(kind)|\(subject)"
        var d = FetchDescriptor<UserDecisionRecord>(predicate: #Predicate { $0.key == key })
        d.fetchLimit = 1
        if let r = try modelContext.fetch(d).first {
            r.value = value; r.date = date
        } else {
            modelContext.insert(UserDecisionRecord(kind: kind, subject: subject, value: value, date: date))
        }
        try modelContext.save()
    }

    private func removeDecision(kind: String, subject: String) throws {
        let key = "\(kind)|\(subject)"
        try modelContext.delete(model: UserDecisionRecord.self, where: #Predicate { $0.key == key })
        try modelContext.save()
    }

    /// Merge the opportunity containing `from` into the one containing `into` (any member email keys).
    public func recordMerge(from: String, into: String, at date: Date = .now) throws {
        try removeDecision(kind: "detach", subject: from)
        try putDecision(kind: "merge", subject: from, value: into, date: date)
    }

    public func recordDifferent(_ a: String, _ b: String, at date: Date = .now) throws {
        let p = OpportunityDecisions.Pair(a, b)
        try putDecision(kind: "different", subject: "\(p.a)&&\(p.b)", value: "1", date: date)
    }

    /// Split one email out into its own opportunity (undoes any merge that pulled it in).
    public func recordDetach(_ messageKey: String, at date: Date = .now) throws {
        try removeDecision(kind: "merge", subject: messageKey)
        try putDecision(kind: "detach", subject: messageKey, value: "1", date: date)
    }

    public func recordNote(_ text: String, opportunityKeys: Set<String>, anchor: String, at date: Date = .now) throws {
        // Replace any existing note attached to one of this opportunity's emails.
        for k in opportunityKeys where k != anchor { try removeDecision(kind: "note", subject: k) }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try removeDecision(kind: "note", subject: anchor)
        } else {
            try putDecision(kind: "note", subject: anchor, value: text, date: date)
        }
    }

    public func recordStageOverride(_ stage: Stage?, opportunityKeys: Set<String>, anchor: String, at date: Date = .now) throws {
        for k in opportunityKeys { try removeDecision(kind: "stage", subject: k) }
        if let stage { try putDecision(kind: "stage", subject: anchor, value: stage.rawValue, date: date) }
    }

    // MARK: Deletion

    public func deleteAll(account: String) throws {
        try modelContext.delete(model: MessageRecord.self, where: #Predicate { $0.account == account })
        try modelContext.delete(model: SyncStateRecord.self, where: #Predicate { $0.account == account })
        try modelContext.delete(model: ProcessingRecord.self, where: #Predicate { $0.account == account })
        let prefix = account + "|"
        try modelContext.delete(model: ThreadBackfillRecord.self, where: #Predicate { $0.key.starts(with: prefix) })
        try modelContext.save()
    }

    public func deleteEverything() throws {
        for type in RadarSchema.models {
            try modelContext.delete(model: type)
        }
        try modelContext.save()
    }
}
