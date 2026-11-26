import Foundation
import Testing
@testable import RecruiterRadarCore

@Suite("RadarStore")
struct RadarStoreTests {
    func msg(_ id: String, thread: String = "t", account: String = "a@gmail.com", labels: [String] = ["INBOX"], body: String? = nil, date: TimeInterval = 1_790_000_000) -> EmailMessage {
        EmailMessage(id: id, threadId: thread, account: account, from: EmailAddress(email: "r@agency.com"),
                     subject: "Role \(id)", date: Date(timeIntervalSince1970: date), labelIds: labels, bodyText: body)
    }

    @Test func upsertIsIdempotentAndUpdatesLabelsAndBody() async throws {
        let store = try RadarStore.make(inMemory: true)
        #expect(try await store.upsert([msg("1"), msg("2")]) == 2)
        #expect(try await store.upsert([msg("1", labels: ["INBOX", "STARRED"], body: "full body")]) == 0)
        let m = try #require(try await store.message(account: "a@gmail.com", id: "1"))
        #expect(m.labelIds == ["INBOX", "STARRED"])
        #expect(m.bodyText == "full body")
        // a later metadata-only update must not wipe the body
        try await store.upsert([msg("1")])
        #expect(try await store.message(account: "a@gmail.com", id: "1")?.bodyText == "full body")
        #expect(try await store.messageCount() == 2)
    }

    @Test func accountsAreIsolated() async throws {
        let store = try RadarStore.make(inMemory: true)
        try await store.upsert([msg("1"), msg("1", account: "b@gmail.com")])
        #expect(try await store.messageCount(account: "a@gmail.com") == 1)
        try await store.deleteAll(account: "a@gmail.com")
        #expect(try await store.messageCount(account: "a@gmail.com") == 0)
        #expect(try await store.messageCount(account: "b@gmail.com") == 1)
    }

    @Test func messagesSortedNewestFirstAndThreadQuery() async throws {
        let store = try RadarStore.make(inMemory: true)
        try await store.upsert([msg("old", thread: "T", date: 1), msg("new", thread: "T", date: 2), msg("x", thread: "U", date: 3)])
        #expect(try await store.messages(account: "a@gmail.com").map(\.id) == ["x", "new", "old"])
        #expect(try await store.messages(account: "a@gmail.com", threadID: "T").map(\.id) == ["old", "new"])
    }

    @Test func syncStateRoundTripsAndResets() async throws {
        let store = try RadarStore.make(inMemory: true)
        #expect(try await store.syncState(account: "a@gmail.com").historyID == nil)
        try await store.save(SyncState(account: "a@gmail.com", historyID: "42", scopeFingerprint: "f", lastError: "boom"))
        let s = try await store.syncState(account: "a@gmail.com")
        #expect(s.historyID == "42"); #expect(s.lastError == "boom")
        try await store.deleteEverything()
        #expect(try await store.syncState(account: "a@gmail.com").historyID == nil)
    }
}

@Suite("SyncEngine")
struct SyncEngineTests {
    let account = GmailAccountConfig(email: "me@gmail.com")
    let now = Date(timeIntervalSince1970: 1_795_000_000)

    func engine(_ http: MockHTTPClient, _ store: RadarStore) -> SyncEngine {
        let now = self.now
        return SyncEngine(store: store, makeClient: { GmailClient(account: $0, http: http, tokens: StaticTokenSource("t"), retry: noSleepRetry) },
                          now: { now }, concurrency: 3)
    }

    func serveMessages(_ http: MockHTTPClient, _ messages: [String: String]) {
        for (id, json) in messages { http.on("/messages/\(id)", json: json) }
    }

