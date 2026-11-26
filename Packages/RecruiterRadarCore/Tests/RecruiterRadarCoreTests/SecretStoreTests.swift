import Foundation
import Testing
@testable import RecruiterRadarCore

/// Shared behaviour every SecretStore must satisfy.
private func exerciseStore(_ store: any SecretStore) throws {
    #expect(try store.get(.anthropicAPIKey) == nil)

    try store.set("sk-ant-1", for: .anthropicAPIKey)
    #expect(try store.get(.anthropicAPIKey) == "sk-ant-1")

    try store.set("sk-ant-2", for: .anthropicAPIKey)          // overwrite
    #expect(try store.get(.anthropicAPIKey) == "sk-ant-2")

    try store.set("rt-a", for: .refreshToken(account: "a@gmail.com"))
    try store.set("rt-b", for: .refreshToken(account: "b@gmail.com"))
    #expect(try store.get(.refreshToken(account: "a@gmail.com")) == "rt-a")
    #expect(try store.get(.refreshToken(account: "b@gmail.com")) == "rt-b")

    try store.set(nil, for: .refreshToken(account: "a@gmail.com"))  // delete
    #expect(try store.get(.refreshToken(account: "a@gmail.com")) == nil)
    #expect(try store.get(.refreshToken(account: "b@gmail.com")) == "rt-b")

    try store.set(nil, for: .oauthClientSecret)               // deleting a missing key is fine

    try store.removeAll()
    #expect(try store.get(.anthropicAPIKey) == nil)
    #expect(try store.get(.refreshToken(account: "b@gmail.com")) == nil)
}

@Suite("SecretStore")
struct SecretStoreTests {
    @Test func keyAccountNamesAreStableAndDistinct() {
        #expect(SecretKey.anthropicAPIKey.account == "anthropic.apiKey")
        #expect(SecretKey.oauthClientID.account == "google.oauth.clientID")
        #expect(SecretKey.oauthClientSecret.account == "google.oauth.clientSecret")
        #expect(SecretKey.refreshToken(account: "A@Gmail.com").account == "google.refreshToken.a@gmail.com")
    }

    @Test func inMemoryStoreBehaves() throws {
        try exerciseStore(InMemorySecretStore())
    }

    @Test func emptyStringIsTreatedAsDelete() throws {
        let store = InMemorySecretStore()
        try store.set("x", for: .anthropicAPIKey)
        try store.set("", for: .anthropicAPIKey)
        #expect(try store.get(.anthropicAPIKey) == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RR_SKIP_KEYCHAIN_TESTS"] == nil))
    func keychainStoreBehaves() throws {
        let store = KeychainSecretStore(service: "com.nabeelarifcodes.RecruiterRadar.tests.\(UUID().uuidString)")
        defer { try? store.removeAll() }
        try exerciseStore(store)
    }
}
