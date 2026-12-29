import AIROOMFiles
import Foundation

/// Saving failed and one or more new attachments could not be rolled back.
struct AttachmentRollbackError: Error {
    let cause: Error
    let remaining: [String]
}

/// New material is hard-linked into place until state is atomically published.
/// The source state disappears at commit, so restart never has to infer ownership
/// from the current topic list (which omits attachments held only by backups).
struct MaterialTransaction {
    typealias Entry = TransactionFiles.Entry

    private struct Identity: Codable, Equatable {
        let volume: UInt64
        let low: UInt64
        let high: UInt64

        init(_ entry: Entry) {
            volume = entry.volume
            low = entry.number
            high = entry.upperNumber
        }
    }

    private struct Repair: Codable {
        let vault: Identity
        let recovery: Identity
        let originals: [UUID: Identity]
    }

    private struct Manifest: Codable {
        let id: UUID
        // Mutually exclusive. Older readers require "directory" and will
        // safely ignore a wide marker rather than compare a truncated ID.
        let directory: UInt64?
        let wideDirectory: Identity?
        let encrypted: Bool
        let attachments: [UUID]
        let repair: Repair?

        init(id: UUID, directory: Entry, encrypted: Bool, attachments: [UUID], repair: Repair?) {
            self.id = id
            self.directory = directory.acceptsLegacyDirectoryNumber ? directory.number : nil
            wideDirectory = directory.acceptsLegacyDirectoryNumber ? nil : Identity(directory)
            self.encrypted = encrypted
            self.attachments = attachments
            self.repair = repair
        }

        func matches(_ entry: Entry) -> Bool {
            if let wideDirectory {
                return directory == nil && wideDirectory == Identity(entry)
            }
            return entry.acceptsLegacyDirectoryNumber && directory == entry.number
        }
    }

    let root: URL
    private let files: TransactionFiles
    private let inspect: (URL) throws -> Entry?
    private let removeLink: (URL) throws -> Void
    private let removeStage: (URL) throws -> Void

    init(root: URL, files: TransactionFiles = TransactionFiles(),
         inspect: ((URL) throws -> Entry?)? = nil,
         removeLink: ((URL) throws -> Void)? = nil,
         removeStage: ((URL) throws -> Void)? = nil) {
        self.root = root
        self.files = files
        self.inspect = inspect ?? files.entry
        self.removeLink = removeLink ?? files.unlinkIfPresent
        self.removeStage = removeStage ?? files.removeDirectory
    }

    /// Serialize recovery, publication and export, including across app processes.
    func locked<T>(_ body: () throws -> T) throws -> T {
        try files.withExclusiveAccess(to: root, body)
    }

    // An older reader must not run its new-file-only rollback on a repair.
    private func marker(_ folder: URL, repairing: Bool) -> URL {
        folder.appendingPathComponent(repairing ? "airoom-material-v2" : "airoom-material-v1")
    }

    private func recoveryFolder(_ id: UUID) -> URL {
        root.appendingPathComponent("attachment-recovery-\(id)", isDirectory: true)
    }

    private func identity(_ folder: URL) throws -> Identity {
        guard let entry = try inspect(folder), entry.kind == .directory else { throw CocoaError(.fileReadCorruptFile) }
        return Identity(entry)
    }

    private var vault: URL { root.appendingPathComponent("attachments", isDirectory: true) }

    /// This second link to the receipt appears only after every original has
    /// another name. From then on a failed read must block export and import.
    private func ready(_ folder: URL) -> URL { folder.appendingPathComponent("airoom-repair-ready") }

    private func receipt(_ folder: URL) throws -> Manifest? {
        guard let directory = try inspect(folder), directory.kind == .directory else { return nil }
        let active = try inspect(ready(folder))
        let repairing = try active != nil || inspect(marker(folder, repairing: true)) != nil
        let url = active == nil ? marker(folder, repairing: repairing) : ready(folder)
        guard try inspect(url)?.kind == .regular,
              let manifest = try? JSONDecoder().decode(Manifest.self, from: files.read(url)),
              folder.lastPathComponent == ".material-\(manifest.id)",
              (manifest.repair != nil) == repairing, manifest.matches(directory) else {
            if active != nil { throw CocoaError(.fileReadCorruptFile) }
            return nil // A legacy or unrelated directory, or interrupted setup.
        }
        return manifest
    }

