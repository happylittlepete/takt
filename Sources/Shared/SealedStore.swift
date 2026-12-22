import CryptoKit
import Foundation
import Security

enum KeyVaultError: Error {
    case unexpectedStatus(OSStatus)
}

/// Symmetric keys in the data-protection keychain, readable only by this process's
/// keychain access group, never synced, available after first unlock.
enum KeyVault {
    static func symmetricKey(account: String) throws -> SymmetricKey {
        if let data = try read(account: account) {
            return SymmetricKey(data: data)
        }
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        try store(data, account: account)
        return key
    }

    static func delete(account: String) {
        SecItemDelete(baseQuery(account: account) as CFDictionary)
    }

    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Config.keychainService,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    private static func read(account: String) throws -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound: return nil
        default: throw KeyVaultError.unexpectedStatus(status)
        }
    }

    private static func store(_ data: Data, account: String) throws {
        var query = baseQuery(account: account)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        query[kSecAttrSynchronizable as String] = false
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeyVaultError.unexpectedStatus(status) }
    }
}

/// AES-GCM sealing of JSON payloads.
struct Sealer: Sendable {
    let key: SymmetricKey

    func seal(_ plaintext: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(plaintext, using: key).combined else {
            throw CryptoKitError.incorrectParameterSize
        }
        return combined
    }

    func open(_ ciphertext: Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: ciphertext), using: key)
    }

    func seal<T: Encodable>(json value: T) throws -> Data {
        try seal(XPCCoding.encoder().encode(value))
    }

    func open<T: Decodable>(_ type: T.Type, from ciphertext: Data) throws -> T {
        try XPCCoding.decoder().decode(type, from: open(ciphertext))
    }
}
