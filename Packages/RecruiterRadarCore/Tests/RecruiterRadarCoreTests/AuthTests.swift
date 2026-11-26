import Foundation
import Testing
@testable import RecruiterRadarCore

@Suite("PKCE")
struct PKCETests {
    @Test func matchesRFC7636Vector() {
        let p = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        #expect(p.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect(p.method == "S256")
    }

    @Test func generatedVerifierIsURLSafeAndLongEnough() {
        let p = PKCE.generate()
        #expect((43...128).contains(p.verifier.count))
        #expect(p.verifier.allSatisfy { $0.isLetter || $0.isNumber || "-_".contains($0) })
        #expect(PKCE.generate().verifier != p.verifier)
    }
}

@Suite("Google OAuth")
struct GoogleOAuthTests {
    let config = GoogleOAuthConfig(clientID: "cid.apps.googleusercontent.com", clientSecret: "shh")
    let redirect = URL(string: "http://127.0.0.1:53682")!

    @Test func authorizationURLHasPKCEOfflineAndReadonlyScopeOnly() throws {
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        let url = GoogleOAuth.authorizationURL(config: config, redirectURI: redirect, pkce: pkce, state: "st8", loginHint: "a@gmail.com")
        let items = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
        #expect(url.host == "accounts.google.com")
        #expect(items["client_id"] == config.clientID)
        #expect(items["redirect_uri"] == "http://127.0.0.1:53682")
        #expect(items["response_type"] == "code")
        #expect(items["scope"] == "https://www.googleapis.com/auth/gmail.readonly")
        #expect(items["code_challenge"] == pkce.challenge)
        #expect(items["code_challenge_method"] == "S256")
        #expect(items["access_type"] == "offline")
        #expect(items["state"] == "st8")
        #expect(items["login_hint"] == "a@gmail.com")
        #expect(items["prompt"]?.contains("consent") == true)
    }

    @Test func tokenExchangeIsFormEncodedWithVerifier() {
        let req = GoogleOAuth.tokenExchangeRequest(config: config, code: "4/abc+def", redirectURI: redirect, verifier: "ver")
        #expect(req.httpMethod == "POST")
        #expect(req.url?.absoluteString == "https://oauth2.googleapis.com/token")
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        let f = req.formFields
        #expect(f["code"] == "4/abc+def")
        #expect(f["grant_type"] == "authorization_code")
        #expect(f["code_verifier"] == "ver")
        #expect(f["redirect_uri"] == "http://127.0.0.1:53682")
        #expect(f["client_secret"] == "shh")
        // '+' and '/' must be percent-encoded on the wire
        #expect(String(decoding: req.httpBody!, as: UTF8.self).contains("code=4%2Fabc%2Bdef"))
    }

    @Test func refreshRequest() {
        let f = GoogleOAuth.refreshRequest(config: config, refreshToken: "1//rt").formFields
        #expect(f["grant_type"] == "refresh_token")
        #expect(f["refresh_token"] == "1//rt")
    }

    @Test func parsesRedirectCode() throws {
        let code = try GoogleOAuth.authorizationCode(fromRedirectTarget: "/?state=xyz&code=4%2F0Ab&scope=gmail", expectedState: "xyz")
        #expect(code == "4/0Ab")
    }

    @Test func rejectsStateMismatchAndDenial() {
        #expect(throws: OAuthError.stateMismatch) {
            try GoogleOAuth.authorizationCode(fromRedirectTarget: "/?state=evil&code=c", expectedState: "xyz")
        }
        #expect(throws: OAuthError.accessDenied("access_denied")) {
            try GoogleOAuth.authorizationCode(fromRedirectTarget: "/?error=access_denied&state=xyz", expectedState: "xyz")
        }
        #expect(throws: OAuthError.missingCode) {
            try GoogleOAuth.authorizationCode(fromRedirectTarget: "/?state=xyz", expectedState: "xyz")
        }
    }
}

