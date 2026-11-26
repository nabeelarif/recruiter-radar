import Foundation
@testable import RecruiterRadarCore

/// Routes requests to handlers by URL path suffix; records every request.
final class MockHTTPClient: HTTPClient, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, Data, [String: String])
    private let lock = NSLock()
    private var routes: [(String, Handler)] = []
    private(set) var requests: [URLRequest] = []

    func on(_ pathSuffix: String, _ handler: @escaping Handler) {
        lock.withLock { routes.append((pathSuffix, handler)) }
    }

    func on(_ pathSuffix: String, status: Int = 200, json: String, headers: [String: String] = [:]) {
        on(pathSuffix) { _ in (status, Data(json.utf8), headers) }
    }

    /// Returns responses in order for successive calls to the same route.
    func onSequence(_ pathSuffix: String, _ responses: [(Int, String)]) {
        let counter = Counter()
        on(pathSuffix) { _ in
            let i = min(counter.next(), responses.count - 1)
            return (responses[i].0, Data(responses[i].1.utf8), [:])
        }
    }

    /// Fallback handler for any path containing `fragment` (checked after exact-suffix routes).
    func onAny(containing fragment: String, json: String) {
        lock.withLock { fallbacks.append((fragment, { _ in (200, Data(json.utf8), [:]) })) }
    }
    private var fallbacks: [(String, Handler)] = []

    func requests(matching suffix: String) -> [URLRequest] {
        lock.withLock { requests.filter { $0.url!.path.hasSuffix(suffix) } }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let handler: Handler? = lock.withLock {
            requests.append(request)
            let path = request.url!.path
            return routes.last(where: { path.hasSuffix($0.0) })?.1 ?? fallbacks.last(where: { path.contains($0.0) })?.1
        }
        guard let handler else { throw URLError(.unsupportedURL) }
        let (status, data, headers) = try handler(request)
        return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.withLock { defer { n += 1 }; return n } }
    var value: Int { lock.withLock { n } }
}

extension URLRequest {
    var formFields: [String: String] {
        let body = String(decoding: httpBody ?? Data(), as: UTF8.self)
        var out: [String: String] = [:]
        for pair in body.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }

    func query(_ name: String) -> [String] {
        URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == name }.compactMap(\.value) ?? []
    }
}

let noSleepRetry = RetryPolicy(maxAttempts: 4, sleep: { _ in }, jitter: { 0 })

extension MockHTTPClient {
    /// A `makeClient` backed by this mock, with a fixed token and no retry delays.
    var gmailClients: @Sendable (String) -> GmailClient {
        { [self] account in GmailClient(account: account, http: self, tokens: StaticTokenSource("t"), retry: noSleepRetry) }
    }
}
