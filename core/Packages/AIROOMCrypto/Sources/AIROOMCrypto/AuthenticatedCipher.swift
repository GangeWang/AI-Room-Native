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

    /// Opens a detached message.
    public static func open(_ ciphertext: Data, nonce: Data, tag: Data, key: Data) throws -> Data {
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: ciphertext, tag: tag)
        return try AES.GCM.open(box, using: SymmetricKey(data: key))
    }
}
