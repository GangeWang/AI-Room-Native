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
    private let files: any WorkspaceRecycleIO
    private var local: WorkspaceRecycleBin { WorkspaceRecycleBin(root: root, files: files) }
    private var index: URL { root.appendingPathComponent("ri", isDirectory: true) }
    private let ticket = "link.json"

    package init(root: URL) { self.init(root: root, files: NativeWorkspaceRecycleIO()) }

    init(root: URL, files: any WorkspaceRecycleIO) {
        self.root = root
        self.files = files
    }

    private func trustedRoot(for directory: URL) -> URL {
        directory == root ? root : directory.deletingLastPathComponent()
    }

    /// This runs inside the checked move, with the original's parent pinned.
    /// Persist before transfer, so even a crash cannot orphan a payload.
    func register(_ id: UUID, original: URL) throws {
        let directory = original.deletingLastPathComponent()
        let bytes = try files.withDirectory(directory, under: trustedRoot(for: directory)) { parent in
            try JSONEncoder().encode(Link(id: id, original: original, parent: parent))
        }
        let file = try files.writeReceipt(bytes, named: ticket, in: index, under: root, request: id)
        try files.withDirectory(file.deletingLastPathComponent(), under: root) { _ in
            try files.withOwner(file) { stored in
                guard stored == bytes else { throw Failure.unsafe }
            }
        }
    }

    private func slot(_ id: UUID) -> URL { index.appendingPathComponent(id.uuidString, isDirectory: true) }

    /// A disconnected disk, a renamed WIP area or an edited receipt never
    /// permits restoring to another directory or purging a replacement.
    private func external<T>(_ id: UUID, consume: Bool, located: (URL) -> Void = { _ in },
                             _ action: (WorkspaceRecycleBin) throws -> T) throws -> T {
        try files.withDirectory(index, under: root) { _ in
            let folder = slot(id)
            let (stamp, result) = try files.withDirectory(folder, under: root) { stamp in
                let result = try files.withReceipt(folder.appendingPathComponent(ticket)) { data in
                    let link = try JSONDecoder().decode(Link.self, from: data)
                    let parent = link.original.deletingLastPathComponent()
                    guard link.id == id, link.original.isFileURL, link.original.baseURL == nil,
                          link.original.standardizedFileURL.path.utf16.elementsEqual(link.original.path.utf16),
                          parent.lastPathComponent == RoomWorkspace.areaName || parent == root else {
                        throw Failure.unsafe
                    }
                    let bin = parent == root
                        ? WorkspaceRecycleBin(commandData: parent, gitDirectory: link.original, files: files)
                        : WorkspaceRecycleBin(commandArea: parent, worktree: link.original, files: files)
                    located(bin.slotLocation(id))
                    let value = try files.withDirectory(parent, under: trustedRoot(for: parent)) { current in
                        guard link.parent == current else { throw Failure.unsafe }
                        return try action(bin)
                    }
                    return (value, consume)
                }
                return (stamp, result)
            }
            if consume { try? files.removeEmptyDirectory(folder, matching: stamp) }
            return result
        }
    }

    /// A failed rename can leave the local index referring to an empty
    /// external slot. Only revoke the exact, unused registration we just made.
    func moveRegistered(_ item: URL, matching expected: TransactionFiles.Entry,
                        to bin: WorkspaceRecycleBin) throws -> URL {
        var registered: UUID?
        do {
            return try bin.move(item, matching: expected) { id in
                try register(id, original: item)
                registered = id
            }
        } catch {
            if let registered {
                try? external(registered, consume: true) { target in
                    try target.cancelRegistration(registered, original: item, matching: expected)
                }
            }
            throw error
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
        try files.withDirectory(root, under: root) { _ in
            guard let entry = try files.entry(at: index) else { return try body(false) }
            guard entry.kind == .directory else { throw Failure.unsafe }
            return try files.withDirectory(index, under: root) { current in
                guard current.matches(entry) else { throw Failure.unsafe }
                return try body(true)
            }
        }
    }

    package func contents(includeSizes: Bool = true) throws -> [WorkspaceRecycleBin.Item] {
        try listing(includeSizes: includeSizes).items
    }

    package func listing(includeSizes: Bool = true) throws -> WorkspaceRecycleBin.Listing {
        var result = try local.listing(includeSizes: includeSizes)
        let localIDs = Set(result.items.map(\.id) + result.unavailable.compactMap { UUID(uuidString: $0.lastPathComponent) })
        var ambiguous: Set<UUID> = []
        try withIndex { exists in
            guard exists else { return }
            for folder in try files.children(of: index) {
                guard let id = UUID(uuidString: folder.lastPathComponent) else { continue }
                // Even a corrupt index entry prevents selecting its local
                // namesake. Do not offer buttons that cannot be authorized.
                if localIDs.contains(id) { ambiguous.insert(id) }
                guard folder.lastPathComponent == id.uuidString else {
                    result.unavailable.append(folder)
                    continue
                }
                var location = slot(id)
                do {
                    let more = try external(id, consume: false, located: { location = $0 }) { bin in
                        try bin.contents(ids: [id], includeSizes: includeSizes)
                    }
                    if more.isEmpty { result.unavailable.append(location) }
                    else { result.items += more }
                } catch {
                    result.unavailable.append(location)
                }
            }
        }
        result.unavailable += result.items.filter { ambiguous.contains($0.id) }.map { $0.location }
        result.items.removeAll { ambiguous.contains($0.id) }
        result.items.sort { $0.date == $1.date ? $0.id.uuidString < $1.id.uuidString : $0.date > $1.date }
        result.unavailable.sort { $0.path < $1.path }
        return result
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
