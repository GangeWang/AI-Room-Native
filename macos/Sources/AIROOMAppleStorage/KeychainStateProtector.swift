import Foundation
import AIROOMCore
import Security
import CryptoKit

public final class KeychainStateProtector: StateProtector {
    private static let service = "dev.airoom.native.state.v1"
    private static let account = "local-state-aes256-gcm"

    private let key: () throws -> SymmetricKey

    public init() { key = Self.deviceKey }

    // A test host can exercise the real file cipher without touching the login Keychain.
    package init(key: @escaping () throws -> SymmetricKey) { self.key = key }

    private static func deviceKey() throws -> SymmetricKey {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        let code = SecItemCopyMatching(query as CFDictionary, &result)
        if code == errSecSuccess, let raw = result as? Data, raw.count == 32 { return SymmetricKey(data: raw) }
        guard code == errSecItemNotFound else { throw StateProtectionError.keychain(code) }
        var random = Data(count: 32)
        let status = random.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, 32, bytes.baseAddress!)
        }
        guard status == errSecSuccess else { throw StateProtectionError.keychain(status) }
        var item = query
        item.removeValue(forKey: kSecReturnData as String)
        item.removeValue(forKey: kSecMatchLimit as String)
        item[kSecValueData as String] = random
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        if added == errSecDuplicateItem {
            var latest: CFTypeRef?
            let again = SecItemCopyMatching(query as CFDictionary, &latest)
            if again == errSecSuccess, let bytes = latest as? Data, bytes.count == 32 { return SymmetricKey(data: bytes) }
            throw StateProtectionError.keychain(again)
        }
        guard added == errSecSuccess else { throw StateProtectionError.keychain(added) }
        return SymmetricKey(data: random)
    }

    public func seal(_ plaintext: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(plaintext, using: key()).combined else {
            throw StateProtectionError.invalidCiphertext
        }
        return combined
    }
    public func open(_ ciphertext: Data) throws -> Data {
        try AES.GCM.open(try AES.GCM.SealedBox(combined: ciphertext), using: key())
    }
}