    func begin(ids: [UUID], encrypted: Bool, replacing: [UUID: Entry] = [:]) throws -> URL {
        let id = UUID()
        let folder = root.appendingPathComponent(".material-\(id)", isDirectory: true)
        try files.createPrivateDirectory(folder)
        var createdRecovery = false
        do {
            guard let metadata = try inspect(folder), metadata.kind == .directory else {
                throw CocoaError(.fileNoSuchFile)
            }
            var repair: Repair?
            if !replacing.isEmpty {
                guard Set(replacing.keys).isSubset(of: ids), replacing.values.allSatisfy({ $0.kind == .regular }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let destination = recoveryFolder(id)
                try files.createPrivateDirectory(destination)
                createdRecovery = true
                repair = try Repair(vault: identity(vault), recovery: identity(destination),
                                    originals: replacing.mapValues(Identity.init))
            }
            let manifest = Manifest(id: id, directory: metadata, encrypted: encrypted, attachments: ids, repair: repair)
            try files.writeNew(JSONEncoder().encode(manifest), to: marker(folder, repairing: repair != nil))
            return folder
        } catch {
            if createdRecovery { try? files.removeEmptyDirectory(recoveryFolder(id)) }
            try? removeStage(folder)
            throw error
        }
    }

    private func file(_ id: UUID, under folder: URL) -> URL {
        folder.appendingPathComponent("attachments/\(id).aesgcm")
    }

    /// Retain each original outside the disposable stage before removing its
    /// live name. Restart can then recover even between unlink and install.
    func retainOriginals(in folder: URL, unchanged: (UUID, Data) -> Bool) throws {
        guard let manifest = try receipt(folder), let repair = manifest.repair,
              try inspect(folder.appendingPathComponent("state.aesgcm"))?.kind == .regular else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let recovery = recoveryFolder(manifest.id)
        for (id, expected) in repair.originals {
            let target = file(id, under: root)
            let kept = recovery.appendingPathComponent(target.lastPathComponent)
            guard try identity(vault) == repair.vault, try identity(recovery) == repair.recovery,
                  let old = try inspect(target), old.kind == .regular, Identity(old) == expected else {
                throw CocoaError(.fileWriteFileExists)
            }
            try files.linkExclusive(from: target, to: kept)
            guard try inspect(kept) == old, try inspect(target) == old else { throw CocoaError(.fileWriteFileExists) }
        }
        try files.linkExclusive(from: marker(folder, repairing: true), to: ready(folder))
        for (id, expected) in repair.originals {
            let target = file(id, under: root)
            let kept = recovery.appendingPathComponent(target.lastPathComponent)
            guard try identity(vault) == repair.vault, try identity(recovery) == repair.recovery,
                  let old = try inspect(kept), old.kind == .regular, Identity(old) == expected,
                  unchanged(id, try files.read(kept)), try inspect(target) == old else {
                throw CocoaError(.fileWriteFileExists)
            }
            try removeLink(target)
        }
    }

    func install(_ id: UUID, from folder: URL) throws {
        try files.linkExclusive(from: file(id, under: folder), to: file(id, under: root))
    }

    func recover(openingState: Bool = false) throws {
        let items = try files.children(of: root)
        for folder in items where folder.lastPathComponent.hasPrefix(".material-") {
            do { try finish(folder) }
            catch {
                // A leftover new file does not affect a previously saved topic.
                // A half-installed replacement changes what an old ID reads.
                if openingState, try inspect(ready(folder)) == nil { continue }
                throw error
            }
        }
    }

    /// Replaying this more than once is safe. A different live file, even
    /// one with identical bytes, belongs to somebody else and must survive.
    private func restore(_ expected: Identity, repair: Repair, recovery: URL,
                         source: URL, target: URL, active: Bool) throws {
        guard try identity(vault) == repair.vault, try identity(recovery) == repair.recovery else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let kept = recovery.appendingPathComponent(target.lastPathComponent)
        let current = try inspect(target)
        if !active {
            // No live names have been removed yet. Never take ownership of a
            // file that changed externally between planning and retaining.
            if let current, current.kind == .regular, Identity(current) == expected, try inspect(kept) == current {
                try removeLink(kept)
            }
            return
        }
        guard let old = try inspect(kept) else {
            // This item was not moved yet, or restoration already completed.
            guard let current, current.kind == .regular, Identity(current) == expected else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            return
        }
        guard old.kind == .regular, Identity(old) == expected else { throw CocoaError(.fileReadCorruptFile) }
        if current != old {
            if let current {
                guard try inspect(source.deletingLastPathComponent())?.kind == .directory,
                      current.kind == .regular, try inspect(source) == current else {
                    throw CocoaError(.fileWriteFileExists)
                }
                try removeLink(target)
            }
            try files.linkExclusive(from: kept, to: target)
        }
        guard try inspect(target) == old, try inspect(kept) == old else { throw CocoaError(.fileReadCorruptFile) }
        try removeLink(kept)
    }

    func finish(_ folder: URL) throws {
        guard let manifest = try receipt(folder) else { return }
        let recovery = recoveryFolder(manifest.id)
        let state = folder.appendingPathComponent(manifest.encrypted ? "state.aesgcm" : "state.json")
        if let staged = try inspect(state) {
            guard staged.kind == .regular else { throw CocoaError(.fileReadCorruptFile) }
            let active = try inspect(ready(folder)) != nil
            var remaining: [String] = []
            for id in manifest.attachments {
                let source = file(id, under: folder), target = file(id, under: root)
                do {
                    if let repair = manifest.repair, let old = repair.originals[id] {
                        try restore(old, repair: repair, recovery: recovery, source: source, target: target, active: active)
                        continue
                    }
                    guard try inspect(source.deletingLastPathComponent())?.kind == .directory,
                          try inspect(target.deletingLastPathComponent())?.kind == .directory,
                          let original = try inspect(source), original.kind == .regular,
                          try inspect(target) == original else { continue }
                    try removeLink(target)
                } catch {
                    remaining.append("\(target.lastPathComponent) (\(error.localizedDescription))")
                }
            }
            if !remaining.isEmpty {
                throw AttachmentRollbackError(cause: CocoaError(.fileWriteUnknown), remaining: remaining)
            }
        }
        // Retire the receipt first. Cleanup is retryable after publication.
        // removeEmptyDirectory cannot remove a retained original.
        do { try removeStage(folder) } catch { return }
        if let repair = manifest.repair, (try? identity(recovery)) == repair.recovery {
            try? files.removeEmptyDirectory(recovery)
        }
    }
}
