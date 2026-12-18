import Foundation
import AIROOMCore
import CryptoKit
import CommonCrypto
import Security

public struct AppleExportCryptography: PortableExportCryptography {
    public init() {}

    public func randomBytes(_ count: Int) throws -> Data {
        guard count == PortableExportCodec.saltLength else { throw PortableExportError.cryptoUnavailable }
        var bytes = Data(count: count)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        guard status == errSecSuccess else { throw StateProtectionError.keychain(status) }
        return bytes
    }

    private func key(password: String, salt: Data, rounds: UInt32) throws -> SymmetricKey {
        // Same characters typed on another Mac may arrive in another Unicode form.
        let secret = Data(password.precomposedStringWithCanonicalMapping.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        let status = secret.withUnsafeBytes { pw in
            salt.withUnsafeBytes { s in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                     pw.baseAddress?.assumingMemoryBound(to: Int8.self), secret.count,
                                     s.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds, &derived, derived.count)
            }
        }
        guard status == kCCSuccess else { throw PortableExportError.cryptoUnavailable }
        defer { derived.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        return SymmetricKey(data: derived)
    }

    public func encrypt(_ plaintext: Data, password: String, salt: Data, rounds: UInt32, header: Data) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: key(password: password, salt: salt, rounds: rounds), authenticating: header)
        guard let combined = box.combined else { throw StateProtectionError.invalidCiphertext }
        return combined
    }

    public func decrypt(_ ciphertext: Data, password: String, salt: Data, rounds: UInt32, header: Data) throws -> Data {
        do {
            let box = try AES.GCM.SealedBox(combined: ciphertext)
            return try AES.GCM.open(box, using: key(password: password, salt: salt, rounds: rounds), authenticating: header)
        } catch { throw PortableExportError.wrongPasswordOrDamaged }
    }
}