@Suite("Loopback redirect server")
struct LoopbackServerTests {
    @Test func capturesRedirectTarget() async throws {
        let server = try await LoopbackRedirectServer.start()
        defer { server.stop() }
        #expect(server.port > 0)
        let url = URL(string: "\(server.redirectURI.absoluteString)/?code=abc&state=s1")!
        async let target = server.waitForCallback(timeout: .seconds(10))
        let (data, response) = try await URLSession.shared.data(from: url)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self).contains("signed in"))
        #expect(try await target == "/?code=abc&state=s1")
    }

    @Test func timesOut() async throws {
        let server = try await LoopbackRedirectServer.start()
        defer { server.stop() }
        await #expect(throws: OAuthError.timedOut) {
            try await server.waitForCallback(timeout: .milliseconds(100))
        }
    }
}

@Suite("TokenProvider")
struct TokenProviderTests {
    let config = GoogleOAuthConfig(clientID: "cid", clientSecret: "sec")

    @Test func refreshesOnceAndCaches() async throws {
        let http = MockHTTPClient()
        http.on("/token", json: #"{"access_token":"ya29.A","expires_in":3600,"token_type":"Bearer"}"#)
        let secrets = InMemorySecretStore([.refreshToken(account: "a@gmail.com"): "rt"])
        let cfg = config
        let p = TokenProvider(secrets: secrets, http: http, config: { cfg })
        #expect(try await p.accessToken(for: "a@gmail.com") == "ya29.A")
        #expect(try await p.accessToken(for: "a@gmail.com") == "ya29.A")
        #expect(http.requests(matching: "/token").count == 1)
        #expect(http.requests.first?.formFields["refresh_token"] == "rt")
    }

    @Test func refreshesAgainWhenExpiredOrInvalidated() async throws {
        let http = MockHTTPClient()
        http.on("/token", json: #"{"access_token":"ya29.B","expires_in":30}"#)   // < 60s safety margin
        let secrets = InMemorySecretStore([.refreshToken(account: "a@gmail.com"): "rt"])
        let cfg = config
        let p = TokenProvider(secrets: secrets, http: http, config: { cfg })
        _ = try await p.accessToken(for: "a@gmail.com")
        _ = try await p.accessToken(for: "a@gmail.com")
        #expect(http.requests.count == 2)
    }

    @Test func invalidGrantMeansReauthorize() async throws {
        let http = MockHTTPClient()
        http.on("/token", status: 400, json: #"{"error":"invalid_grant","error_description":"Token has been expired or revoked."}"#)
        let secrets = InMemorySecretStore([.refreshToken(account: "a@gmail.com"): "rt"])
        let cfg = config
        let p = TokenProvider(secrets: secrets, http: http, config: { cfg })
        await #expect(throws: OAuthError.reauthorizationRequired(account: "a@gmail.com")) {
            try await p.accessToken(for: "a@gmail.com")
        }
    }

    @Test func missingRefreshTokenMeansReauthorize() async {
        let cfg = config
        let p = TokenProvider(secrets: InMemorySecretStore(), http: MockHTTPClient(), config: { cfg })
        await #expect(throws: OAuthError.reauthorizationRequired(account: "x@gmail.com")) {
            try await p.accessToken(for: "x@gmail.com")
        }
    }

    @Test func signInExchangeStoresRefreshTokenUnderProfileEmail() async throws {
        let http = MockHTTPClient()
        http.on("/token", json: #"{"access_token":"ya29.C","expires_in":3600,"refresh_token":"1//new"}"#)
        http.on("/profile", json: #"{"emailAddress":"Jane@Example.com","messagesTotal":10,"historyId":"77"}"#)
        let secrets = InMemorySecretStore()
        let flow = GoogleSignInFlow(http: http, secrets: secrets)
        let r = try await flow.exchange(code: "c", config: config, redirect: URL(string: "http://127.0.0.1:1")!, verifier: "v")
        #expect(r.email == "jane@example.com")
        #expect(try secrets.get(.refreshToken(account: "jane@example.com")) == "1//new")
        #expect(http.requests(matching: "/profile").first?.value(forHTTPHeaderField: "Authorization") == "Bearer ya29.C")
    }

    @Test func signInWithoutRefreshTokenFails() async {
        let http = MockHTTPClient()
        http.on("/token", json: #"{"access_token":"ya29.C","expires_in":3600}"#)
        let flow = GoogleSignInFlow(http: http, secrets: InMemorySecretStore())
        await #expect(throws: OAuthError.missingRefreshToken) {
            try await flow.exchange(code: "c", config: config, redirect: URL(string: "http://127.0.0.1:1")!, verifier: "v")
        }
    }
}
