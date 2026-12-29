import AIROOMFiles
import Foundation

#if os(Windows)
/// The current archive already owns the project. The matching, restorable
/// copies are still in the application bin, not in a pending write.
package struct ProjectCopiesInTrash: Error {}
#endif

/// The owner can put the original folder back from the Trash. A folder at
/// the same path, a symlink, or an unrelated copy cannot authorize a restore.
public struct InterruptedProject: Identifiable, Equatable {
    public let id: UUID
    public let title: String
    public let copies: URL?
    /// Only a confirmed absence allows dismissal. Keep the exact receipt the owner saw.
    fileprivate let dismissalHash: String?
    public var canDismiss: Bool { dismissalHash != nil }
}

struct ProjectDeletionJournal {
    private struct Identity: Codable, Equatable {
        let device: Int64
        let inode: UInt64
        let birthSeconds: Int
        let birthNanoseconds: Int
    }

    private struct Receipt: Codable {
        let flow: ProjectFlow
        let room: TeamRoom?
        let identity: Identity
        #if os(Windows)
        // A legacy UUID folder and a reserved short folder must not be
        // interchangeable when the original has been moved out of flows.
        var originalName: String?
        #endif
    }

    let root: URL
    private let protector: any StateProtector
    private let files: TransactionFiles
    private let identify: (URL) throws -> DirectoryIdentity?
    private let write: (Data, URL) throws -> Void

    init(root: URL, protector: any StateProtector, files: TransactionFiles = TransactionFiles(),
         identify: @escaping (URL) throws -> DirectoryIdentity? = DirectoryIdentity.read,
         write: @escaping (Data, URL) throws -> Void) {
        self.root = root
        self.protector = protector
        self.files = files
        self.identify = identify
        self.write = write
    }

    private let prefix = ".pending-project-"
    private func path(_ id: UUID) -> URL { root.appendingPathComponent(prefix + id.uuidString) }
    func copies(_ id: UUID) -> URL { WorkspacePaths.folder(root.appendingPathComponent("flows", isDirectory: true), id) }

    private func receiptExists(_ id: UUID) throws -> Bool {
        guard let entry = try files.entry(at: path(id)) else { return false }
        guard entry.kind == .regular else { throw CocoaError(.fileReadUnknown) }
        return true
    }

    private func identity(_ id: UUID) throws -> Identity? {
        let directory = try WorkspacePaths.project(root, id)
        guard let parent = try files.entry(at: directory.deletingLastPathComponent()) else { return nil }
        guard parent.kind == .directory else { throw CocoaError(.fileReadUnknown) }
        return try identity(of: directory)
    }

    private func identity(of directory: URL) throws -> Identity? {
        guard let value = try identify(directory) else { return nil }
        return Identity(device: value.device, inode: value.inode,
                        birthSeconds: value.birthSeconds, birthNanoseconds: value.birthNanoseconds)
    }

    func begin(_ flow: ProjectFlow, room: TeamRoom?, in archive: SavedState? = nil) throws -> Bool {
        if try receiptExists(flow.id) {
            let previous = try read(flow.id).receipt // Never overwrite an unreadable receipt.
            #if os(Windows)
            try requireRestoredCopies(previous, in: archive)
            #else
            _ = previous
            #endif
            try clear(flow.id)
        }
        guard let identity = try identity(flow.id) else { return false }
        #if os(Windows)
        let record = Receipt(flow: flow, room: room, identity: identity,
                             originalName: try WorkspacePaths.project(root, flow.id).lastPathComponent)
        #else
        let record = Receipt(flow: flow, room: room, identity: identity)
        #endif
        try write(try protector.seal(JSONEncoder().encode(record)), path(flow.id))
        return true
    }

    private func read(_ id: UUID) throws -> (receipt: Receipt, sealed: Data) {
        guard try receiptExists(id) else { throw CocoaError(.fileNoSuchFile) }
        let sealed = try files.read(path(id))
        let data = try protector.open(sealed)
        let record = try JSONDecoder().decode(Receipt.self, from: data)
        guard record.flow.id == id, record.room == nil || record.room?.id == record.flow.roomID else {
            throw CocoaError(.fileReadCorruptFile)
        }
        #if os(Windows)
        if let project = record.room?.projectID, project != id { throw CocoaError(.fileReadCorruptFile) }
        #endif
        return (record, sealed)
    }

    func verifiedCopies(_ id: UUID) throws -> URL {
        let receipt = try read(id).receipt
        guard try identity(id) == receipt.identity else { throw CocoaError(.fileReadNoSuchFile) }
        return copies(id)
    }

