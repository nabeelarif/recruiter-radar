import Foundation

public struct GoogleOAuthConfig: Equatable, Sendable {
    public var clientID: String
    public var clientSecret: String
    public var authorizationEndpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    public var tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    public static let gmailReadonlyScope = "https://www.googleapis.com/auth/gmail.readonly"
    public var scopes = [GoogleOAuthConfig.gmailReadonlyScope]

    public init(clientID: String, clientSecret: String) {
        self.clientID = clientID
        self.clientSecret = clientSecret
    }

    public static func load(from secrets: any SecretStore) throws -> GoogleOAuthConfig {
        guard let id = try secrets.get(.oauthClientID), let secret = try secrets.get(.oauthClientSecret) else {
            throw OAuthError.notConfigured
        }
        return GoogleOAuthConfig(clientID: id, clientSecret: secret)
    }
}

public enum OAuthError: Error, Equatable, Sendable, LocalizedError {
    case notConfigured
    case stateMismatch
    case accessDenied(String)
    case missingCode
    case missingRefreshToken
    case timedOut
    case reauthorizationRequired(account: String)
    case tokenEndpoint(status: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: "Add your Google OAuth client ID and secret in Settings → API Keys."
        case .stateMismatch: "Sign-in response didn't match the request. Please try again."
        case .accessDenied(let e): "Google sign-in was cancelled or denied (\(e))."
        case .missingCode: "Google didn't return an authorization code."
        case .missingRefreshToken: "Google didn't return a refresh token. Remove the app at myaccount.google.com/permissions and try again."
        case .timedOut: "Timed out waiting for Google sign-in."
        case .reauthorizationRequired(let a): "\(a) needs to sign in again (tokens for apps in Google “Testing” mode expire after 7 days)."
        case .tokenEndpoint(let s, let m): "Google token error \(s): \(m)"
        }
    }
}

public struct TokenResponse: Decodable, Equatable, Sendable {
    public let accessToken: String
    public let expiresIn: Int
    public let refreshToken: String?
    public let scope: String?
    public let tokenType: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token", expiresIn = "expires_in", refreshToken = "refresh_token"
        case scope, tokenType = "token_type"
    }
}

/// Pure request/response helpers for Google's installed-app OAuth flow.
public enum GoogleOAuth {
    public static func authorizationURL(config: GoogleOAuthConfig, redirectURI: URL, pkce: PKCE,
                                        state: String, loginHint: String? = nil) -> URL {
        var c = URLComponents(url: config.authorizationEndpoint, resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI.absoluteString),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: config.scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: pkce.method),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent select_account"),
        ]
        if let loginHint { items.append(URLQueryItem(name: "login_hint", value: loginHint)) }
        c.queryItems = items
        return c.url!
    }

    public static func tokenExchangeRequest(config: GoogleOAuthConfig, code: String, redirectURI: URL, verifier: String) -> URLRequest {
        .form(config.tokenEndpoint, [
            ("code", code),
            ("client_id", config.clientID),
            ("client_secret", config.clientSecret),
            ("redirect_uri", redirectURI.absoluteString),
            ("grant_type", "authorization_code"),
            ("code_verifier", verifier),
        ])
    }

    public static func refreshRequest(config: GoogleOAuthConfig, refreshToken: String) -> URLRequest {
        .form(config.tokenEndpoint, [
            ("client_id", config.clientID),
            ("client_secret", config.clientSecret),
            ("refresh_token", refreshToken),
            ("grant_type", "refresh_token"),
        ])
    }

    /// Parses the request target the loopback server received, e.g. `/?code=…&state=…`.
    public static func authorizationCode(fromRedirectTarget target: String, expectedState: String) throws -> String {
        guard let c = URLComponents(string: "http://127.0.0.1" + (target.hasPrefix("/") ? target : "/" + target)) else {
            throw OAuthError.missingCode
        }
        let q = Dictionary((c.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        if let err = q["error"] { throw OAuthError.accessDenied(err) }
        guard q["state"] == expectedState else { throw OAuthError.stateMismatch }
        guard let code = q["code"], !code.isEmpty else { throw OAuthError.missingCode }
        return code
    }

    static func tokenError(status: Int, data: Data) -> OAuthError {
        struct E: Decodable { let error: String?; let error_description: String? }
        let e = try? JSONDecoder().decode(E.self, from: data)
        return .tokenEndpoint(status: status, message: [e?.error, e?.error_description].compactMap { $0 }.joined(separator: ": "))
    }
}
