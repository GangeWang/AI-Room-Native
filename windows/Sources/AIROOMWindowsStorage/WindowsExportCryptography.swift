import AIROOMCore
import AIROOMCrypto
import Foundation
import WinSDK

/// The same password cipher as on a Mac, so either side opens the other's exports.
public struct WindowsExportCryptography: PortableExportCryptography {
    public init() {}

    public func randomBytes(_ count: Int) throws -> Data { try SystemRandom.bytes(count) }

    private func key(password: String, salt: Data, rounds: UInt32) throws -> Data {
        // Same characters typed on another computer may arrive in another Unicode form.
        var secret = [UInt8](password.precomposedStringWithCanonicalMapping.utf8), salt = [UInt8](salt)
        var derived = [UInt8](repeating: 0, count: 32), algorithm: BCRYPT_ALG_HANDLE?
        let opened = "SHA256".withCString(encodedAs: UTF16.self) {
            BCryptOpenAlgorithmProvider(&algorithm, $0, nil, ULONG(BCRYPT_ALG_HANDLE_HMAC_FLAG))
        }
        guard opened == 0 else { throw PortableExportError.cryptoUnavailable }
        defer { BCryptCloseAlgorithmProvider(algorithm, 0) }
        guard BCryptDeriveKeyPBKDF2(algorithm, &secret, ULONG(secret.count), &salt, ULONG(salt.count), UInt64(rounds),
                                    &derived, ULONG(derived.count), 0) == 0 else { throw PortableExportError.cryptoUnavailable }
        return Data(derived)
    }

    public func encrypt(_ plaintext: Data, password: String, salt: Data, rounds: UInt32, header: Data) throws -> Data {
        try AuthenticatedCipher.sealCombined(plaintext, key: key(password: password, salt: salt, rounds: rounds), authenticating: header)
    }

    public func decrypt(_ ciphertext: Data, password: String, salt: Data, rounds: UInt32, header: Data) throws -> Data {
        let key = try key(password: password, salt: salt, rounds: rounds)
        do { return try AuthenticatedCipher.openCombined(ciphertext, key: key, authenticating: header) }
        catch { throw PortableExportError.wrongPasswordOrDamaged }
    }
}
