import Foundation
import Testing
@testable import RecruiterRadarCore

private let base = ISO8601DateFormatter().date(from: "2026-11-02T15:00:00Z")!   // a Monday
private func day(_ n: Double, hour: Double = 0) -> Date { base.addingTimeInterval(n * 86_400 + hour * 3_600) }

private var utc: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}

private func job(_ id: String, thread: String? = nil, from: String = "Priya Shah <priya@techstaff.example>", at date: Date,
                 event: EventType, company: String? = "Acme", title: String? = "Senior iOS Developer",
                 meeting: Meeting? = nil) -> OpportunityBuilder.Item {
    let m = EmailMessage(id: id, threadId: thread ?? "t-\(id)", account: "me@gmail.com", from: EmailAddress(parsing: from),
                         subject: "About a role", date: date, labelIds: ["INBOX"])
    let e = Extraction(isJobRelated: true, agency: "TechStaff", company: company, jobTitle: title, eventType: event, meeting: meeting)
    return .init(message: m, extraction: e)
}

private func mine(_ id: String, thread: String, at date: Date) -> OpportunityBuilder.Item {
    let m = EmailMessage(id: id, threadId: thread, account: "me@gmail.com", from: EmailAddress(parsing: "Jane <me@gmail.com>"),
                         subject: "Re:", date: date, labelIds: ["SENT"])
    return .init(message: m, extraction: nil)
}

private func key(_ id: String) -> String { MessageRecord.key(account: "me@gmail.com", id: id) }

private let notFound = #"{"error":{"code":404,"status":"NOT_FOUND"}}"#

// MARK: - Sync

@Suite("Regression: sync")
struct SyncRegressionTests {
    let account = GmailAccountConfig(email: "me@gmail.com", checkAllMail: false)
    let now = Date(timeIntervalSince1970: 1_795_000_000)

    func engine(_ http: MockHTTPClient, _ store: RadarStore) -> SyncEngine {
        let now = self.now
        return SyncEngine(store: store, makeClient: http.gmailClients, now: { now }, concurrency: 2)
    }

    /// A store that has already done its first sync with the default scope.
    func syncedStore() async throws -> RadarStore {
        let store = try RadarStore.make(inMemory: true)
        try await store.save(SyncState(account: "me@gmail.com", historyID: "1", scopeFingerprint: "4|in:inbox",
                                       lastSyncAt: now, lastFullSyncAt: now))
        return store
    }

