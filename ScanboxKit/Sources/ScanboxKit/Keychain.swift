import Foundation
import Security

/// The Fintara device token as a generic password in the user's keychain.
public enum Keychain {
    private static func query(service: String = "Scanbox Fintara") -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "device-token"]
    }

    public static func read() -> String? {
        if let token = read(service: "Scanbox Fintara") { return token }
        // Moves a token saved before the app was renamed from BriefScan.
        guard let legacy = read(service: "BriefScan Fintara") else { return nil }
        write(legacy)
        SecItemDelete(query(service: "BriefScan Fintara") as CFDictionary)
        return legacy
    }

    private static func read(service: String) -> String? {
        var lookup = query(service: service)
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func write(_ token: String) {
        SecItemDelete(query() as CFDictionary)
        guard !token.isEmpty else { return }
        var item = query()
        item[kSecValueData as String] = Data(token.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }
}
