import AIROOMFiles
import Foundation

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

    func begin(_ flow: ProjectFlow, room: TeamRoom?) throws -> Bool {
        if try receiptExists(flow.id) {
            let previous = try read(flow.id).receipt // Never overwrite an unreadable receipt.
            #if os(Windows)
            guard try !isRecycled(previous) else { throw CocoaError(.fileWriteFileExists) }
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
        var recycled: [WorkspaceRecycleBin.Item]?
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
                    if recycled == nil { recycled = try recycledProjects() }
                    if recycled?.contains(where: { matchesName($0, receipt) }) == true { return nil }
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

    private func recycledProjects() throws -> [WorkspaceRecycleBin.Item] {
        try WorkspaceRecycleBin(root: root).contents(includeSizes: false).filter(isProject)
    }

    private func matchesName(_ item: WorkspaceRecycleBin.Item, _ receipt: Receipt) -> Bool {
        item.original.lastPathComponent == (receipt.originalName ?? receipt.flow.id.uuidString)
    }

    private func isRecycled(_ receipt: Receipt) throws -> Bool {
        try recycledProjects().contains { matchesName($0, receipt) }
    }

    fileprivate func verify(_ item: WorkspaceRecycleBin.Item, in archive: SavedState, restoring: Bool) throws {
        guard isProject(item) else { return }
        guard let id = try WorkspacePaths.identifier(of: item.original) else { throw CocoaError(.fileReadUnknown) }
        let receipt = try read(id).receipt
        guard matchesName(item, receipt), try identity(of: item.location) == receipt.identity else {
            throw CocoaError(.fileReadUnknown)
        }
        if restoring { try requireSpace(for: receipt.flow, in: archive) }
    }
    #endif

    func clear(_ id: UUID) throws {
        try files.unlinkIfPresent(path(id))
    }
}

#if os(Windows)
extension LocalStateStore {
    /// The bin verifies its slot and filesystem receipt. A whole project
    /// additionally needs the owner's sealed record for that exact directory.
    package func verifyRecycledProject(_ item: WorkspaceRecycleBin.Item, in archive: SavedState, restoring: Bool) throws {
        try projectJournal.verify(item, in: archive, restoring: restoring)
    }
}
#endif
