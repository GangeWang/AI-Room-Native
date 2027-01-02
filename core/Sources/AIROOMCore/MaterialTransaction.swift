import AIROOMFiles
import Foundation

/// Saving failed and one or more new attachments could not be rolled back.
package struct AttachmentRollbackError: Error {
    let cause: Error
    let remaining: [String]
    /// Only occupied live names for which the original still has a verified
    /// recovery link. Never infer these from a system error or a receipt path.
    package let blockedPaths: [String]
}

/// Local publication and a transferred repair need different instructions.
/// Both can be present in one store, independent of the current save state.
package struct AttachmentRepairs: Equatable, Sendable {
    package let transferred: Bool
    package let local: Bool

    package init(transferred: Bool = false, local: Bool = false) {
        self.transferred = transferred
        self.local = local
    }
}

/// New material is hard-linked into place until state is atomically published.
/// The source state disappears at commit, so restart never has to infer ownership
/// from the current topic list (which omits attachments held only by backups).
struct MaterialTransaction {
    typealias Entry = TransactionFiles.Entry

    private struct Identity: Codable, Equatable {
        var volume: UInt64
        let low: UInt64
        let high: UInt64

        init(_ entry: Entry) {
            volume = entry.volume
            low = entry.number
            high = entry.upperNumber
        }
    }

    /// A POSIX mount number can change on remount. Bind the *stage* to the
    /// filesystem UUID (when available), creation time and file number. Reuse
    /// a new mount number only for entries proven to be on the same volume.
    private struct Anchor: Codable, Equatable {
        let volumeUUID: String?
        let seconds: Int
        let nanos: Int

        init?(_ folder: URL) {
            #if os(Windows)
            return nil // The Windows volume serial is already persistent.
            #else
            guard let birth = try? DirectoryIdentity.read(folder),
                  birth.birthSeconds != 0 || birth.birthNanoseconds != 0 else { return nil }
            seconds = birth.birthSeconds
            nanos = birth.birthNanoseconds
            #if os(macOS)
            volumeUUID = try? folder.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            #else
            volumeUUID = nil
            #endif
            #endif
        }
    }

    private struct Repair: Codable {
        let vault: Identity
        let recovery: Identity
        let originals: [UUID: Identity]
        let anchor: Anchor?

        func rebound(to directory: Entry) -> Repair? {
            guard directory.volume != vault.volume else { return self }
            #if os(Windows)
            return nil
            #else
            guard anchor != nil, recovery.volume == vault.volume,
                  originals.values.allSatisfy({ $0.volume == vault.volume }) else { return nil }
            func updated(_ saved: Identity) -> Identity {
                var current = saved
                current.volume = directory.volume
                return current
            }
            return Repair(vault: updated(vault), recovery: updated(recovery),
                          originals: originals.mapValues(updated), anchor: anchor)
            #endif
        }
    }

    /// A copied receipt describes files somewhere else. Do not replay it on
    /// the copy or dispose of its contents, even if the byte values match.
    struct Transferred: Error {
        let id: UUID
        let folder: URL
        let directory: Entry
        let marker: Entry
        let ids: Set<UUID>
    }

    /// A local authorization to retire one copied receipt. Persist only the
    /// transaction ID and the identities observed on *this* volume, not paths.
    private struct Approval: Codable {
        let id: UUID
        let directory: Identity
        let marker: Identity
        let anchor: Anchor?

        init(_ copy: Transferred) {
            id = copy.id
            directory = Identity(copy.directory)
            marker = Identity(copy.marker)
            anchor = Anchor(copy.folder)
        }

        func covers(_ copy: Transferred) -> Bool {
            guard id == copy.id, anchor == nil || anchor == Anchor(copy.folder) else { return false }
            let dir = Identity(copy.directory), file = Identity(copy.marker)
            if directory == dir && marker == file { return true }
            #if os(Windows)
            return false
            #else
            // Both names must still be on the same volume. A matching
            // creation time and file numbers distinguish a remount from a copy.
            return anchor != nil && directory.volume == marker.volume && dir.volume == file.volume
                && directory.low == dir.low && directory.high == dir.high
                && marker.low == file.low && marker.high == file.high
            #endif
        }
    }

