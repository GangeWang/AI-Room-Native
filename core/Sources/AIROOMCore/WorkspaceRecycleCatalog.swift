#if os(Windows)
import AIROOMFiles
import Foundation

/// The Host only accepts IDs from its last listing. External room volumes can
/// be offline. Never enumerate their contents to discover new authorities.
package struct WorkspaceRecycleCatalog {
    private typealias IO = WindowsRecycleFiles
    private typealias Failure = IO.Failure

    private struct Link: Codable {
        let id: UUID
        let original: URL
        let parent: WindowsRecycleFiles.Stamp
    }

    private let root: URL
    private let files = TransactionFiles()
    private var local: WorkspaceRecycleBin { WorkspaceRecycleBin(root: root) }
    private var index: URL { root.appendingPathComponent("ri", isDirectory: true) }
    private let ticket = "link.json"

    package init(root: URL) { self.root = root }

    /// This runs inside the checked move, with the original's parent pinned.
    /// Persist before transfer, so even a crash cannot orphan a payload.
    func register(_ id: UUID, original: URL) throws {
        let directory = original.deletingLastPathComponent()
        let bytes = try IO.withDirectory(directory) { parent in
            try JSONEncoder().encode(Link(id: id, original: original, parent: parent))
        }
        let writer = WindowsPrivateFiles(retaining: index)
        let file = try writer.write(bytes, named: ticket, in: index, request: id)
        try IO.withDirectory(file.deletingLastPathComponent()) { _ in
            try IO.withOwner(file) { stored in
                guard stored == bytes else { throw Failure.unsafe }
            }
        }
    }

    private func slot(_ id: UUID) -> URL { index.appendingPathComponent(id.uuidString, isDirectory: true) }

    /// A disconnected disk, a renamed WIP area or an edited receipt never
    /// permits restoring to another directory or purging a replacement.
    private func external<T>(_ id: UUID, consume: Bool,
                             _ action: (WorkspaceRecycleBin) throws -> T) throws -> T {
        try IO.withDirectory(index) { _ in
            let folder = slot(id)
            let (stamp, result) = try IO.withDirectory(folder) { stamp in
                let result = try IO.withReceipt(folder.appendingPathComponent(ticket)) { data in
                    let link = try JSONDecoder().decode(Link.self, from: data)
                    let parent = link.original.deletingLastPathComponent()
                    guard link.id == id, link.original.isFileURL, link.original.baseURL == nil,
                          link.original.standardizedFileURL.path.utf16.elementsEqual(link.original.path.utf16),
                          parent.lastPathComponent == RoomWorkspace.areaName || parent == root else {
                        throw Failure.unsafe
                    }
                    let value = try IO.withDirectory(parent) { current in
                        guard link.parent == current else { throw Failure.unsafe }
                        let bin = parent == root
                            ? WorkspaceRecycleBin(commandData: parent, gitDirectory: link.original)
                            : WorkspaceRecycleBin(commandArea: parent, worktree: link.original)
                        return try action(bin)
                    }
                    return (value, consume)
                }
                return (stamp, result)
            }
            if consume { try? IO.removeEmptyDirectory(folder, matching: stamp) }
            return result
        }
    }

    /// Only the idle Settings page initiates the one-time migration. Ordinary
    /// reads, including confirmation checks, must not move another snapshot.
    package func retainedOnOpen() throws -> [WindowsRetainedSnapshots.Item] {
        let snapshots = WindowsRetainedSnapshots(root: root)
        try snapshots.collectOnce()
        return try snapshots.contents()
    }

    package func retry(_ item: WindowsRetainedSnapshots.Item) throws {
        do { try WindowsRetainedSnapshots(root: root).retry(item) }
        catch { throw IO.failure(error) }
    }

    private func withIndex<T>(_ body: (Bool) throws -> T) throws -> T {
        try IO.withDirectory(root) { _ in
            guard let entry = try files.entry(at: index) else { return try body(false) }
            guard entry.kind == .directory else { throw Failure.unsafe }
            return try IO.withDirectory(index) { current in
                guard current.matches(entry) else { throw Failure.unsafe }
                return try body(true)
            }
        }
    }

    package func contents(includeSizes: Bool = true) throws -> [WorkspaceRecycleBin.Item] {
        var items = try local.contents(includeSizes: includeSizes)
        try withIndex { exists in
            guard exists else { return }
            for folder in try files.children(of: index) {
                guard let id = UUID(uuidString: folder.lastPathComponent), folder.lastPathComponent == id.uuidString else {
                    continue
                }
                if let more = try? external(id, consume: false, {
                    try $0.contents(ids: [id], includeSizes: includeSizes)
                }) { items += more }
            }
        }
        guard Set(items.map(\.id)).count == items.count else { throw Failure.unsafe }
        return items.sorted { $0.date == $1.date ? $0.id.uuidString < $1.id.uuidString : $0.date > $1.date }
    }

    private func perform(_ id: UUID, _ action: (WorkspaceRecycleBin) throws -> Void) throws {
        do {
            try withIndex { exists in
                if exists, try files.entry(at: slot(id)) != nil {
                    guard try local.contents(ids: [id], includeSizes: false).isEmpty else { throw Failure.unsafe }
                    try external(id, consume: true, action)
                } else {
                    try action(local)
                }
            }
        } catch { throw IO.failure(error) }
    }

    package func restore(_ id: UUID) throws { try perform(id) { try $0.restore(id) } }
    package func remove(_ id: UUID) throws { try perform(id) { try $0.remove(id) } }
}
#endif
