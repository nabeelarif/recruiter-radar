import Foundation

/// Exponential backoff with jitter for Google API rate limits and transient failures.
public struct RetryPolicy: Sendable {
    public var maxAttempts: Int
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval
    public var sleep: @Sendable (TimeInterval) async throws -> Void
    public var jitter: @Sendable () -> Double
    /// When false, rate-limit responses are returned to the caller immediately (a QuotaBudget handles them).
    public var retriesRateLimits = true

    public init(maxAttempts: Int = 5,
                baseDelay: TimeInterval = 1,
                maxDelay: TimeInterval = 32,
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
                jitter: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) }) {
        self.maxAttempts = maxAttempts
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.sleep = sleep
        self.jitter = jitter
    }

    public static let `default` = RetryPolicy()

    public static func isRetryable(status: Int, body: String) -> Bool {
        switch status {
        case 429, 500, 502, 503, 504, 529: return true   // 529 = Anthropic overloaded
        case 403:
            let reason = HTTPError(status: status, body: body).googleReason ?? ""
            return ["rateLimitExceeded", "userRateLimitExceeded", "RESOURCE_EXHAUSTED"].contains(reason)
        default: return false
        }
    }

    public func delay(forAttempt attempt: Int, retryAfter: TimeInterval?) -> TimeInterval {
        if let retryAfter, retryAfter > 0 { return min(retryAfter, maxDelay * 2) }
        let exp = baseDelay * pow(2, Double(max(0, attempt - 1)))
        return min(maxDelay, exp) + jitter()
    }

    public func run(_ client: any HTTPClient, _ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            attempt += 1
            do {
                let (data, response) = try await client.send(request)
                if (200..<300).contains(response.statusCode) { return (data, response) }
                let body = String(decoding: data, as: UTF8.self)
                let error = HTTPError(status: response.statusCode, body: body)
                let retryable = error.isRateLimit ? retriesRateLimits : Self.isRetryable(status: response.statusCode, body: body)
                guard retryable, attempt < maxAttempts else {
                    throw error
                }
                let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
                try await sleep(delay(forAttempt: attempt, retryAfter: retryAfter))
            } catch let error as URLError where Self.isTransient(error) && attempt < maxAttempts {
                try await sleep(delay(forAttempt: attempt, retryAfter: nil))
            }
        }
    }

    static func isTransient(_ e: URLError) -> Bool {
        [.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost, .dnsLookupFailed].contains(e.code)
    }
}
