import AIROOMCore
import AIROOMCrypto
import AIROOMFiles
import Foundation
import WinSDK

public enum DeviceKeyError: Error, Equatable {
    /// Saved work is there, but the key that opens it is not. A new key would make
    /// that work unreadable for good, so none is made.
    case missing(URL)
    /// Windows does not give the key back: another account or another computer
    /// wrote it, or the account's password was reset from outside.
    case locked(UInt32)
    /// The two files hold different keys and neither can be shown to be the right
    /// one. Both stay as they are.
    case conflicting(URL)
}

/// Seals what one data folder keeps with AES-256-GCM. The key belongs to the
/// folder; Windows wraps it for the current account (DPAPI), so a copied folder
/// cannot be opened elsewhere. Portable exports exist for that.
public struct DeviceKeyProtector: StateProtector {
    static let fileName = "device-key.dpapi", spareName = "device-key.spare.dpapi"
    private let key: Data

    /// Call it with the folder's `DataFolderLock` held.
    public init(root: URL) throws {
        let files = FileManager.default
        let file = root.appendingPathComponent(Self.fileName), spare = root.appendingPathComponent(Self.spareName)
        var failure: UInt32?, found: [(key: Data, wrapped: Data)] = [], unusable: [URL] = []
        for candidate in [file, spare] {
            guard files.fileExists(atPath: candidate.path) else { unusable.append(candidate); continue }
            let wrapped = try Data(contentsOf: candidate)
            do { found.append((try Self.unwrap(wrapped), wrapped)) }
            catch DeviceKeyError.locked(let code) { failure = failure ?? code; unusable.append(candidate) }
        }
        if let first = found.first, found.allSatisfy({ $0.key == first.key }) {
            key = first.key
            // One damaged small file must not cost every conversation.
            for lost in unusable { try? Self.save(first.wrapped, to: lost) }
            return
        }
        if !found.isEmpty {
            // Someone brought in one file of another folder. Only the saved work can tell which
            // key is its own, and the other file may be the only copy of a key that matters.
            let fitting = found.filter { LocalStateStore.savedStateOpens(in: root, with: DeviceKeyProtector(key: $0.key)) == true }
            guard fitting.count == 1 else { throw DeviceKeyError.conflicting(file) }
            key = fitting[0].key
            return
        }
        if let failure { throw DeviceKeyError.locked(failure) }
        let others = try files.fileExists(atPath: root.path) ? files.contentsOfDirectory(atPath: root.path) : []
        let sealed = ["state.aesgcm", "attachments", "backups"], underway = [".pending-project-", ".material-"]
        if others.contains(where: { name in sealed.contains(name) || underway.contains(where: name.hasPrefix) }) { throw DeviceKeyError.missing(file) }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let fresh = try SystemRandom.bytes(32), wrapped = try Self.wrap(fresh)
        // Nothing may be sealed with a key that Windows does not give back.
        guard try Self.unwrap(wrapped) == fresh else { throw StateProtectionError.encryptionUnavailable }
        try Self.save(wrapped, to: spare)
        try Self.save(wrapped, to: file)
        key = fresh
    }

    private init(key: Data) { self.key = key }

    public func seal(_ plaintext: Data) throws -> Data { try AuthenticatedCipher.sealCombined(plaintext, key: key) }
    public func open(_ ciphertext: Data) throws -> Data { try AuthenticatedCipher.openCombined(ciphertext, key: key) }

    private static func save(_ wrapped: Data, to file: URL) throws {
        let temporary = file.deletingLastPathComponent().appendingPathComponent(".key-\(UUID())")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try wrapped.write(to: temporary, options: .withoutOverwriting)
        try FilePublication.publish(temporary, to: file)
    }

    private static func wrap(_ data: Data) throws -> Data {
        guard let wrapped = run(data, { CryptProtectData($0, nil, nil, nil, nil, DWORD(CRYPTPROTECT_UI_FORBIDDEN), $1) }) else {
            throw StateProtectionError.encryptionUnavailable
        }
        return wrapped
    }

    private static func unwrap(_ data: Data) throws -> Data {
        guard let key = run(data, { CryptUnprotectData($0, nil, nil, nil, nil, DWORD(CRYPTPROTECT_UI_FORBIDDEN), $1) }) else {
            throw DeviceKeyError.locked(GetLastError())
        }
        guard key.count == 32 else { throw DeviceKeyError.locked(DWORD(ERROR_INVALID_DATA)) }
        return key
    }

    private static func run(_ input: Data, _ call: (UnsafeMutablePointer<DATA_BLOB>, UnsafeMutablePointer<DATA_BLOB>) -> Bool) -> Data? {
        var bytes = [UInt8](input), output = DATA_BLOB()
        let succeeded = bytes.withUnsafeMutableBufferPointer { buffer in
            var blob = DATA_BLOB(cbData: DWORD(buffer.count), pbData: buffer.baseAddress)
            return call(&blob, &output)
        }
        guard succeeded, let data = output.pbData else { return nil }
        defer { LocalFree(data) }
        return Data(bytes: data, count: Int(output.cbData))
    }
}

enum SystemRandom {
    static func bytes(_ count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard BCryptGenRandom(nil, &bytes, ULONG(count), ULONG(BCRYPT_USE_SYSTEM_PREFERRED_RNG)) == 0 else {
            throw StateProtectionError.encryptionUnavailable
        }
        return Data(bytes)
    }
}