    private struct Manifest: Codable {
        let id: UUID
        // Mutually exclusive. Older readers require "directory" and will
        // safely ignore a wide marker rather than compare a truncated ID.
        let directory: UInt64?
        let wideDirectory: Identity?
        let encrypted: Bool
        let attachments: [UUID]
        var repair: Repair?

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
    private let removeDuplicate: (URL, URL, Entry) throws -> Void
    private let removeStage: (URL) throws -> Void

    init(root: URL, files: TransactionFiles = TransactionFiles(),
         inspect: ((URL) throws -> Entry?)? = nil,
         removeLink: ((URL) throws -> Void)? = nil,
         removeStage: ((URL) throws -> Void)? = nil) {
        self.root = root
        self.files = files
        self.inspect = inspect ?? files.entry
        self.removeLink = removeLink ?? files.unlinkIfPresent
        self.removeDuplicate = { name, other, expected in
            if let removeLink { try removeLink(name) }
            else { try files.unlinkDuplicate(name, keeping: other, matching: expected) }
        }
        self.removeStage = removeStage ?? files.removeDirectory
    }

    /// Serialize recovery, publication and export, including across app processes.
    func locked<T>(waiting: Bool = true, _ body: () throws -> T) throws -> T {
        try files.withExclusiveAccess(to: root, waiting: waiting, body)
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
              var manifest = try? JSONDecoder().decode(Manifest.self, from: files.read(url)),
              folder.lastPathComponent == ".material-\(manifest.id)",
              (manifest.repair != nil) == repairing else {
            if active != nil { throw CocoaError(.fileReadCorruptFile) }
            return nil // A legacy or unrelated directory, or interrupted setup.
        }
        guard let repair = manifest.repair else { return manifest.matches(directory) ? manifest : nil }
        guard manifest.matches(directory),
              repair.anchor == nil || repair.anchor == Anchor(folder),
              let bound = repair.rebound(to: directory) else {
            // A published state has no staged state file. The remaining foreign
            // receipt is not ours to clean up. Never touch any of its links.
            guard let active else { return nil }
            let state = folder.appendingPathComponent("state.aesgcm")
            guard let staged = try inspect(state) else { return nil }
            guard staged.kind == .regular, manifest.encrypted, !repair.originals.isEmpty,
                  Set(repair.originals.keys).isSubset(of: manifest.attachments) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            throw Transferred(id: manifest.id, folder: folder, directory: directory, marker: active, ids: Set(manifest.attachments))
        }
        manifest.repair = bound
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
                                    originals: replacing.mapValues(Identity.init), anchor: Anchor(folder))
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
            try removeDuplicate(target, kept, old)
        }
    }

    func install(_ id: UUID, from folder: URL) throws {
        try files.linkExclusive(from: file(id, under: folder), to: file(id, under: root))
    }

    private func approval(_ folder: URL) -> URL { folder.appendingPathComponent("reimport.json") }
    private func stagedState(_ folder: URL) -> URL { folder.appendingPathComponent("state.aesgcm") }

    /// Prepare while the staged state still exists. Its atomic publication
    /// commits this decision too, even if the app stops on the very next line.
    func stageReimport(_ copies: [Transferred], in folder: URL) throws {
        guard !copies.isEmpty else { return }
        guard try inspect(stagedState(folder))?.kind == .regular else { throw CocoaError(.fileNoSuchFile) }
        for item in copies {
            guard try inspect(item.folder) == item.directory, try inspect(ready(item.folder)) == item.marker else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        try files.writeNew(JSONEncoder().encode(copies.map(Approval.init)), to: approval(folder))
    }

    private func approved(_ copy: Transferred, in stages: [URL]) throws -> Bool {
        for stage in stages where stage != copy.folder {
            guard try inspect(stage)?.kind == .directory, try inspect(approval(stage))?.kind == .regular,
                  try inspect(stagedState(stage)) == nil, let journal = try receipt(stage), journal.encrypted,
                  let approvals = try? JSONDecoder().decode([Approval].self, from: files.read(approval(stage))) else { continue }
            if approvals.contains(where: { $0.covers(copy) }) { return true }
        }
        return false
    }

    /// Move only a verified, superseded foreign transaction, never delete it.
    /// On a sharing or permission failure the committed approval stays in
    /// place. The next recovery can safely retry this optional housekeeping.
    private func retireCopies(_ folder: URL) throws {
        let record = approval(folder)
        guard let entry = try inspect(record) else { return }
        guard entry.kind == .regular else { throw CocoaError(.fileReadCorruptFile) }
        for proof in try JSONDecoder().decode([Approval].self, from: files.read(record)) {
            let source = root.appendingPathComponent(".material-\(proof.id)", isDirectory: true)
            do { _ = try receipt(source) }
            catch let moved as Transferred {
                guard proof.covers(moved) else { continue }
                let destination = root.appendingPathComponent("attachment-interrupted-\(UUID())", isDirectory: true)
                try FileManager.default.moveItem(at: FileAccessPath.url(source), to: FileAccessPath.url(destination))
            }
        }
    }

    private func stages() throws -> [URL] {
        try files.children(of: root).filter { $0.lastPathComponent.hasPrefix(".material-") }
    }

    struct Unpublished: Error {}

    private struct Occupied: LocalizedError {
        var errorDescription: String? { CocoaError(.fileWriteFileExists).localizedDescription }
    }

    func pendingRepairs() throws -> AttachmentRepairs {
        var local = false, transferred = false
        let items = try stages()
        for folder in items {
            do {
                guard let manifest = try receipt(folder), !manifest.attachments.isEmpty else { continue }
                if try unpublished(manifest, in: folder) { local = true }
            } catch let moved as Transferred {
                if try !approved(moved, in: items) { transferred = true }
            }
        }
        return AttachmentRepairs(transferred: transferred, local: local)
    }

    private func unpublished(_ manifest: Manifest, in folder: URL) throws -> Bool {
        let state = folder.appendingPathComponent(manifest.encrypted ? "state.aesgcm" : "state.json")
        return try inspect(state) != nil
    }

    /// An account can open without serving uncommitted replacement bytes.
    /// This also covers callers which open the store just to fetch a picture.
    func checkAccess(to id: UUID) throws {
        let items = try stages()
        for folder in items {
            do {
                guard let manifest = try receipt(folder), manifest.attachments.contains(id) else { continue }
                // A crashed writer may leave installed bytes before publication.
                // Only recovery or publication may make that ID available again.
                if try unpublished(manifest, in: folder) { throw Unpublished() }
            }
            catch let moved as Transferred {
                if moved.ids.contains(id), try !approved(moved, in: items) { throw moved }
            }
        }
    }

    func retainedDirectory(for folder: URL) throws -> URL {
        guard let manifest = try receipt(folder), manifest.repair != nil else { throw CocoaError(.fileReadCorruptFile) }
        return recoveryFolder(manifest.id)
    }

    @discardableResult
    func recover(openingState: Bool = false, acceptingCopy: Bool = false) throws -> [Transferred] {
        var copies: [Transferred] = []
        let items = try stages()
        for folder in items {
            do { try finish(folder) }
            catch let moved as Transferred {
                if try approved(moved, in: items) { continue }
                guard openingState || acceptingCopy else { throw moved }
                copies.append(moved)
            } catch {
                // A leftover new file does not affect a previously saved topic.
                // A half-installed replacement changes what an old ID reads.
                if openingState, try inspect(ready(folder)) == nil { continue }
                throw error
            }
        }
        return copies
    }

    private enum RollbackPass { case preflight, apply }

    /// Replaying this more than once is safe. A different live file, even
    /// one with identical bytes, belongs to somebody else and must survive.
    private func restore(_ expected: Identity, repair: Repair, recovery: URL,
                         source: URL, target: URL, active: Bool, pass: RollbackPass) throws {
        guard try identity(vault) == repair.vault else { throw CocoaError(.fileReadCorruptFile) }
        let kept = recovery.appendingPathComponent(target.lastPathComponent)
        let current = try inspect(target)
        if let current, current.kind == .regular, Identity(current) == expected {
            // The original is already in place. Neither a missing recovery
            // directory nor an inaccessible extra name requires a rollback.
            if pass == .apply, (try? identity(recovery)) == repair.recovery, (try? inspect(kept)) == current {
                try? removeDuplicate(kept, target, current)
            }
            return
        }
        // Before activation no live names were removed. Leave intervening
        // changes alone, including an owner's replacement at the original path.
        guard active else { return }
        guard try identity(recovery) == repair.recovery,
              let old = try inspect(kept), old.kind == .regular, Identity(old) == expected else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if let current {
            guard try inspect(source.deletingLastPathComponent())?.kind == .directory,
                  current.kind == .regular, let staged = try inspect(source), staged.kind == .regular else {
                throw CocoaError(.fileWriteFileExists)
            }
            guard staged == current else { throw Occupied() }
        }
        guard pass == .apply else { return }
        if current != nil { try removeLink(target) }
        try files.linkExclusive(from: kept, to: target)
        guard try inspect(target) == old, try inspect(kept) == old else { throw CocoaError(.fileReadCorruptFile) }
        // The actual rollback is complete. A redundant name that cannot
        // be removed must not prevent opening a healthy account.
        try? removeDuplicate(kept, target, old)
    }

    private func rollback(_ manifest: Manifest, in folder: URL, active: Bool, pass: RollbackPass) throws {
        let recovery = recoveryFolder(manifest.id)
        var remaining: [String] = []
        var blocked = Set<String>()
        for id in manifest.attachments {
            let source = file(id, under: folder), target = file(id, under: root)
            do {
                if let repair = manifest.repair, let old = repair.originals[id] {
                    try restore(old, repair: repair, recovery: recovery, source: source, target: target, active: active, pass: pass)
                    continue
                }
                guard try inspect(source.deletingLastPathComponent())?.kind == .directory,
                      try inspect(target.deletingLastPathComponent())?.kind == .directory,
                      let original = try inspect(source), original.kind == .regular,
                      try inspect(target) == original else { continue }
                if pass == .apply { try removeLink(target) }
            } catch {
                if error is Occupied { blocked.insert(PathRules.current.native(target.path)) }
                remaining.append("\(target.lastPathComponent) (\(error.localizedDescription))")
            }
        }
        if !remaining.isEmpty {
            throw AttachmentRollbackError(cause: CocoaError(.fileWriteUnknown), remaining: remaining,
                                          blockedPaths: blocked.sorted())
        }
    }

    func finish(_ folder: URL) throws {
        guard let manifest = try receipt(folder) else { return }
        let recovery = recoveryFolder(manifest.id)
        let state = folder.appendingPathComponent(manifest.encrypted ? "state.aesgcm" : "state.json")
        if let staged = try inspect(state) {
            guard staged.kind == .regular else { throw CocoaError(.fileReadCorruptFile) }
            let active = try inspect(ready(folder)) != nil
            // An occupied name anywhere in a repair must stop the whole batch
            // before returning originals or dropping any newly installed links.
            // Apply checks ownership again. Plain additions keep their existing retry behavior.
            if active, manifest.repair != nil {
                try rollback(manifest, in: folder, active: active, pass: .preflight)
            }
            try rollback(manifest, in: folder, active: active, pass: .apply)
            // Never let deletion of an aborted stage look like publication.
            if manifest.encrypted, try inspect(approval(folder)) != nil {
                try files.unlinkIfPresent(approval(folder))
            }
        } else if manifest.encrypted {
            do { try retireCopies(folder) } catch { return }
        }
        // Retire the receipt first. Cleanup is retryable after publication.
        // removeEmptyDirectory cannot remove a retained original.
        do { try removeStage(folder) } catch { return }
        if let repair = manifest.repair, (try? identity(recovery)) == repair.recovery {
            try? files.removeEmptyDirectory(recovery)
        }
    }
}
