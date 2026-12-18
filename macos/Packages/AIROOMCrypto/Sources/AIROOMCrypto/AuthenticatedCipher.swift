import Foundation
#if os(macOS)
import CryptoKit
#else
import Crypto
#endif

/// Opens a detached AES-GCM message. The caller owns the wire format and key selection.
public enum AuthenticatedCipher {
    public static func open(_ ciphertext: Data, nonce: Data, tag: Data, key: Data) throws -> Data {
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: ciphertext, tag: tag)
        return try AES.GCM.open(box, using: SymmetricKey(data: key))
    }
}
