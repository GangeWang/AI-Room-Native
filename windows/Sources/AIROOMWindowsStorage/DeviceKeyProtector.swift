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
    typealias Inspected = (data: Data, identity: WorkspaceIdentity)
    private let key: Data

    /// Call it with the folder's `DataFolderLock` held.
    public init(root: URL) throws {
        let files = FileManager.default
        let file = root.appendingPathComponent(Self.fileName), spare = root.appendingPathComponent(Self.spareName)
        var failure: UInt32?, found: [(key: Data, wrapped: Data)] = [], unusable: [(url: URL, previous: Inspected?)] = []
        for candidate in [file, spare] {
            guard let entry = try TransactionFiles().entry(at: candidate) else { unusable.append((candidate, nil)); continue }
            guard entry.kind == .regular else { throw DeviceKeyError.conflicting(candidate) }
            let previous = try WorkspaceRoot.readRegularFile(candidate)
            do { found.append((try AccountSecret.unwrapKey(previous.data), previous.data)) }
            catch DeviceKeyError.locked(let code) { failure = failure ?? code; unusable.append((candidate, previous)) }
        }
        if let first = found.first, found.allSatisfy({ $0.key == first.key }) {
            key = first.key
            // A key Windows cannot open may still be the right one on its original
            // computer. Never replace it on the strength of an unrelated valid key.
            if !unusable.isEmpty {
                let opens = LocalStateStore.savedStateOpens(in: root, with: DeviceKeyProtector(key: first.key))
                if opens == true {
                    for lost in unusable { try? Self.save(first.wrapped, to: lost.url, preserving: lost.previous) }
                } else if failure != nil {
                    throw DeviceKeyError.conflicting(file)
                }
            }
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
        let sealed = ["state.aesgcm", "attachments", "backups"], underway = [".pending-project-", ".material-", Self.fileName + ".unreadable-", Self.spareName + ".unreadable-"]
        for item in others {
            let name = item.lowercased()
            if sealed.contains(name) || underway.contains(where: name.hasPrefix) { throw DeviceKeyError.missing(file) }
        }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let fresh = try SystemRandom.bytes(32), wrapped = try AccountSecret.wrap(fresh)
        // Nothing may be sealed with a key that Windows does not give back.
        guard try AccountSecret.unwrapKey(wrapped) == fresh else { throw StateProtectionError.encryptionUnavailable }
        try Self.save(wrapped, to: spare)
        try Self.save(wrapped, to: file)
        key = fresh
    }

    private init(key: Data) { self.key = key }

    public func seal(_ plaintext: Data) throws -> Data { try AuthenticatedCipher.sealCombined(plaintext, key: key) }
    public func open(_ ciphertext: Data) throws -> Data { try AuthenticatedCipher.openCombined(ciphertext, key: key) }

    /// A file this account cannot read can still belong to the original
    /// machine. Move that exact file aside and leave it available for recovery.
    static func save(_ wrapped: Data, to file: URL, preserving previous: Inspected? = nil) throws {
        let directory = try WorkspaceRoot(file.deletingLastPathComponent())
        let name = file.lastPathComponent
        try directory.publishNew(wrapped, at: name, preserving: previous.map {
            ($0.data, $0.identity, name + ".unreadable-\(UUID())")
        })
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
