import Foundation
import Security

/// Where streak keys, invite secrets, identity keys and my record names live (plan V2.1, review finding 3).
/// Accounts look like `"<kind>.<streakID>.<generation>"`.
protocol KeyStore: AnyObject {
    func set(_ data: Data, for account: String) throws
    func get(_ account: String) -> Data?
    func delete(_ account: String)
    /// Every account that starts with `prefix` (for "delete all my shared data" and account switches).
    func accounts(prefix: String) -> [String]
}

enum KeyAccount {
    static func streakKey(_ streak: UUID, generation: Int) -> String { "k.\(streak.uuidString.lowercased()).\(generation)" }
    static func invite(_ streak: UUID) -> String { "j.\(streak.uuidString.lowercased())" }
    static func identity(_ streak: UUID) -> String { "id.\(streak.uuidString.lowercased())" }
    static func recordName(_ streak: UUID, generation: Int) -> String { "rn.\(streak.uuidString.lowercased()).\(generation)" }
    static func all(_ streak: UUID) -> [String] { ["k.", "j.", "id.", "rn."].map { $0 + streak.uuidString.lowercased() } }
}

enum KeyStoreError: Error, Equatable { case keychain(OSStatus) }

/// iCloud Keychain: `kSecAttrSynchronizable` so a new phone or a second device on the same Apple ID gets the keys
/// (uses no iCloud storage quota), and `AfterFirstUnlock`, never `ThisDeviceOnly`, so encrypted backups keep them.
/// With iCloud Keychain off the items stay on this phone (plan V2.1 lost-key path). UNVERIFIED(U-P14).
final class KeychainKeyStore: KeyStore {
    let service: String

    init(service: String = "com.christinezhou.funstreak.sharedstreaks") { self.service = service }

    private func base(_ account: String? = nil) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrSynchronizable as String: kCFBooleanTrue as Any]
        if let account { q[kSecAttrAccount as String] = account }
        return q
    }

    func set(_ data: Data, for account: String) throws {
        let attrs: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        var status = SecItemUpdate(base(account) as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(base(account).merging(attrs) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeyStoreError.keychain(status) }
    }

    func get(_ account: String) -> Data? {
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    func delete(_ account: String) { SecItemDelete(base(account) as CFDictionary) }

    func accounts(prefix: String) -> [String] {
        var q = base()
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let items = out as? [[String: Any]] else { return [] }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }.filter { $0.hasPrefix(prefix) }.sorted()
    }
}

/// For tests and for UI tests that must not touch the real Keychain.
final class InMemoryKeyStore: KeyStore {
    private var items: [String: Data] = [:]
    func set(_ data: Data, for account: String) throws { items[account] = data }
    func get(_ account: String) -> Data? { items[account] }
    func delete(_ account: String) { items[account] = nil }
    func accounts(prefix: String) -> [String] { items.keys.filter { $0.hasPrefix(prefix) }.sorted() }
}