    @Test func fullSyncThenIncrementalViaHistory() async throws {
        let http = MockHTTPClient()
        let store = try RadarStore.make(inMemory: true)
        http.on("/profile", json: #"{"emailAddress":"me@gmail.com","historyId":"500"}"#)
        http.on("/messages", json: #"{"messages":[{"id":"a","threadId":"ta"},{"id":"b","threadId":"tb"}]}"#)
        serveMessages(http, [
            "a": GmailFixture.messageJSON(id: "a", threadId: "ta", from: "rec@agency.com", subject: "iOS role"),
            "b": GmailFixture.messageJSON(id: "b", threadId: "tb", from: "news@x.com", subject: "Newsletter"),
        ])
        let e = engine(http, store)

        let first = try await e.sync(account: account, lookbackMonths: 4)
        #expect(first.mode == .full)
        #expect(Set(first.newMessages.map(\.id)) == ["a", "b"])
        let q = try #require(http.requests(matching: "/messages").first?.query("q").first)
        #expect(q.hasPrefix("after:"))
        #expect(q.hasSuffix("in:inbox"))
        var state = try await store.syncState(account: "me@gmail.com")
        #expect(state.historyID == "500")
        #expect(state.lastSyncAt == now)

        // Incremental: one new inbox message, one sent reply in a known thread, one unrelated sent mail, one spam.
        http.on("/history", json: #"{"history":[{"id":"501","messagesAdded":[{"message":{"id":"c","threadId":"tc"}},{"message":{"id":"r","threadId":"ta"}},{"message":{"id":"s","threadId":"ts"}},{"message":{"id":"z","threadId":"tz"}}]}],"historyId":"520"}"#)
        serveMessages(http, [
            "c": GmailFixture.messageJSON(id: "c", threadId: "tc", from: "talent@corp.com", subject: "Interview"),
            "r": GmailFixture.messageJSON(id: "r", threadId: "ta", from: "me@gmail.com", subject: "Re: iOS role", labels: ["SENT"]),
            "s": GmailFixture.messageJSON(id: "s", threadId: "ts", from: "me@gmail.com", subject: "Dinner?", labels: ["SENT"]),
            "z": GmailFixture.messageJSON(id: "z", threadId: "tz", from: "x@spam.com", subject: "Win", labels: ["SPAM", "INBOX"]),
        ])
        let second = try await e.sync(account: account, lookbackMonths: 4)
        #expect(second.mode == .incremental)
        #expect(Set(second.newMessages.map(\.id)) == ["c", "r"])
        state = try await store.syncState(account: "me@gmail.com")
        #expect(state.historyID == "520")
        #expect(try await store.messageCount(account: "me@gmail.com") == 4)
    }

    @Test func expiredHistoryFallsBackToFullSync() async throws {
        let http = MockHTTPClient()
        let store = try RadarStore.make(inMemory: true)
        let fp = "4|in:inbox"
        try await store.save(SyncState(account: "me@gmail.com", historyID: "1", scopeFingerprint: fp))
        http.on("/history", status: 404, json: #"{"error":{"code":404}}"#)
        http.on("/profile", json: #"{"emailAddress":"me@gmail.com","historyId":"900"}"#)
        http.on("/messages", json: #"{"messages":[{"id":"a","threadId":"ta"}]}"#)
        serveMessages(http, ["a": GmailFixture.messageJSON(id: "a", from: "r@x.com", subject: "s")])
        let r = try await engine(http, store).sync(account: account, lookbackMonths: 4)
        #expect(r.mode == .full)
        #expect(try await store.syncState(account: "me@gmail.com").historyID == "900")
    }

    @Test func changingLookbackOrLabelsTriggersFullResyncWithoutRefetchingKnownMessages() async throws {
        let http = MockHTTPClient()
        let store = try RadarStore.make(inMemory: true)
        http.on("/profile", json: #"{"emailAddress":"me@gmail.com","historyId":"10"}"#)
        http.on("/messages", json: #"{"messages":[{"id":"a","threadId":"ta"}]}"#)
        serveMessages(http, ["a": GmailFixture.messageJSON(id: "a", from: "r@x.com", subject: "s")])
        let e = engine(http, store)
        _ = try await e.sync(account: account, lookbackMonths: 4)
        let r = try await e.sync(account: account, lookbackMonths: 6)
        #expect(r.mode == .full)
        #expect(r.newMessages.isEmpty)
        #expect(http.requests(matching: "/messages/a").count == 1)
    }

    @Test func failureIsRecordedOnSyncState() async throws {
        let http = MockHTTPClient()
        let store = try RadarStore.make(inMemory: true)
        http.on("/profile", status: 403, json: #"{"error":{"code":403,"errors":[{"reason":"insufficientPermissions"}]}}"#)
        await #expect(throws: HTTPError.self) { try await engine(http, store).sync(account: account, lookbackMonths: 4) }
        #expect(try await store.syncState(account: "me@gmail.com").lastError?.contains("403") == true)
    }

    @Test func keepRules() {
        let base = EmailMessage(id: "1", threadId: "t", account: "me@gmail.com", from: EmailAddress(email: "a@b.com"), subject: "", date: .now)
        var m = base; m.labelIds = ["INBOX"]
        #expect(SyncEngine.keep(m, labelIDs: ["INBOX"], knownThreads: []))
        m.labelIds = ["SENT"]
        #expect(!SyncEngine.keep(m, labelIDs: ["INBOX"], knownThreads: []))
        #expect(SyncEngine.keep(m, labelIDs: ["INBOX"], knownThreads: ["t"]))
        m.labelIds = ["TRASH"]
        #expect(!SyncEngine.keep(m, labelIDs: ["INBOX"], knownThreads: ["t"]))
    }
}
