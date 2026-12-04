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
            if let existing = try messageRecord(account: m.account, id: m.id) {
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
        try messageRecord(account: account, id: id)?.message
    }

    private func messageRecord(account: String, id: String) throws -> MessageRecord? {
        let key = MessageRecord.key(account: account, id: id)
        return try first(#Predicate<MessageRecord> { $0.key == key })
    }

    private func first<T: PersistentModel>(_ predicate: Predicate<T>) throws -> T? {
        var d = FetchDescriptor<T>(predicate: predicate)
        d.fetchLimit = 1
        return try modelContext.fetch(d).first
    }

    /// Newest first.
    public func messages(account: String) throws -> [EmailMessage] {
        let d = FetchDescriptor<MessageRecord>(predicate: #Predicate { $0.account == account },
                                               sortBy: [SortDescriptor(\.date, order: .reverse)])
        return try modelContext.fetch(d).map(\.message)
    }

    public func messages(account: String, threadID: String) throws -> [EmailMessage] {
        let d = FetchDescriptor<MessageRecord>(
            predicate: #Predicate { $0.account == account && $0.threadID == threadID },
            sortBy: [SortDescriptor(\.date)])
        return try modelContext.fetch(d).map(\.message)
    }

    public func knownIDs(account: String) throws -> Set<String> {
        var d = FetchDescriptor<MessageRecord>(predicate: #Predicate { $0.account == account })
        d.propertiesToFetch = [\.gmailID]   // don't load bodies just to list ids
        return Set(try modelContext.fetch(d).map(\.gmailID))
    }

    public func knownThreadIDs(account: String) throws -> Set<String> {
        var d = FetchDescriptor<MessageRecord>(predicate: #Predicate { $0.account == account })
        d.propertiesToFetch = [\.threadID]
        return Set(try modelContext.fetch(d).map(\.threadID))
    }

    public func messageCount(account: String? = nil) throws -> Int {
        if let account {
            return try modelContext.fetchCount(FetchDescriptor<MessageRecord>(predicate: #Predicate { $0.account == account }))
        }
        return try modelContext.fetchCount(FetchDescriptor<MessageRecord>())
    }

    /// Emails in job threads that carry a calendar invite whose text was never downloaded.
    public func messagesMissingInvite(account: String) throws -> [String] {
        let jobThreads = try jobThreadIDs(account: account)
        let d = FetchDescriptor<MessageRecord>(predicate: #Predicate {
            $0.account == account && $0.hasCalendarInvite && $0.inviteCheckedAt == nil
        }, sortBy: [SortDescriptor(\.date)])
        return try modelContext.fetch(d)
            .filter { jobThreads.contains($0.threadID) && ($0.calendarText ?? "").isEmpty }
            .map(\.gmailID)
    }

    public func recordInvite(account: String, id: String, calendarText: String?, at date: Date = .now) throws {
        guard let r = try messageRecord(account: account, id: id) else { return }
        if let calendarText { r.calendarText = calendarText }
        r.inviteCheckedAt = date
        try modelContext.save()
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
        try first(#Predicate<SyncStateRecord> { $0.account == account })
    }

    // MARK: Processing cache

    private func processingRecord(account: String, id: String) throws -> ProcessingRecord? {
        let key = MessageRecord.key(account: account, id: id)
        return try first(#Predicate<ProcessingRecord> { $0.key == key })
    }

    private func extraction(_ r: ProcessingRecord) -> Extraction? {
        r.extractionJSON.flatMap { try? JSONDecoder().decode(Extraction.self, from: $0) }
    }

    private func state(_ r: ProcessingRecord) -> ProcessingState {
        ProcessingState(account: r.account, gmailID: r.gmailID, threadID: r.threadID, prefilterVersion: r.prefilterVersion,
                        prefilterPassed: r.prefilterPassed, prefilterScore: r.prefilterScore, prefilterReasons: r.prefilterReasons,
                        extraction: extraction(r), replyCheck: replyCheck(r),
                        model: r.model, extractedAt: r.extractedAt, lastError: r.lastError, attempts: r.attempts)
    }

    private func replyCheck(_ r: ProcessingRecord) -> ReplyCheck? {
        r.replyCheckJSON.flatMap { try? JSONDecoder().decode(ReplyCheck.self, from: $0) }
    }

    public func processing(account: String, id: String) throws -> ProcessingState? {
        try processingRecord(account: account, id: id).map(state)
    }

    /// Messages with no processing record, or whose pre-filter verdict came from an older rule version.
    public func unprocessedMessages(account: String) throws -> [EmailMessage] {
        let d = FetchDescriptor<ProcessingRecord>(predicate: #Predicate { $0.account == account })
        let current = PreFilter.version
        let done = Set(try modelContext.fetch(d).filter { $0.prefilterVersion == current || $0.extractionJSON != nil }.map(\.gmailID))
        return try messagesOldestFirst(matching: #Predicate { $0.account == account }) { !done.contains($0.gmailID) }
    }

    /// Filters on the record before converting, so skipped rows cost no `EmailMessage` copies.
    private func messagesOldestFirst(matching predicate: Predicate<MessageRecord>,
                                     where include: (MessageRecord) -> Bool) throws -> [EmailMessage] {
        let d = FetchDescriptor<MessageRecord>(predicate: predicate, sortBy: [SortDescriptor(\.date)])
        return try modelContext.fetch(d).filter(include).map(\.message)
    }

    private func jobRecords(account: String) throws -> [ProcessingRecord] {
        try modelContext.fetch(FetchDescriptor<ProcessingRecord>(predicate: #Predicate {
            $0.account == account && $0.isJobRelated == true
        }))
    }

    /// Candidates still waiting for (or retrying) extraction.
    public func pendingExtraction(account: String, maxAttempts: Int) throws -> [EmailMessage] {
        let d = FetchDescriptor<ProcessingRecord>(predicate: #Predicate {
            $0.account == account && $0.prefilterPassed && $0.extractionJSON == nil && $0.attempts < maxAttempts
        })
        let records = try modelContext.fetch(d)
        let ids = Set(records.map(\.gmailID))
        guard !ids.isEmpty else { return [] }
        // Emails that failed before go last, so a few that always fail can't hold up the rest.
        let failedBefore = Set(records.filter { $0.lastError != nil }.map(\.gmailID))
        let pending = try messagesOldestFirst(matching: #Predicate { $0.account == account }) { ids.contains($0.gmailID) }
        return pending.filter { !failedBefore.contains($0.id) } + pending.filter { failedBefore.contains($0.id) }
    }

    /// Candidates that failed `maxAttempts` times and won't be tried again unless reset.
    private func exhaustedRecords(account: String, maxAttempts: Int) -> FetchDescriptor<ProcessingRecord> {
        FetchDescriptor<ProcessingRecord>(predicate: #Predicate {
            $0.account == account && $0.prefilterPassed && $0.extractionJSON == nil && $0.attempts >= maxAttempts
        })
    }

    public func exhaustedExtractionCount(account: String, maxAttempts: Int) throws -> Int {
        try modelContext.fetchCount(exhaustedRecords(account: account, maxAttempts: maxAttempts))
    }

    public func retryExhaustedExtractions(account: String, maxAttempts: Int) throws {
        for r in try modelContext.fetch(exhaustedRecords(account: account, maxAttempts: maxAttempts)) { r.attempts = 0 }
        try modelContext.save()
    }

    public func recordPrefilter(_ m: EmailMessage, result: PrefilterResult) throws {
        try recordPrefilters([(m, result)])
    }

    /// Records many verdicts in one save.
    public func recordPrefilters(_ verdicts: [(message: EmailMessage, result: PrefilterResult)]) throws {
        for (m, result) in verdicts {
            if let r = try processingRecord(account: m.account, id: m.id) {
                r.prefilterVersion = PreFilter.version
                r.prefilterPassed = result.isCandidate || r.prefilterPassed && r.extractionJSON != nil
                r.prefilterScore = result.score
                r.prefilterReasons = result.reasons
            } else {
                modelContext.insert(ProcessingRecord(account: m.account, gmailID: m.id, threadID: m.threadId, prefilter: result))
            }
        }
        try modelContext.save()
    }

    public func recordExtraction(account: String, id: String, extraction: Extraction, model: String, at date: Date = .now) throws {
        guard let r = try processingRecord(account: account, id: id) else { return }
        r.isJobRelated = extraction.isJobRelated
        r.attempts += 1
        try save(extraction, on: r, model: model, at: date)
    }

    private func save(_ extraction: Extraction, on r: ProcessingRecord, model: String, at date: Date) throws {
        r.extractionJSON = try JSONEncoder().encode(extraction)
        r.model = model
        r.extractedAt = date
        r.lastError = nil
        try modelContext.save()
    }

    public func recordExtractionFailure(account: String, id: String, error: String, countsAsAttempt: Bool = true) throws {
        guard let r = try processingRecord(account: account, id: id) else { return }
        r.lastError = error
        if countsAsAttempt { r.attempts += 1 }
        try modelContext.save()
    }

    /// My unchecked replies, dated `since` or later, in threads where an interview invitation still has no
    /// time from the recruiter. Oldest first.
    public func repliesAwaitingCheck(account: String, since: Date, maxAttempts: Int) throws -> [ReplyToCheck] {
        var extractions: [String: Extraction] = [:]
        var threads = Set<String>()
        for r in try jobRecords(account: account) {
            guard let e = extraction(r) else { continue }
            extractions[r.gmailID] = e
            if e.proposesInterviewTime { threads.insert(r.threadID) }
        }
        guard !threads.isEmpty else { return [] }
        let ids = Array(threads)
        let unchecked = Set(try modelContext.fetch(FetchDescriptor<ProcessingRecord>(predicate: #Predicate {
            $0.account == account && ids.contains($0.threadID) && $0.replyCheckJSON == nil && $0.attempts < maxAttempts
        })).map(\.gmailID))
        let messages = try messagesOldestFirst(matching: #Predicate { $0.account == account && ids.contains($0.threadID) }) { _ in true }

        var open: [String: [EmailMessage]] = [:]   // per thread: the invitation and what followed it
        var out: [ReplyToCheck] = []
        for m in messages {
            if m.isFromMe {
                if let earlier = open[m.threadId], m.date >= since, unchecked.contains(m.id) {
                    out.append(ReplyToCheck(reply: m, earlier: earlier))
                }
            } else if m.calendarText.flatMap({ CalendarInvite(ics: $0) }) != nil {
                open[m.threadId] = nil   // their invite gives the time
            } else if let e = extractions[m.id] {
                if e.proposesInterviewTime {
                    open[m.threadId] = [m]
                } else if e.closesInterviewProposal {
                    open[m.threadId] = nil
                } else {
                    open[m.threadId]?.append(m)
                }
            }
        }
        return out
    }

    public func recordReplyCheck(account: String, id: String, check: ReplyCheck, model: String, at date: Date = .now) throws {
        guard let r = try processingRecord(account: account, id: id) else { return }
        r.replyCheckJSON = try JSONEncoder().encode(check)
        r.attempts += 1
        r.model = model
        r.extractedAt = date
        r.lastError = nil
        try modelContext.save()
    }

    /// People who have sent job mail to this account. Leaves out shared and automated addresses,
    /// and my own connected accounts, which forward all sorts of mail.
    public func jobSenders(account: String) throws -> Set<String> {
        let jobIDs = try jobRecords(account: account).map(\.gmailID)
        guard !jobIDs.isEmpty else { return [] }
        var d = FetchDescriptor<MessageRecord>(predicate: #Predicate { $0.account == account && jobIDs.contains($0.gmailID) })
        d.propertiesToFetch = [\.fromEmail]
        let mine = Set(try modelContext.fetch(FetchDescriptor<SyncStateRecord>()).map(\.account) + [account])
        return Set(try modelContext.fetch(d).map(\.fromEmail))
            .subtracting(mine)
            .filter { PreFilter.isPersonSender(EmailAddress(email: $0)) }
    }

    /// Mail from these senders that the pre-filter turned down. Oldest first.
    public func rejectedMessages(account: String, from senders: Set<String>) throws -> [EmailMessage] {
        guard !senders.isEmpty else { return [] }
        let d = FetchDescriptor<ProcessingRecord>(predicate: #Predicate {
            $0.account == account && !$0.prefilterPassed && $0.extractionJSON == nil
        })
        let rejected = Set(try modelContext.fetch(d).map(\.gmailID))
        let addresses = Array(senders)
        return try messagesOldestFirst(matching: #Predicate { $0.account == account && addresses.contains($0.fromEmail) }) {
            rejected.contains($0.gmailID)
        }
    }

    /// Job emails dated `since` or later that were analysed by an older version of the analysis. Oldest first.
    public func recheckCandidates(account: String, since: Date) throws -> [EmailMessage] {
        let outdated = Set(try jobRecords(account: account)
            .filter { extraction($0)?.needsRecheck == true }
            .map(\.gmailID))
        guard !outdated.isEmpty else { return [] }
        return try messagesOldestFirst(matching: #Predicate { $0.account == account && $0.date >= since }) {
            outdated.contains($0.gmailID)
        }
    }

    /// Saves a second analysis. If it now calls the email unrelated, the old result stays,
    /// so a re-check can't make an opportunity (and my notes on it) disappear.
    public func recordRecheck(account: String, id: String, extraction new: Extraction, model: String, at date: Date = .now) throws {
        guard let r = try processingRecord(account: account, id: id) else { return }
        var result = new
        if !new.isJobRelated, let old = extraction(r) { result = old }
        result.version = Extraction.currentVersion
        try save(result, on: r, model: model, at: date)
    }

    /// Thread IDs that already contain a job-related email (replies in them skip the keyword test).
    public func jobThreadIDs(account: String) throws -> Set<String> {
        Set(try jobRecords(account: account).map(\.threadID))
    }

    /// Newest first.
    public func jobRelatedMessages() throws -> [ExtractedMessage] {
        try opportunityItems()
            .compactMap { item in item.extraction.map { ExtractedMessage(message: item.message, extraction: $0) } }
            .sorted { $0.message.date > $1.message.date }
    }

    // MARK: Opportunities input

    /// Job emails with extractions, plus every other stored message in the same threads (my replies etc.).
    public func opportunityItems() throws -> [OpportunityBuilder.Item] {
        let d = FetchDescriptor<ProcessingRecord>(predicate: #Predicate { $0.isJobRelated == true })
        // `ProcessingRecord.key` and `MessageRecord.key` match, so join in memory instead of fetching per email.
        var extractions: [String: Extraction] = [:]
        for r in try modelContext.fetch(d) { extractions[r.key] = extraction(r) }
        guard !extractions.isEmpty else { return [] }

        var checks: [String: ReplyCheck] = [:]
        for r in try modelContext.fetch(FetchDescriptor<ProcessingRecord>(predicate: #Predicate { $0.replyCheckJSON != nil })) {
            checks[r.key] = replyCheck(r)
        }

        let all = try modelContext.fetch(FetchDescriptor<MessageRecord>())
        func thread(_ r: MessageRecord) -> String { TimelineEvent.threadKey(account: r.account, threadID: r.threadID) }
        let jobThreads = Set(all.filter { extractions[$0.key] != nil }.map(thread))
        return all.compactMap { r in
            let e = extractions[r.key]
            guard e != nil || jobThreads.contains(thread(r)) else { return nil }
            return OpportunityBuilder.Item(message: r.message, extraction: e, replyCheck: checks[r.key])
        }
    }

    // MARK: Thread backfill

    public func threadsNeedingBackfill(account: String) throws -> [String] {
        let jobThreads = try jobThreadIDs(account: account)
        let done = Set(try modelContext.fetch(FetchDescriptor<ThreadBackfillRecord>()).map(\.key))
        return jobThreads.filter { !done.contains(TimelineEvent.threadKey(account: account, threadID: $0)) }.sorted()
    }

    public func markThreadBackfilled(account: String, threadID: String, at date: Date = .now) throws {
        let key = TimelineEvent.threadKey(account: account, threadID: threadID)
        if try first(#Predicate<ThreadBackfillRecord> { $0.key == key }) == nil {
            modelContext.insert(ThreadBackfillRecord(key: key, fetchedAt: date))
        }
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
            case "actionDone": d.handledActions.insert(r.subject)
            case "note": d.notes[r.subject] = r.value
            case "stage": if let s = Stage(rawValue: r.value) { d.stageOverrides[r.subject] = StageOverride(stage: s, at: r.date) }
            default: break
            }
        }
        return d
    }

    private func putDecision(kind: String, subject: String, value: String, date: Date) throws {
        let key = UserDecisionRecord.key(kind: kind, subject: subject)
        if let r = try first(#Predicate<UserDecisionRecord> { $0.key == key }) {
            r.value = value; r.date = date
        } else {
            modelContext.insert(UserDecisionRecord(kind: kind, subject: subject, value: value, date: date))
        }
        try modelContext.save()
    }

    private func removeDecision(kind: String, subject: String) throws {
        let key = UserDecisionRecord.key(kind: kind, subject: subject)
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

    /// Marks the request in one email as done, or brings it back.
    public func recordActionDone(_ messageKey: String, done: Bool = true, at date: Date = .now) throws {
        if done {
            try putDecision(kind: "actionDone", subject: messageKey, value: "1", date: date)
        } else {
            try removeDecision(kind: "actionDone", subject: messageKey)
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
        try clearThreadBackfill(account: account)
    }

    /// Forgets which threads were fetched, so the next run looks at them all again.
    public func clearThreadBackfill(account: String) throws {
        let prefix = TimelineEvent.threadKey(account: account, threadID: "")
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
