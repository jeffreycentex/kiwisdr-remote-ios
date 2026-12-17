import Foundation
import Security

/// Minimal generic-password Keychain wrapper for the receiver passwords.
///
/// Items are stored under service `org.jeffreyrandow.KiwiRemote`, scoped per
/// normalized host (`password@<host>`, `exemptionPassword@<host>`), readable
/// after the first unlock (so a reconnect while the phone is locked during
/// background playback still works). Passwords never go to UserDefaults.
enum Keychain {
    static let service = "org.jeffreyrandow.KiwiRemote"

    enum Account {
        /// Legacy global keys from before per-host scoping (migrated on launch).
        static let legacyPassword = "password"
        static let legacyExemptionPassword = "exemptionPassword"

        static func password(forHost host: String) -> String {
            "password@\(host)"
        }

        static func exemptionPassword(forHost host: String) -> String {
            "exemptionPassword@\(host)"
        }
    }

    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    /// The stored value, or nil if there is none (or it can't be read).
    static func get(_ account: String) -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Stores `value`; an empty string deletes the item. Returns false on a
    /// Keychain error.
    @discardableResult
    static func set(_ value: String, for account: String) -> Bool {
        guard !value.isEmpty else { return delete(account) }
        let data = Data(value.utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let query = baseQuery(account: account)
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return true }
        guard updateStatus == errSecItemNotFound else { return false }
        var addQuery = query
        for (key, value) in attributes { addQuery[key] = value }
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    /// Removes the item. Returns true if it is gone (including "was never there").
    @discardableResult
    static func delete(_ account: String) -> Bool {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
