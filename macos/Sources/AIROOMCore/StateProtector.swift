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
        case .keychain(let code): return "Keychain error: \(code). State was not written as plaintext."
        case .invalidCiphertext: return "Encrypted state cannot be decoded or authenticated."
        case .encryptionUnavailable: return "Device encryption is unavailable. State was not written as plaintext."
        }
    }
}
// Cross-platform representation of OSStatus without importing Security on Linux.
public typealias OSStatusCode = Int32
