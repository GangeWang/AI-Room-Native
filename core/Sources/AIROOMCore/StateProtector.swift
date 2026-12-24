import Foundation

/// Device-bound protection supplied by the host for state, attachments and receipts.
public protocol StateProtector {
    func seal(_ plaintext: Data) throws -> Data
    func open(_ ciphertext: Data) throws -> Data
}

public enum StateProtectionError: Error, LocalizedError {
    case keychain(OSStatusCode)
    case invalidCiphertext
    case encryptionUnavailable

    public var errorDescription: String? {
        switch self {
        case .keychain(let code): return RuntimeNote.keychainFailed.text("\(code)")
        case .invalidCiphertext: return RuntimeNote.stateUnreadable.text()
        case .encryptionUnavailable: return RuntimeNote.encryptionUnavailable.text()
        }
    }
}
// Cross-platform representation of OSStatus without importing Security on Linux.
public typealias OSStatusCode = Int32
