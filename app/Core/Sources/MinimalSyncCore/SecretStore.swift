import Foundation
import Security

/// Keeps the secret in the Keychain: this device only, never in iCloud Keychain or backups
/// that move to another device. One secret per install.
public struct SecretStore: Sendable {
    public enum Failure: Error, Equatable { case keychain(OSStatus), corrupt }

    public let service: String
    public let account: String

    public init(service: String = "com.example.minimalsync", account: String = "secret") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    /// The stored secret, or nil when there is none yet.
    public func load() throws -> Secret? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard let data = item as? Data, let secret = Secret(bytes: data) else { throw Failure.corrupt }
        return secret
    }

    /// Stores `secret`, replacing any earlier one.
    public func save(_ secret: Secret) throws {
        try delete()
        var q = query
        q[kSecValueData as String] = secret.bytes
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure.keychain(status) }
    }

    /// The stored secret, or a new one that is stored first (first setup).
    public func loadOrCreate() throws -> Secret {
        if let secret = try load() { return secret }
        let secret = Secret.generate()
        try save(secret)
        return secret
    }

    /// Replaces the secret with a new one (re-pairing).
    @discardableResult
    public func rotate() throws -> Secret {
        let secret = Secret.generate()
        try save(secret)
        return secret
    }

    public func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain(status) }
    }
}
