import Foundation
import Security
import StationKit

/// Station credentials in the Keychain, readable only on this device while it is unlocked.
enum CredentialVault {
    struct Failure: Error { let status: OSStatus }

    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.tx5dr.ios.station",
         kSecAttrAccount as String: id.uuidString]
    }

    static func credential(for id: UUID) -> StationCredential? {
        var query = query(id)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(StationCredential.self, from: data)
    }

    /// Replaces the stored credential; nil removes it.
    static func store(_ credential: StationCredential?, for id: UUID) throws {
        let removed = SecItemDelete(query(id) as CFDictionary)
        guard removed == errSecSuccess || removed == errSecItemNotFound else { throw Failure(status: removed) }
        guard let credential else { return }
        var item = query(id)
        item[kSecValueData as String] = try JSONEncoder().encode(credential)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw Failure(status: added) }
    }
}
