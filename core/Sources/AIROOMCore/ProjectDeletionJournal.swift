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
    func copies(_ id: UUID) -> URL { root.appendingPathComponent("flows/\(id)", isDirectory: true) }

    private func receiptExists(_ id: UUID) throws -> Bool {
        guard let entry = try files.entry(at: path(id)) else { return false }
        guard entry.kind == .regular else { throw CocoaError(.fileReadUnknown) }
        return true
    }

    private func identity(_ id: UUID) throws -> Identity? {
        let directory = copies(id)
        guard let parent = try files.entry(at: directory.deletingLastPathComponent()) else { return nil }
        guard parent.kind == .directory else { throw CocoaError(.fileReadUnknown) }
        guard let value = try identify(directory) else { return nil }
        return Identity(device: value.device, inode: value.inode,
                        birthSeconds: value.birthSeconds, birthNanoseconds: value.birthNanoseconds)
    }

    func begin(_ flow: ProjectFlow, room: TeamRoom?) throws -> Bool {
        if try receiptExists(flow.id) {
            _ = try read(flow.id) // Refuse to overwrite invalid or unreadable data.
            try clear(flow.id)
        }
        guard let identity = try identity(flow.id) else { return false }
        let record = Receipt(flow: flow, room: room, identity: identity)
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
        return (record, sealed)
    }

    func verifiedCopies(_ id: UUID) throws -> URL {
        let receipt = try read(id).receipt
        guard try identity(id) == receipt.identity else { throw CocoaError(.fileReadNoSuchFile) }
        return copies(id)
    }

    func pending(in archive: SavedState) throws -> [InterruptedProject] {
        let entries = try files.children(of: root)
        return entries.compactMap { url in
            guard url.lastPathComponent.hasPrefix(prefix),
                  let id = UUID(uuidString: String(url.lastPathComponent.dropFirst(prefix.count))),
                  !archive.projectFlows.contains(where: { $0.id == id }),
                  let (receipt, sealed) = try? read(id) else { return nil }
            let title = receipt.flow.title
            do {
                guard let current = try identity(id) else {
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
        let sealed: Data
        do {
            sealed = try read(item.id).sealed
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            // Another action may have cleared the receipt while the dialog was open.
            // Only accept an absent path, never a read failure on an existing receipt.
            guard try !receiptExists(item.id) else { throw error }
            return
        }
        guard ContentHash.sha256Hex(sealed) == hash,
              try identity(item.id) == nil else { throw CocoaError(.fileReadUnknown) }
        try clear(item.id)
    }

    func restoring(_ id: UUID, into current: SavedState) throws -> SavedState {
        let receipt = try read(id).receipt
        guard try identity(id) == receipt.identity,
              !current.projectFlows.contains(where: { $0.id == id || $0.folder == receipt.flow.folder }),
              !current.rooms.contains(where: { $0.projectID == id || $0.id == receipt.flow.roomID }) else {
            throw CocoaError(.fileReadUnknown)
        }
        var updated = current
        var flow = receipt.flow
        flow.paused = true
        updated.projectFlows.insert(flow, at: 0)
        if let room = receipt.room { updated.rooms.append(room) }
        return updated
    }

    func clear(_ id: UUID) throws {
        try files.unlinkIfPresent(path(id))
    }
}
