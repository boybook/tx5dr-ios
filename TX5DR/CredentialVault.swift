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

    static func credential(for id: UUID) throws -> StationCredential? {
        var query = query(id)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return try JSONDecoder().decode(StationCredential.self, from: data)
    }

    /// Replaces the stored credential; nil removes it.
    static func store(_ credential: StationCredential?, for id: UUID) throws {
        guard let credential else {
            let removed = SecItemDelete(query(id) as CFDictionary)
            guard removed == errSecSuccess || removed == errSecItemNotFound else { throw Failure(status: removed) }
            return
        }
        let data = try JSONEncoder().encode(credential)
        let updated = SecItemUpdate(query(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw Failure(status: updated) }
        var item = query(id)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw Failure(status: added) }
    }
}
