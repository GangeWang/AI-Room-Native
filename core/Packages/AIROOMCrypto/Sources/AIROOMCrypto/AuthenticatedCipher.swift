import Foundation
#if os(macOS)
import CryptoKit
#else
import Crypto
#endif

/// AES-GCM. The caller owns the wire format and key selection.
public enum AuthenticatedCipher {
    /// Nonce, ciphertext and tag in one piece, as `openCombined` takes them.
    public static func sealCombined(_ plaintext: Data, key: Data, authenticating header: Data = Data()) throws -> Data {
        // Only a nonce of another length has no combined form, and this one is generated.
        try AES.GCM.seal(plaintext, using: SymmetricKey(data: key), authenticating: header).combined!
    }

    public static func openCombined(_ box: Data, key: Data, authenticating header: Data = Data()) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: box), using: SymmetricKey(data: key), authenticating: header)
    }

    /// A malformed combined box or failed authentication is different from a
    /// key provider or device error. Keep the platform error types in this module.
    public static func rejectsBox(_ error: Error) -> Bool {
        switch error {
        case CryptoKitError.incorrectParameterSize, CryptoKitError.authenticationFailure: true
        #if !os(macOS)
        // swift-crypto 3.15.1 reports failed GCM authentication as BoringSSL
        // ERR_PACK(ERR_LIB_CIPHER, CIPHER_R_BAD_DECRYPT). No other backend
        // error authorizes replacing local data. Exercise this on every upgrade.
        case CryptoKitError.underlyingCoreCryptoError(let code): code == (30 << 24 | 101)
        #endif
        default: false
        }
    }

    /// Opens a detached message.
    public static func open(_ ciphertext: Data, nonce: Data, tag: Data, key: Data) throws -> Data {
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: ciphertext, tag: tag)
        return try AES.GCM.open(box, using: SymmetricKey(data: key))
    }
}
