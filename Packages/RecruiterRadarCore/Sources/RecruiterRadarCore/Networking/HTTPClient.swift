import Foundation

public protocol HTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionHTTPClient: HTTPClient {
    private let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

public struct HTTPError: Error, Equatable, Sendable, LocalizedError {
    public let status: Int
    public let body: String
    public init(status: Int, body: String) { self.status = status; self.body = body }

    /// Google APIs put a machine-readable reason in error.errors[0].reason or error.status.
    public var googleReason: String? {
        struct Envelope: Decodable {
            struct E: Decodable { struct R: Decodable { let reason: String? }; let errors: [R]?; let status: String? }
            let error: E?
        }
        guard let env = try? JSONDecoder().decode(Envelope.self, from: Data(body.utf8)) else { return nil }
        return env.error?.errors?.first?.reason ?? env.error?.status
    }

    public var isRateLimit: Bool {
        status == 429 || (status == 403 && ["rateLimitExceeded", "userRateLimitExceeded", "RESOURCE_EXHAUSTED"].contains(googleReason ?? ""))
    }

    public var errorDescription: String? {
        if isRateLimit { return "Gmail rate limit reached" }
        return "HTTP \(status)\(googleReason.map { " (\($0))" } ?? "")"
    }
}

extension URLRequest {
    static func form(_ url: URL, _ fields: [(String, String)]) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(fields.map { "\($0.0.formEncoded)=\($0.1.formEncoded)" }.joined(separator: "&").utf8)
        return req
    }
}

extension String {
    var formEncoded: String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
}

extension Data {
    var base64URLEncoded: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URLEncoded s: String) {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        b = b.filter { !$0.isWhitespace }
        while b.count % 4 != 0 { b.append("=") }
        self.init(base64Encoded: b)
    }
}
