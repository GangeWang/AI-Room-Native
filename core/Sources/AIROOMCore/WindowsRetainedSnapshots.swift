#if os(Windows)
import AIROOMFiles
import Foundation

/// A retained undo snapshot is still at its original location. After the
/// one-time upgrade, only the owner can ask to move it to Trash.
package struct WindowsRetainedSnapshots {
    private typealias IO = WindowsRecycleFiles
    private typealias Failure = IO.Failure

    package struct Item {
        package let original: URL
        package let reason: WindowsRecycleFiles.Failure?
        package let sizeBytes: Int64?
        fileprivate let proof: Proof
    }

    fileprivate struct Proof: Equatable {
        let parent, folder: WindowsRecycleFiles.Stamp
        let marker: WindowsRecycleFiles.Stamp?
        let owner: UUID
    }

    let root: URL
    private let files = TransactionFiles()
    private var desk: URL { root.appendingPathComponent("desk", isDirectory: true) }
    private var rounds: URL { desk.appendingPathComponent("rounds", isDirectory: true) }

    /// Inspect each component from its pinned parent. An absent directory on a
    /// new installation is fine. A junction in its place is never traversed.
    private func withFolder<T>(_ url: URL, _ body: (IO.Stamp) throws -> T) throws -> T? {
        guard let entry = try files.entry(at: url) else { return nil }
        guard entry.kind == .directory else { throw Failure.unsafe }
        return try IO.withDirectory(url, under: root) { stamp in
            guard stamp.matches(entry) else { throw Failure.unsafe }
            return try body(stamp)
        }
    }

    private func withRounds<T>(_ body: (IO.Stamp) throws -> T) throws -> T? {
        try IO.withDirectory(root, under: root) { _ in
            try withFolder(desk) { _ in try withFolder(rounds, body) } ?? nil
        }
    }

    private func owner(_ folder: URL, marker: IO.Stamp?) throws -> UUID? {
        let name = folder.lastPathComponent
        if WorkspaceRecyclePolicy.retained(name) {
            if name.hasPrefix("retained-") { return UUID(uuidString: String(name.dropFirst("retained-".count).prefix(36))) }
            let key = String(name.split(separator: "-")[1])
            return try WorkspacePaths.identifier(of: rounds.appendingPathComponent(key, isDirectory: true))
        }
        guard marker != nil else { return nil }
        return try WorkspacePaths.identifier(of: folder)
    }

    private func clear(_ folder: URL) throws -> Bool {
        try files.entry(at: folder.appendingPathComponent("undo.json")) == nil &&
            files.entry(at: folder.appendingPathComponent("write-back.json")) == nil
    }

    private func proof(_ folder: URL, parent: IO.Stamp) throws -> Proof? {
        try IO.withDirectory(folder, under: root) { stamp in
            let marker = folder.appendingPathComponent("retained")
            let mark: IO.Stamp?
            if let entry = try files.entry(at: marker) {
                guard entry.kind == .regular else { return nil }
                mark = try IO.identity(of: marker)
                guard mark?.matches(entry) == true else { return nil }
            } else { mark = nil }
            guard let topic = try owner(folder, marker: mark), try clear(folder) else { return nil }
            // A pending operation may also have a journal beside this old
            // snapshot, in the topic's current undo point or its stage.
            let current = try WorkspacePaths.resolve(rounds, topic)
            if current.path != folder.path, try withFolder(current, { _ in try clear(current) }) == false { return nil }
            let copies = desk.appendingPathComponent("copies", isDirectory: true)
            let available = try withFolder(copies) { _ in
                let stage = try WorkspacePaths.resolve(copies, topic)
                return try withFolder(stage) { _ in try clear(stage) } ?? true
            }
            guard available != false else { return nil }
            return Proof(parent: parent, folder: stamp, marker: mark, owner: topic)
        }
    }

    /// Commit the migration marker before the first move. If we crash, any
    /// remaining snapshots stay selectable, with no second automatic attempt.
    func collectOnce() throws {
        try IO.withDirectory(root, under: root) { _ in
            let marker = root.appendingPathComponent(".retained-snapshots-v1", isDirectory: true)
            guard try files.entry(at: marker) == nil else { return }
            do { try files.createPrivateDirectory(marker) }
            catch { return } // No permission or another process won the race.
            try IO.withDirectory(marker, under: root) { _ in
                for item in try contents(includeSizes: false) where item.reason == nil {
                    try? retry(item)
                }
            }
        }
    }

    func contents(includeSizes: Bool = true) throws -> [Item] {
        try withRounds { parent in
            var rows: [Item] = []
            for folder in try files.children(of: rounds) {
                let name = folder.lastPathComponent
                guard WorkspaceRecyclePolicy.retained(name) || WorkspacePaths.short(name) || UUID(uuidString: name) != nil,
                      let proof = try? proof(folder, parent: parent) else { continue }
                let reason: Failure?
                do { try IO.checkReaders(folder); reason = nil }
                catch { reason = IO.failure(error) }
                let size = includeSizes ? IO.size(folder, matching: proof.folder) : nil
                rows.append(Item(original: folder, reason: reason, sizeBytes: size, proof: proof))
            }
            return rows.sorted { $0.original.lastPathComponent < $1.original.lastPathComponent }
        } ?? []
    }

    func retry(_ item: Item) throws {
        let folder = item.original
        let moved = try withRounds { parent in
            guard parent == item.proof.parent,
                  folder.deletingLastPathComponent().path.utf16.elementsEqual(rounds.path.utf16),
                  let entry = try files.entry(at: folder), item.proof.folder.matches(entry),
                  try proof(folder, parent: parent) == item.proof else { throw Failure.unsafe }
            let context = WindowsDeskRecycleContext.inactive(marker: item.proof.marker)
            return try WorkspaceRecycleBin(root: root).move(folder, matching: entry, deskContext: context) { _ in
                // Recheck after checking readers and preparing the receipt,
                // immediately before the move of that exact directory.
                guard try proof(folder, parent: parent) == item.proof else { throw Failure.unsafe }
            }
        }
        guard moved != nil else { throw Failure.missing }
    }
}
#endif
