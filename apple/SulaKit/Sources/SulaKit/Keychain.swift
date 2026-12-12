import Foundation
import Security

/// The TMDB key lives in the system keychain, never in a file or in the code.
public enum Keychain {
    private static let service = "app.wenworks.sula"

    public static func read(_ account: String) -> String? {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// Saves the value; an empty value removes the entry.
    @discardableResult
    public static func write(_ value: String, account: String) -> Bool {
        SecItemDelete(base(account) as CFDictionary)
        if value.isEmpty { return true }
        var query = base(account)
        query[kSecValueData as String] = Data(value.utf8)
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    private static func base(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
