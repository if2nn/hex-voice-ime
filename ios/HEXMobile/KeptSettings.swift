import Foundation
import Security

/// The app's keychain copy of the service keys and addresses (see `CloudSettings.syncKept`).
/// The keychain entry outlives the app's containers, so an update or a reinstall signed by
/// the same Apple ID finds the keys again.
nonisolated enum KeptSettings {
    private static var query: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "anomaly.hex.mobile.settings",
        kSecAttrAccount as String: "cloud",
    ] }

    static func sync(_ settings: CloudSettings = CloudSettings()) {
        settings.syncKept(read: read, write: write)
    }

    static func read() -> [String: String]? {
        var item: CFTypeRef?
        var lookup = query
        lookup[kSecReturnData as String] = true
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: data)
    }

    static func write(_ values: [String: String]) {
        guard let data = try? JSONEncoder().encode(values) else { return }
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }
}
