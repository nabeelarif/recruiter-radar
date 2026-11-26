import Foundation
import Security

public enum SecretKey: Hashable, Sendable {
    case oauthClientID
    case oauthClientSecret
    case anthropicAPIKey
    case refreshToken(account: String)

    /// The Keychain `kSecAttrAccount` value for this secret.
    public var account: String {
        switch self {
        case .oauthClientID: "google.oauth.clientID"
        case .oauthClientSecret: "google.oauth.clientSecret"
        case .anthropicAPIKey: "anthropic.apiKey"
        case .refreshToken(let email): "google.refreshToken.\(email.lowercased())"
        }
    }
}

public protocol SecretStore: Sendable {
    /// Setting `nil` or an empty string deletes the secret.
    func set(_ value: String?, for key: SecretKey) throws
    func get(_ key: SecretKey) throws -> String?
    func removeAll() throws
}

public struct KeychainError: Error, Equatable, CustomStringConvertible {
    public let status: OSStatus
    public var description: String {
        let msg = SecCopyErrorMessageString(status, nil) as String? ?? "unknown"
        return "Keychain error \(status): \(msg)"
    }
}

/// Generic-password Keychain storage, one service per app.
public struct KeychainSecretStore: SecretStore {
    public let service: String

    public init(service: String = "com.nabeelarifcodes.RecruiterRadar") {
        self.service = service
    }

    private func baseQuery(_ key: SecretKey) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.account,
        ]
    }

    public func set(_ value: String?, for key: SecretKey) throws {
        guard let value, !value.isEmpty else {
            let status = SecItemDelete(baseQuery(key) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        let data = Data(value.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(baseQuery(key) as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery(key)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            add[kSecAttrLabel as String] = "Recruiter Radar – \(key.account)"
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func get(_ key: SecretKey) throws -> String? {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else { throw KeychainError(status: status) }
        return String(data: data, encoding: .utf8)
    }

    public func removeAll() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        // On macOS SecItemDelete may remove one match per call; loop until empty.
        for _ in 0..<500 {
            let status = SecItemDelete(query as CFDictionary)
            if status == errSecItemNotFound { return }
            guard status == errSecSuccess else { throw KeychainError(status: status) }
        }
    }
}

/// Thread-safe in-memory store for tests and SwiftUI previews.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private var values: [String: String] = [:]
    private let lock = NSLock()

    public init(_ initial: [SecretKey: String] = [:]) {
        for (k, v) in initial { values[k.account] = v }
    }

    public func set(_ value: String?, for key: SecretKey) throws {
        lock.withLock {
            if let value, !value.isEmpty { values[key.account] = value } else { values[key.account] = nil }
        }
    }

    public func get(_ key: SecretKey) throws -> String? {
        lock.withLock { values[key.account] }
    }

    public func removeAll() throws {
        lock.withLock { values.removeAll() }
    }
}
