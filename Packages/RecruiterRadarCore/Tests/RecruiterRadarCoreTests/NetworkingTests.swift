import Foundation
import Testing
@testable import RecruiterRadarCore

@Suite("RetryPolicy")
struct RetryPolicyTests {
    final class Sleeps: @unchecked Sendable {
        let lock = NSLock(); var values: [TimeInterval] = []
        func add(_ v: TimeInterval) { lock.withLock { values.append(v) } }
    }

    func policy(_ sleeps: Sleeps, max: Int = 4) -> RetryPolicy {
        RetryPolicy(maxAttempts: max, baseDelay: 1, maxDelay: 8, sleep: { sleeps.add($0) }, jitter: { 0 })
    }

    @Test func retries429ThenSucceeds() async throws {
        let http = MockHTTPClient()
        http.onSequence("/x", [(429, "{}"), (503, "{}"), (200, #"{"ok":true}"#)])
        let sleeps = Sleeps()
        let (data, r) = try await policy(sleeps).run(http, URLRequest(url: URL(string: "https://g.co/x")!))
        #expect(r.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self).contains("ok"))
        #expect(sleeps.values == [1, 2])   // exponential
    }

    @Test func honoursRetryAfterHeader() async throws {
        let http = MockHTTPClient()
        let c = Counter()
        http.on("/x") { _ in c.next() == 0 ? (429, Data(), ["Retry-After": "7"]) : (200, Data("{}".utf8), [:]) }
        let sleeps = Sleeps()
        _ = try await policy(sleeps).run(http, URLRequest(url: URL(string: "https://g.co/x")!))
        #expect(sleeps.values == [7])
    }

    @Test func givesUpAfterMaxAttempts() async throws {
        let http = MockHTTPClient()
        http.on("/x", status: 429, json: "{}")
        let sleeps = Sleeps()
        await #expect(throws: HTTPError.self) {
            try await policy(sleeps, max: 3).run(http, URLRequest(url: URL(string: "https://g.co/x")!))
        }
        #expect(http.requests.count == 3)
        #expect(sleeps.values == [1, 2])
    }

    @Test func delayIsCapped() {
        let p = RetryPolicy(baseDelay: 1, maxDelay: 8, jitter: { 0 })
        #expect(p.delay(forAttempt: 10, retryAfter: nil) == 8)
    }

    @Test func doesNotRetryClientErrors() async {
        let http = MockHTTPClient()
        http.on("/x", status: 400, json: #"{"error":{"code":400}}"#)
        await #expect(throws: HTTPError(status: 400, body: #"{"error":{"code":400}}"#)) {
            try await policy(Sleeps()).run(http, URLRequest(url: URL(string: "https://g.co/x")!))
        }
        #expect(http.requests.count == 1)
    }

    @Test func retries403OnlyForRateLimitReasons() {
        let rate = #"{"error":{"code":403,"errors":[{"reason":"userRateLimitExceeded"}]}}"#
        let perm = #"{"error":{"code":403,"errors":[{"reason":"insufficientPermissions"}]}}"#
        #expect(RetryPolicy.isRetryable(status: 403, body: rate))
        #expect(!RetryPolicy.isRetryable(status: 403, body: perm))
        #expect(RetryPolicy.isRetryable(status: 500, body: ""))
        #expect(!RetryPolicy.isRetryable(status: 404, body: ""))
    }
}
