import Foundation
import Testing
@testable import RecruiterRadarCore

/// Fake clock whose sleep advances time instantly.
final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSince1970: 1_000_000)
    private(set) var slept: [TimeInterval] = []
    var now: Date { lock.withLock { t } }
    func sleep(_ s: TimeInterval) { lock.withLock { slept.append(s); t = t.addingTimeInterval(s) } }
}

@Suite("QuotaBudget")
struct QuotaBudgetTests {
    func budget(_ clock: FakeClock, perMinute: Int = 600) -> QuotaBudget {
        QuotaBudget(unitsPerMinute: perMinute, now: { clock.now }, sleep: { clock.sleep($0) })
    }

    @Test func spendsInitialBurstWithoutWaiting() async throws {
        let clock = FakeClock()
        let b = budget(clock)                     // burst = 150 units
        for _ in 0..<7 { try await b.spend(20) }  // 140 units
        #expect(clock.slept.isEmpty)
    }

    @Test func throttlesToUnitsPerMinute() async throws {
        let clock = FakeClock()
        let b = budget(clock)                     // 600/min = 10 units/s
        let start = clock.now
        for _ in 0..<30 { try await b.spend(20) } // 600 units; 150 burst → 450 more at 10/s = 45s
        let elapsed = clock.now.timeIntervalSince(start)
        #expect(elapsed >= 44 && elapsed <= 46)
    }

    @Test func pauseBlocksAllSpendingAndNotifies() async throws {
        let clock = FakeClock()
        let b = budget(clock)
        let notified = Counter()
        await b.setOnPause { _ in _ = notified.next() }
        let start = clock.now
        await b.pause(for: 60)
        try await b.spend(1)
        #expect(clock.now.timeIntervalSince(start) >= 60)
        #expect(notified.value == 1)
    }

    @Test func pauseBackoffGrowsAndCaps() {
        #expect(GmailClient.pauseSeconds(afterRateLimit: 1) == 60)
        #expect(GmailClient.pauseSeconds(afterRateLimit: 2) == 90)
        #expect(GmailClient.pauseSeconds(afterRateLimit: 10) == 300)
    }
}

@Suite("Rate-limit recovery")
struct RateLimitRecoveryTests {
    static let rateLimited = #"{"error":{"code":403,"message":"Quota exceeded","errors":[{"reason":"rateLimitExceeded"}]}}"#

    @Test func clientPausesAccountAndResumesAfterRateLimit() async throws {
        let clock = FakeClock()
        let budget = QuotaBudget(unitsPerMinute: 5_000, now: { clock.now }, sleep: { clock.sleep($0) })
        let http = MockHTTPClient()
        http.onSequence("/profile", [(403, Self.rateLimited), (429, "{}"), (200, #"{"emailAddress":"a@gmail.com","historyId":"9"}"#)])
        let client = GmailClient(account: "a@gmail.com", http: http, tokens: StaticTokenSource("t"), retry: noSleepRetry, budget: budget)
        #expect(try await client.profile().historyId == "9")
        #expect(http.requests.count == 3)          // no rapid-fire internal retries
        #expect(clock.slept.reduce(0, +) >= 150)   // 60s + 90s pauses
    }

    @Test func givesUpAfterMaxPauses() async throws {
        let clock = FakeClock()
        let budget = QuotaBudget(now: { clock.now }, sleep: { clock.sleep($0) })
        let http = MockHTTPClient()
        http.on("/profile", status: 403, json: Self.rateLimited)
        let client = GmailClient(account: "a@gmail.com", http: http, tokens: StaticTokenSource("t"), retry: noSleepRetry, budget: budget, maxRateLimitPauses: 2)
        await #expect(throws: HTTPError.self) { try await client.profile() }
        #expect(http.requests.count == 3)
    }

    @Test func rateLimitErrorIsRecognisedAndReadable() {
        let e = HTTPError(status: 403, body: Self.rateLimited)
        #expect(e.isRateLimit)
        #expect(e.localizedDescription == "Gmail rate limit reached")
        #expect(!HTTPError(status: 403, body: #"{"error":{"errors":[{"reason":"forbidden"}]}}"#).isRateLimit)
    }

    @Test func narrowedQueryAddsJobKeywords() {
        let q = GmailQueryBuilder.query(for: GmailAccountConfig(email: "a@gmail.com"), after: Date(timeIntervalSince1970: 0), narrowToJobMail: true)
        #expect(q.hasPrefix("after:0 in:inbox {recruiter "))
        #expect(q.contains("from:linkedin.com"))
        #expect(q.contains("\"right to represent\""))
        #expect(q.hasSuffix("}"))
    }

    @Test func togglingNarrowingTriggersFullResync() async throws {
        let http = MockHTTPClient()
        let store = try RadarStore.make(inMemory: true)
        http.on("/profile", json: #"{"emailAddress":"me@gmail.com","historyId":"10"}"#)
        http.on("/messages", json: #"{"messages":[]}"#)
        http.on("/history", json: #"{"historyId":"11"}"#)
        let engine = SyncEngine(store: store, makeClient: { GmailClient(account: $0, http: http, tokens: StaticTokenSource("t"), retry: noSleepRetry) })
        let a = GmailAccountConfig(email: "me@gmail.com")
        #expect(try await engine.sync(account: a, lookbackMonths: 4, narrowToJobMail: true).mode == .full)
        #expect(try await engine.sync(account: a, lookbackMonths: 4, narrowToJobMail: true).mode == .incremental)
        #expect(try await engine.sync(account: a, lookbackMonths: 4, narrowToJobMail: false).mode == .full)
    }
}