    func pending(in archive: SavedState) throws -> [InterruptedProject] {
        let entries = try files.children(of: root)
        #if os(Windows)
        var recycled: WorkspaceRecycleBin.Listing?
        #endif
        return entries.compactMap { url in
            guard url.lastPathComponent.hasPrefix(prefix),
                  let id = UUID(uuidString: String(url.lastPathComponent.dropFirst(prefix.count))),
                  !archive.projectFlows.contains(where: { $0.id == id }),
                  let (receipt, sealed) = try? read(id) else { return nil }
            let title = receipt.flow.title
            do {
                guard let current = try identity(id) else {
                    #if os(Windows)
                    // Display these in Trash first. Only a completed erase
                    // permits dismissing the separate sealed project receipt.
                    if recycled == nil { recycled = try WorkspaceRecycleBin(root: root).listing(includeSizes: false) }
                    if recycled?.items.contains(where: { isProject($0) && matchesName($0, receipt) }) == true { return nil }
                    // A broken slot must not turn a different, verified project
                    // into an interruption. Never infer absence from that slot.
                    guard recycled?.unavailable.isEmpty == true else { throw CocoaError(.fileReadUnknown) }
                    #endif
                    return InterruptedProject(id: id, title: title, copies: nil, dismissalHash: ContentHash.sha256Hex(sealed))
                }
                if current == receipt.identity {
                    return InterruptedProject(id: id, title: title, copies: copies(id), dismissalHash: nil)
                }
            } catch {
                // An unreadable path is not evidence that the original is gone.
            }
            return InterruptedProject(id: id, title: title, copies: nil, dismissalHash: nil)
        }.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    func dismiss(_ item: InterruptedProject, in archive: SavedState) throws {
        guard let hash = item.dismissalHash,
              !archive.projectFlows.contains(where: { $0.id == item.id }) else { throw CocoaError(.fileReadUnknown) }
        let saved: (receipt: Receipt, sealed: Data)
        do {
            saved = try read(item.id)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            // Another action may have cleared the receipt while the dialog was open.
            // Only accept an absent path, never a read failure on an existing receipt.
            guard try !receiptExists(item.id) else { throw error }
            return
        }
        guard ContentHash.sha256Hex(saved.sealed) == hash,
              try identity(item.id) == nil else { throw CocoaError(.fileReadUnknown) }
        #if os(Windows)
        guard try !isRecycled(saved.receipt) else { throw CocoaError(.fileReadUnknown) }
        #endif
        try clear(item.id)
    }

    func restoring(_ id: UUID, into current: SavedState) throws -> SavedState {
        let receipt = try read(id).receipt
        guard try identity(id) == receipt.identity else { throw CocoaError(.fileReadUnknown) }
        try requireSpace(for: receipt.flow, in: current)
        var updated = current
        var flow = receipt.flow
        flow.paused = true
        updated.projectFlows.insert(flow, at: 0)
        if let room = receipt.room { updated.rooms.append(room) }
        return updated
    }

    private func requireSpace(for flow: ProjectFlow, in archive: SavedState) throws {
        guard !archive.projectFlows.contains(where: { $0.id == flow.id || $0.folder == flow.folder }),
              !archive.rooms.contains(where: { $0.projectID == flow.id || $0.id == flow.roomID }) else {
            throw CocoaError(.fileReadUnknown)
        }
    }

    /// The Windows app bin retains a complete project for later recovery.
    /// A host-provided disposal service still completes the old transaction.
    func finishDeletion(_ id: UUID) throws {
        #if os(Windows)
        if try isRecycled(read(id).receipt) { return }
        #endif
        try clear(id)
    }

    #if os(Windows)
    private func isProject(_ item: WorkspaceRecycleBin.Item) -> Bool {
        PathRules.windows.isSame(item.original.deletingLastPathComponent().path,
                                 root.appendingPathComponent("flows", isDirectory: true).path)
    }

    private func matchesName(_ item: WorkspaceRecycleBin.Item, _ receipt: Receipt) -> Bool {
        item.original.lastPathComponent == (receipt.originalName ?? receipt.flow.id.uuidString)
    }

    private func recycledCopies(_ receipt: Receipt) throws -> [WorkspaceRecycleBin.Item] {
        let list = try WorkspaceRecycleBin(root: root).listing(includeSizes: false)
        let matches = list.items.filter { isProject($0) && matchesName($0, receipt) }
        guard !matches.isEmpty || list.unavailable.isEmpty else { throw CocoaError(.fileReadUnknown) }
        return matches
    }

    private func isRecycled(_ receipt: Receipt) throws -> Bool {
        try !recycledCopies(receipt).isEmpty
    }

    /// A restored archive may already show this project. Keep its physical
    /// location free until the owner retrieves or explicitly removes the copy.
    func requireRestoredCopies(_ id: UUID, in archive: SavedState) throws {
        guard try receiptExists(id) else { return }
        try requireRestoredCopies(read(id).receipt, in: archive)
    }

    private func requireRestoredCopies(_ receipt: Receipt, in archive: SavedState?) throws {
        let copies = try recycledCopies(receipt)
        guard !copies.isEmpty else { return }
        // Only suggest a restore that could actually reunite this project
        // with its own directory. Keep other failures distinct and blocked.
        guard let archive, copies.count == 1, let item = copies.first, item.canRestore,
              try identity(receipt.flow.id) == nil,
              try verify(item, in: archive, restoring: true, expectedID: receipt.flow.id) != nil else {
            throw CocoaError(.fileReadUnknown)
        }
        throw ProjectCopiesInTrash()
    }

    /// A backup may already have restored the project and its room, without
    /// its private copies. Never replace that newer state with receipt data.
    private func alreadyRestored(_ receipt: Receipt, in archive: SavedState) throws -> Bool {
        let expected = receipt.flow
        let conflicts = archive.projectFlows.filter {
            $0.id == expected.id || PathRules.windows.isSame($0.folder, expected.folder) ||
                (expected.roomID != nil && $0.roomID == expected.roomID)
        }
        let rooms = archive.rooms.filter { $0.projectID == expected.id || $0.id == expected.roomID }
        if conflicts.isEmpty, rooms.isEmpty { return false }
        guard conflicts.count == 1, let active = conflicts.first,
              active.id == expected.id, active.createdAt == expected.createdAt,
              active.folder.utf16.elementsEqual(expected.folder.utf16),
              active.roomID == expected.roomID else { throw CocoaError(.fileReadUnknown) }
        if let roomID = expected.roomID {
            guard receipt.room?.id == roomID, receipt.room?.projectID == expected.id,
                  rooms.count == 1, let room = rooms.first,
                  room.id == roomID, room.projectID == expected.id,
                  room.readFolder.utf16.elementsEqual(expected.folder.utf16) else { throw CocoaError(.fileReadUnknown) }
        } else {
            guard receipt.room == nil, rooms.isEmpty else { throw CocoaError(.fileReadUnknown) }
        }
        return true
    }

    fileprivate func verify(_ item: WorkspaceRecycleBin.Item, in archive: SavedState,
                            restoring: Bool, expectedID: UUID? = nil) throws -> RecycledProjectCleanup? {
        guard isProject(item) else { return nil }
        return try WindowsRecycleFiles.withDirectory(item.original.deletingLastPathComponent(), under: root) { _ in
            guard let id = try WorkspacePaths.identifier(of: item.original),
                  expectedID == nil || expectedID == id else { throw CocoaError(.fileReadUnknown) }
            let record = path(id)
            let stamp = try WindowsRecycleFiles.identity(of: record)
            guard !stamp.directory else { throw CocoaError(.fileReadUnknown) }
            let (receipt, sealed) = try read(id)
            guard matchesName(item, receipt),
                  try WindowsRecycleFiles.withDirectory(item.location, under: root, { _ in
                      try identity(of: item.location) == receipt.identity
                  }) else {
                throw CocoaError(.fileReadUnknown)
            }
            // Returning copies to a deleted project is the first of two
            // steps. Keep that receipt until the owner reopens the project.
            if restoring, try !alreadyRestored(receipt, in: archive) { return nil }
            let digest = ContentHash.sha256Hex(sealed)
            return RecycledProjectCleanup {
                try WindowsRecycleFiles.withDirectory(root, under: root) { _ in
                    // The move/erase must actually have succeeded. A partial
                    // erase leaves a 'removing' entry that still needs its proof.
                    guard try WorkspaceRecycleBin(root: root).contents(ids: [item.id], includeSizes: false).isEmpty,
                          try (identity(id) == receipt.identity) == restoring,
                          try WindowsRecycleFiles.identity(of: record) == stamp,
                          try ContentHash.sha256Hex(read(id).sealed) == digest else { throw CocoaError(.fileReadUnknown) }
                    try WindowsRecycleFiles.erase(record, matching: stamp)
                }
            }
        }
    }
    #endif

    func clear(_ id: UUID) throws {
        try files.unlinkIfPresent(path(id))
    }
}

#if os(Windows)
/// Only the action that verified this receipt may retire it after success.
package struct RecycledProjectCleanup {
    fileprivate let complete: () throws -> Void
    package func finish() throws { try complete() }
}

extension LocalStateStore {
    /// The bin verifies its slot and filesystem receipt. A whole project
    /// additionally needs the owner's sealed record for that exact directory.
    @discardableResult
    package func verifyRecycledProject(_ item: WorkspaceRecycleBin.Item, in archive: SavedState,
                                       restoring: Bool) throws -> RecycledProjectCleanup? {
        try projectJournal.verify(item, in: archive, restoring: restoring)
    }
}
#endif
