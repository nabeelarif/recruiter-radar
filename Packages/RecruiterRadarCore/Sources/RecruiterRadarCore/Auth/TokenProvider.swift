import Foundation

public protocol AccessTokenSource: Sendable {
    func accessToken(for account: String) async throws -> String
    func invalidate(account: String) async
}

/// Exchanges Keychain refresh tokens for short-lived access tokens, caching and de-duplicating refreshes.
public actor TokenProvider: AccessTokenSource {
    private let secrets: any SecretStore
    private let http: any HTTPClient
    private let config: @Sendable () throws -> GoogleOAuthConfig
    private let now: @Sendable () -> Date
    private var cache: [String: (token: String, expiry: Date)] = [:]
    private var inFlight: [String: Task<String, Error>] = [:]

    public init(secrets: any SecretStore,
                http: any HTTPClient = URLSessionHTTPClient(),
                config: @escaping @Sendable () throws -> GoogleOAuthConfig,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.secrets = secrets
        self.http = http
        self.config = config
        self.now = now
    }

    public func seed(account: String, accessToken: String, expiresIn: Int) {
        cache[account] = (accessToken, now().addingTimeInterval(TimeInterval(expiresIn)))
    }

    public func accessToken(for account: String) async throws -> String {
        if let c = cache[account], c.expiry > now().addingTimeInterval(60) { return c.token }
        if let task = inFlight[account] { return try await task.value }
        let task = Task { try await refresh(account: account) }
        inFlight[account] = task
        defer { inFlight[account] = nil }
        return try await task.value
    }

    public func invalidate(account: String) {
        cache[account] = nil
    }

    private func refresh(account: String) async throws -> String {
        guard let refreshToken = try secrets.get(.refreshToken(account: account)) else {
            throw OAuthError.reauthorizationRequired(account: account)
        }
        let (data, response) = try await http.send(GoogleOAuth.refreshRequest(config: try config(), refreshToken: refreshToken))
        guard (200..<300).contains(response.statusCode) else {
            let err = GoogleOAuth.tokenError(status: response.statusCode, data: data)
            if case .tokenEndpoint(_, let msg) = err, msg.hasPrefix("invalid_grant") {
                throw OAuthError.reauthorizationRequired(account: account)
            }
            throw err
        }
        let token = try JSONDecoder().decode(TokenResponse.self, from: data)
        cache[account] = (token.accessToken, now().addingTimeInterval(TimeInterval(token.expiresIn)))
        return token.accessToken
    }
}

/// Fixed token, used during sign-in before the refresh token is stored.
public struct StaticTokenSource: AccessTokenSource {
    let token: String
    public init(_ token: String) { self.token = token }
    public func accessToken(for account: String) async throws -> String { token }
    public func invalidate(account: String) async {}
}

public struct SignInResult: Sendable, Equatable {
    public let email: String
    public let accessToken: String
    public let expiresIn: Int
}

/// Orchestrates browser sign-in: loopback server → consent → code exchange → profile lookup → Keychain.
public struct GoogleSignInFlow: Sendable {
    let http: any HTTPClient
    let secrets: any SecretStore

    public init(http: any HTTPClient = URLSessionHTTPClient(), secrets: any SecretStore) {
        self.http = http
        self.secrets = secrets
    }

    public func signIn(loginHint: String? = nil, openURL: @escaping @Sendable (URL) async -> Void) async throws -> SignInResult {
        let config = try GoogleOAuthConfig.load(from: secrets)
        let server = try await LoopbackRedirectServer.start()
        defer { server.stop() }

        let pkce = PKCE.generate()
        let state = PKCE.randomURLSafeString(byteCount: 16)
        let redirect = server.redirectURI
        await openURL(GoogleOAuth.authorizationURL(config: config, redirectURI: redirect, pkce: pkce, state: state, loginHint: loginHint))

        let target = try await server.waitForCallback()
        let code = try GoogleOAuth.authorizationCode(fromRedirectTarget: target, expectedState: state)
        return try await exchange(code: code, config: config, redirect: redirect, verifier: pkce.verifier)
    }

    func exchange(code: String, config: GoogleOAuthConfig, redirect: URL, verifier: String) async throws -> SignInResult {
        let (data, response) = try await http.send(GoogleOAuth.tokenExchangeRequest(config: config, code: code, redirectURI: redirect, verifier: verifier))
        guard (200..<300).contains(response.statusCode) else { throw GoogleOAuth.tokenError(status: response.statusCode, data: data) }
        let token = try JSONDecoder().decode(TokenResponse.self, from: data)
        guard let refresh = token.refreshToken else { throw OAuthError.missingRefreshToken }

        let profile = try await GmailClient(account: "me", http: http, tokens: StaticTokenSource(token.accessToken)).profile()
        let email = profile.emailAddress.lowercased()
        try secrets.set(refresh, for: .refreshToken(account: email))
        return SignInResult(email: email, accessToken: token.accessToken, expiresIn: token.expiresIn)
    }
}
