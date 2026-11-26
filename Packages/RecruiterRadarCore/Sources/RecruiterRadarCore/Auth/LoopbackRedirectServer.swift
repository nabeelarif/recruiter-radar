import Foundation
import Network

/// One-shot HTTP listener on 127.0.0.1:<random port> that captures Google's OAuth redirect.
public final class LoopbackRedirectServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "RecruiterRadar.LoopbackRedirectServer")
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Error>?
    private var pending: Result<String, Error>?

    public var port: UInt16 { listener.port?.rawValue ?? 0 }
    public var redirectURI: URL { URL(string: "http://127.0.0.1:\(port)")! }

    private init() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: params)
    }

    public static func start() async throws -> LoopbackRedirectServer {
        let server = try LoopbackRedirectServer()
        try await server.listen()
        return server
    }

    private func listen() async throws {
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        let once = OnceFlag()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if once.fire() { cont.resume() }
                case .failed(let error):
                    if once.fire() { cont.resume(throwing: error) } else { self?.finish(.failure(error)) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    public func stop() {
        listener.cancel()
        finish(.failure(CancellationError()))
    }

    /// Waits for the browser to hit the redirect URI and returns the request target (path + query).
    public func waitForCallback(timeout: Duration = .seconds(300)) async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { try await self.nextTarget() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw OAuthError.timedOut
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    private func nextTarget() async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
                lock.withLock {
                    if let pending {
                        self.pending = nil
                        cont.resume(with: pending)
                    } else {
                        continuation = cont
                    }
                }
            }
        } onCancel: {
            self.finish(.failure(CancellationError()))
        }
    }

    private func finish(_ result: Result<String, Error>) {
        lock.withLock {
            if let c = continuation {
                continuation = nil
                c.resume(with: result)
            } else if pending == nil, case .success = result {
                pending = result
            }
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            let text = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            let parts = (text.components(separatedBy: "\r\n").first ?? "").split(separator: " ")
            guard parts.count >= 2, parts[0] == "GET" else {
                Self.respond(connection, status: "400 Bad Request", html: "Bad request")
                return
            }
            let target = String(parts[1])
            if target.hasPrefix("/favicon") {
                Self.respond(connection, status: "404 Not Found", html: "")
                return
            }
            let failed = target.contains("error=")
            Self.respond(connection, status: "200 OK", html: Self.page(success: !failed))
            self?.finish(.success(target))
        }
    }

    private static func respond(_ c: NWConnection, status: String, html: String) {
        let body = Data(html.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
    }

    private static func page(success: Bool) -> String {
        let title = success ? "You're signed in" : "Sign-in was cancelled"
        let detail = success ? "You can close this tab and return to Recruiter Radar." : "Return to Recruiter Radar to try again."
        return """
        <!doctype html><html><head><meta charset="utf-8"><title>Recruiter Radar</title>
        <style>body{font:16px -apple-system,system-ui;display:grid;place-items:center;height:100vh;margin:0;background:#f5f5f7;color:#1d1d1f}
        @media(prefers-color-scheme:dark){body{background:#1d1d1f;color:#f5f5f7}}div{text-align:center}h1{font-weight:600}</style></head>
        <body><div><h1>\(title)</h1><p>\(detail)</p></div></body></html>
        """
    }
}

final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func fire() -> Bool { lock.withLock { if fired { return false }; fired = true; return true } }
}
