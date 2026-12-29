import Foundation
import Security

/// Plex tokens live here, never in plain settings files.
enum Keychain {
    /// iOS keeps these after an app is deleted. Somebody who deleted it meant to be signed out, so a fresh install clears them.
    private static let service: String = {
        if !UserDefaults.standard.bool(forKey: "installed") {
            SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Edition.id] as CFDictionary)
            UserDefaults.standard.set(true, forKey: "installed")
        }
        return Edition.id
    }()

    static func set(_ value: String?, for key: String) {
        if Sample.isOn { return Sample.memory.set(value, for: key) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
        guard let value, let data = value.data(using: .utf8) else { return }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        if Sample.isOn { return Sample.memory.get(key) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