    @Test func aDeletedMessageDoesNotBlockIncrementalSync() async throws {
        let http = MockHTTPClient()
        let store = try await syncedStore()
        http.on("/history", json: #"{"history":[{"id":"2","messagesAdded":[{"message":{"id":"gone","threadId":"t"}},{"message":{"id":"a","threadId":"ta"}}]}],"historyId":"9"}"#)
        http.on("/messages/gone", status: 404, json: notFound)
        http.on("/messages/a", json: GmailFixture.messageJSON(id: "a", threadId: "ta", from: "r@x.com", subject: "s"))
        let r = try await engine(http, store).sync(account: account, lookbackMonths: 4)
        #expect(r.newMessages.map(\.id) == ["a"])
        #expect(try await store.syncState(account: "me@gmail.com").historyID == "9")
    }

    @Test func aDeletedMessageDoesNotBlockFullSync() async throws {
        let http = MockHTTPClient()
        let store = try RadarStore.make(inMemory: true)
        http.on("/profile", json: #"{"emailAddress":"me@gmail.com","historyId":"500"}"#)
        http.on("/messages", json: #"{"messages":[{"id":"gone","threadId":"t"},{"id":"a","threadId":"ta"}]}"#)
        http.on("/messages/gone", status: 404, json: notFound)
        http.on("/messages/a", json: GmailFixture.messageJSON(id: "a", threadId: "ta", from: "r@x.com", subject: "s"))
        let r = try await engine(http, store).sync(account: account, lookbackMonths: 4)
        #expect(r.newMessages.map(\.id) == ["a"])
        #expect(try await store.syncState(account: "me@gmail.com").historyID == "500")
    }

    @Test func aFullResyncRefreshesAlreadyBackfilledThreads() async throws {
        let http = MockHTTPClient()
        let store = try await syncedStore()
        let m = EmailMessage(id: "a", threadId: "ta", account: "me@gmail.com", from: EmailAddress(email: "r@x.com"), subject: "s", date: now)
        try await store.upsert([m])
        try await store.recordPrefilter(m, result: PrefilterResult(isCandidate: true, score: 5, reasons: []))
        try await store.recordExtraction(account: "me@gmail.com", id: "a", extraction: Extraction(isJobRelated: true), model: "m")
        try await store.markThreadBackfilled(account: "me@gmail.com", threadID: "ta")
        #expect(try await store.threadsNeedingBackfill(account: "me@gmail.com").isEmpty)

        http.on("/history", status: 404, json: notFound)   // history expired
        http.on("/profile", json: #"{"emailAddress":"me@gmail.com","historyId":"900"}"#)
        http.on("/messages", json: #"{"messages":[{"id":"a","threadId":"ta"}]}"#)
        _ = try await engine(http, store).sync(account: account, lookbackMonths: 4)
        #expect(try await store.threadsNeedingBackfill(account: "me@gmail.com") == ["ta"])
    }

    @Test func labellingAnExistingEmailPicksItUp() async throws {
        let http = MockHTTPClient()
        let store = try RadarStore.make(inMemory: true)
        let config = GmailAccountConfig(email: "me@gmail.com", labels: ["Job Search"])
        let fingerprint = "4|" + GmailQueryBuilder.scopeClause(for: config, narrowToJobMail: false)
        try await store.save(SyncState(account: "me@gmail.com", historyID: "1", scopeFingerprint: fingerprint, lastSyncAt: now))
        http.on("/labels", json: #"{"labels":[{"id":"Label_7","name":"Job Search","type":"user"}]}"#)
        // "tagged" got the tracked label, "rescued" left Spam, "read" only lost UNREAD.
        http.on("/history", json: """
        {"history":[{"id":"2",
          "labelsAdded":[{"message":{"id":"tagged","threadId":"t1"},"labelIds":["Label_7"]}],
          "labelsRemoved":[{"message":{"id":"rescued","threadId":"t2"},"labelIds":["SPAM"]},
                           {"message":{"id":"read","threadId":"t3"},"labelIds":["UNREAD"]}]}],"historyId":"9"}
        """)
        for id in ["tagged", "rescued", "read"] {
            http.on("/messages/\(id)", json: GmailFixture.messageJSON(id: id, from: "r@x.com", subject: "s", labels: ["Label_7"]))
        }
        let r = try await engine(http, store).sync(account: config, lookbackMonths: 4)
        #expect(Set(r.newMessages.map(\.id)) == ["tagged", "rescued"])
        #expect(http.requests(matching: "/messages/read").isEmpty)   // don't fetch for read/unread churn
        #expect(Set(http.requests(matching: "/history")[0].query("historyTypes")) == ["messageAdded", "labelAdded", "labelRemoved"])
    }
}

// MARK: - Extraction

@Suite("Regression: extraction")
struct ExtractionRegressionTests {
    let fixtures = ["recruiter_outreach", "rejection", "rtr_request"]

    func setup() async throws -> (RadarStore, MockHTTPClient) {
        let store = try RadarStore.make(inMemory: true)
        try await store.upsert(fixtures.map { name in
            var m = EmailFixture.load(name).message
            m.bodyText = m.bodyText ?? m.snippet   // some fixtures have none: no download in these tests
            return m
        })
        let http = MockHTTPClient()
        http.onAny(containing: "/threads/", json: #"{"id":"t","messages":[]}"#)
        return (store, http)
    }

    func pipeline(_ store: RadarStore, _ http: MockHTTPClient, _ extractor: StubExtractor) -> ExtractionPipeline {
        ExtractionPipeline(store: store, makeClient: http.gmailClients, extractor: extractor, model: "m", concurrency: 1)
    }

    func attempts(_ store: RadarStore) async throws -> [Int] {
        var out: [Int] = []
        for f in fixtures { out.append(try await store.processing(account: "me@gmail.com", id: f)?.attempts ?? -1) }
        return out
    }

    @Test(arguments: [
        ExtractionError.api(status: 529, message: "Overloaded"),
        ExtractionError.api(status: 429, message: "Rate limited"),
        ExtractionError.api(status: 500, message: "Server error"),
    ])
    func outagesDoNotUseUpAttempts(_ error: ExtractionError) async throws {
        let (store, http) = try await setup()
        let p = pipeline(store, http, StubExtractor { _ in throw error })
        for _ in 0..<4 { _ = try? await p.run(account: "me@gmail.com") }
        #expect(try await attempts(store) == [0, 0, 0])
        #expect(try await store.pendingExtraction(account: "me@gmail.com", maxAttempts: ExtractionPipeline.maxAttempts).count == 3)
    }

    @Test func networkErrorsDoNotUseUpAttempts() async throws {
        let (store, http) = try await setup()
        let p = pipeline(store, http, StubExtractor { _ in throw URLError(.notConnectedToInternet) })
        for _ in 0..<4 { _ = try? await p.run(account: "me@gmail.com") }
        #expect(try await attempts(store) == [0, 0, 0])
    }

    @Test func cancellationStopsTheRunWithoutUsingAttempts() async throws {
        let (store, http) = try await setup()
        let extractor = StubExtractor { _ in throw CancellationError() }
        await #expect(throws: CancellationError.self) { try await pipeline(store, http, extractor).run(account: "me@gmail.com") }
        #expect(try await attempts(store) == [0, 0, 0])
        #expect(extractor.calls.count == 1)
    }

    @Test func oneRejectedEmailDoesNotBlockTheOthers() async throws {
        let (store, http) = try await setup()
        // Whichever email is processed first is the bad one, so it can't hide behind an earlier success.
        let first = try await store.pendingOrder(account: "me@gmail.com")
        let extractor = StubExtractor { m in
            if m.id == first { throw ExtractionError.api(status: 400, message: "this input can't be processed") }
            return .notJobRelated
        }
        let summary = try await pipeline(store, http, extractor).run(account: "me@gmail.com")
        #expect(summary.analyzed == 2)
        #expect(summary.failed == 1)
        #expect(try await store.processing(account: "me@gmail.com", id: first)?.attempts == 1)
    }

    @Test func rejectionsWithNoSuccessStopTheRunWithoutUsingAttempts() async throws {
        let (store, http) = try await setup()
        let extractor = StubExtractor { _ in throw ExtractionError.api(status: 400, message: "credit balance is too low") }
        for _ in 0..<4 {
            await #expect(throws: ExtractionError.self) { try await pipeline(store, http, extractor).run(account: "me@gmail.com") }
        }
        #expect(try await attempts(store) == [0, 0, 0])
    }

    @Test func aLongOutageStopsTheRunEarly() async throws {
        let (store, http) = try await setup()
        let many = (0..<20).map { i in
            var m = EmailFixture.load("recruiter_outreach").message
            m.id = "copy\(i)"; m.threadId = "thread\(i)"
            return m
        }
        try await store.upsert(many)
        let extractor = StubExtractor { _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: URLError.self) { try await pipeline(store, http, extractor).run(account: "me@gmail.com") }
        #expect(extractor.calls.count == ExtractionPipeline.outageLimit)
    }

    @Test func emailsThatFailedBeforeGoToTheBackOfTheQueue() async throws {
        let (store, _) = try await setup()
        let all = try await store.messages(account: "me@gmail.com").sorted { $0.date < $1.date }
        for m in all { try await store.recordPrefilter(m, result: PrefilterResult(isCandidate: true, score: 5, reasons: [])) }
        try await store.recordExtractionFailure(account: "me@gmail.com", id: all[0].id, error: "x", countsAsAttempt: false)
        let order = try await store.pendingExtraction(account: "me@gmail.com", maxAttempts: 3).map(\.id)
        #expect(order == [all[1].id, all[2].id, all[0].id])
    }

    @Test func exhaustedEmailsCanBeRetried() async throws {
        let (store, http) = try await setup()
        let failing = pipeline(store, http, StubExtractor { _ in throw ExtractionError.invalid("bad") })
        for _ in 0..<ExtractionPipeline.maxAttempts { _ = try await failing.run(account: "me@gmail.com") }
        #expect(try await store.exhaustedExtractionCount(account: "me@gmail.com", maxAttempts: ExtractionPipeline.maxAttempts) == 3)

        try await store.retryExhaustedExtractions(account: "me@gmail.com", maxAttempts: ExtractionPipeline.maxAttempts)
        let summary = try await pipeline(store, http, StubExtractor { _ in .notJobRelated }).run(account: "me@gmail.com")
        #expect(summary.analyzed == 3)
        #expect(try await store.exhaustedExtractionCount(account: "me@gmail.com", maxAttempts: ExtractionPipeline.maxAttempts) == 0)
    }

    @Test func aDeletedThreadDoesNotFailTheRun() async throws {
        let (store, http) = try await setup()
        let gone = EmailFixture.load("recruiter_outreach").threadId
        http.on("/threads/\(gone)", status: 404, json: notFound)
        let p = pipeline(store, http, StubExtractor { _ in Extraction(isJobRelated: true) })
        _ = try await p.run(account: "me@gmail.com")
        #expect(try await store.threadsNeedingBackfill(account: "me@gmail.com").isEmpty)
    }
}

private extension RadarStore {
    /// The id the pipeline will pick up first: oldest first.
    func pendingOrder(account: String) throws -> String {
        try messages(account: account).min { $0.date < $1.date }!.id
    }
}

// MARK: - Per-account work

@MainActor
@Suite("Account work queue")
struct AccountWorkQueueTests {
    @MainActor final class Log { var events: [String] = [] }

    /// Lets queued tasks reach their first suspension.
    func settle() async { try? await Task.sleep(for: .milliseconds(20)) }

    @Test func workForOneAccountNeverOverlaps() async {
        let queue = AccountWorkQueue(), log = Log()
        func job(_ name: String) -> @MainActor @Sendable () async -> Void {
            { log.events.append("+\(name)"); try? await Task.sleep(for: .milliseconds(30)); log.events.append("-\(name)") }
        }
        let first = Task { await queue.run("a", job("1")) }
        await settle()
        let second = Task { await queue.run("a", job("2")) }
        await first.value; await second.value
        #expect(log.events == ["+1", "-1", "+2", "-2"])
        #expect(queue.busyAccounts.isEmpty)
    }

    @Test func stoppingCancelsWaitsAndRefusesNewWorkUntilCleanupEnds() async {
        let queue = AccountWorkQueue(), log = Log()
        let running = Task {
            await queue.run("a") {
                try? await Task.sleep(for: .seconds(30))   // ends early only if cancelled
                log.events.append(Task.isCancelled ? "cancelled" : "finished")
            }
        }
        await settle()
        let waiting = Task { await queue.run("a") { log.events.append("queued work ran") } }
        await settle()
        #expect(queue.busyAccounts == ["a"])
        await queue.stop(["a"]) {
            log.events.append("cleanup")
            await queue.run("a") { log.events.append("ran during cleanup") }
        }
        await running.value; await waiting.value
        #expect(log.events == ["cancelled", "cleanup"])
        await queue.run("a") { log.events.append("after") }
        #expect(log.events.last == "after")
    }

    @Test func cancellingTheCallerCancelsTheWork() async {
        let queue = AccountWorkQueue(), log = Log()
        let caller = Task {
            await queue.run("a") {
                try? await Task.sleep(for: .seconds(30))
                log.events.append(Task.isCancelled ? "cancelled" : "finished")
            }
        }
        await settle()
        caller.cancel()
        await caller.value
        #expect(log.events == ["cancelled"])
    }
}

// MARK: - Opportunities

@Suite("Regression: opportunities")
struct OpportunityRegressionTests {
    @Test func mergingKeepsBothNotesInAFixedOrder() {
        var d = OpportunityDecisions()
        d.notes = [key("b"): "call Friday", key("a"): "rate agreed $90"]
        d.merges[key("b")] = key("a")
        let items = [job("a", at: day(0), event: .initialOutreach),
                     job("b", from: "K <k@x.com>", at: day(1), event: .initialOutreach, company: "Other")]
        for _ in 0..<20 {
            #expect(OpportunityBuilder.build(items, decisions: d)[0].notes == "rate agreed $90\n\ncall Friday")
        }
    }

    @Test func replyingToARejectionKeepsItRejected() {
        let opps = OpportunityBuilder.build([
            job("a", thread: "T", at: day(0), event: .initialOutreach),
            job("b", thread: "T", at: day(1), event: .rejection),
            mine("r", thread: "T", at: day(2)),
        ])
        #expect(opps[0].stage == .rejected)
    }

    @Test func replyingAfterTheRecruiterReopensStillCounts() {
        let opps = OpportunityBuilder.build([
            job("a", thread: "T", at: day(0), event: .rejection),
            job("b", thread: "T", at: day(1), event: .initialOutreach),
            mine("r", thread: "T", at: day(2)),
        ])
        #expect(opps[0].stage == .discussing)
    }

    @Test func splittingOutAThreadsOnlyRecruiterEmailKeepsMyReplies() {
        let items = [job("a", thread: "T", at: day(0), event: .initialOutreach), mine("r", thread: "T", at: day(1))]
        var d = OpportunityDecisions()
        d.detached = [key("a")]
        let opps = OpportunityBuilder.build(items, decisions: d)
        #expect(opps.flatMap(\.events).map(\.message.id).sorted() == ["a", "r"])
    }

    @Test func moreThanAHundredMergesAllApply() {
        let items = (0..<121).map { i in
            job("m\(i)", from: "R\(i) <r\(i)@a\(i).example>", at: day(0, hour: Double(i)), event: .initialOutreach,
                company: "Company\(i)", title: "Role\(i)")
        }
        var d = OpportunityDecisions()
        for i in 1..<121 { d.merges[key("m\(i)")] = key("m0") }
        #expect(OpportunityBuilder.build(items, decisions: d).count == 1)
    }

    @Test func aScheduledInterviewSilencesFollowUpAndGoneQuiet() {
        // Interview booked 30 days out; I confirm straight away.
        let o = OpportunityBuilder.build([
            job("a", thread: "T", at: day(0), event: .interviewScheduled, meeting: Meeting(start: day(30), end: day(30, hour: 1))),
            mine("r", thread: "T", at: day(0, hour: 1)),
        ])[0]
        for now in [day(9), day(25), day(30, hour: 0.5)] {
            #expect(FollowUpRules.status(o, now: now, followUpBusinessDays: 5, goneQuietDays: 21, calendar: utc) == .none)
        }
        // Silence is measured from the end of the interview, not from my last email.
        let after = FollowUpRules.status(o, now: day(40), followUpBusinessDays: 5, goneQuietDays: 21, calendar: utc)
        #expect(after.needsFollowUp)
        #expect(FollowUpRules.status(o, now: day(52), followUpBusinessDays: 5, goneQuietDays: 21, calendar: utc)
                == .goneQuiet(since: day(30, hour: 1)))
    }

    @Test(arguments: [Date?.some(day(1, hour: 1)), nil])
    func aMeetingInProgressStillCountsAsUpcoming(_ end: Date?) {
        let opps = OpportunityBuilder.build([job("a", at: day(0), event: .interviewScheduled, meeting: Meeting(start: day(1), end: end))])
        #expect(FollowUpRules.upcomingInterviews(opps, now: day(1, hour: 0.5)).count == 1)
        #expect(FollowUpRules.upcomingInterviews(opps, now: day(1, hour: 1.5)).isEmpty)
    }
}
