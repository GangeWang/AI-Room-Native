#if os(Windows)
import AIROOMFiles
import Foundation

/// The checkout and its private git directory may live on different volumes.
/// Each transfer stays on its own volume. Only the app keeps the catalog.
struct WindowsRoomRetirement {
    private struct Destination {
        let url: URL
        let bin: WorkspaceRecycleBin
        let external: Bool

        func preflight() throws -> TransactionFiles.Entry {
            guard let expected = try TransactionFiles().entry(at: url) else {
                throw RecycleFailure(reason: .unconfirmed, path: PathRules.windows.native(url.path))
            }
            return try WorkspaceRecyclePolicy.withFailurePath(url, matching: expected) {
                guard try bin.checkMove(url) == expected else { throw WorkspaceRecycleBin.Failure.unsafe }
                return expected
            }
        }

        @discardableResult
        func move(_ expected: TransactionFiles.Entry, catalog: WorkspaceRecycleCatalog) throws -> URL {
            try WorkspaceRecyclePolicy.withFailurePath(url, matching: expected) {
                if external { return try catalog.moveRegistered(url, matching: expected, to: bin) }
                return try bin.move(url, matching: expected)
            }
        }
    }

    private let tree: Destination
    private let git: Destination
    private let catalog: WorkspaceRecycleCatalog

    init(_ workspace: RoomWorkspace) {
        let work = workspace.work, data = workspace.gitDirectory
        let parent = data.deletingLastPathComponent()
        let area = work.deletingLastPathComponent()
        tree = Destination(url: work, bin: WorkspaceRecycleBin(commandArea: area, worktree: work), external: true)
        if parent.lastPathComponent == "command-rooms" {
            let root = parent.deletingLastPathComponent()
            catalog = WorkspaceRecycleCatalog(root: root)
            git = Destination(url: data, bin: WorkspaceRecycleBin(root: root), external: false)
        } else {
            // Callers supplying a standalone room store have no enclosing Host.
            catalog = WorkspaceRecycleCatalog(root: parent)
            git = Destination(url: data, bin: WorkspaceRecycleBin(commandData: parent, gitDirectory: data), external: true)
        }
    }

    func finishGitOnly(beforeMove: () throws -> Void) throws {
        let expected = try git.preflight()
        try Task.checkCancellation()
        try beforeMove()
        try Task.checkCancellation()
        try git.move(expected, catalog: catalog)
    }

    func retire(beforeMove: () throws -> Void) throws {
        let checkout = try tree.preflight()
        let data = try git.preflight()
        try Task.checkCancellation()
        try beforeMove()
        try Task.checkCancellation()
        let location = try tree.move(checkout, catalog: catalog)
        do {
            try git.move(data, catalog: catalog)
        } catch {
            // Never overwrite a replacement or act on an unverified git move.
            let refusal = (error as? RecycleFailure) ?? RecycleFailure(
                reason: .unconfirmed, path: PathRules.windows.native(git.url.path))
            if refusal.reason != .unconfirmed,
               let id = UUID(uuidString: location.deletingLastPathComponent().lastPathComponent),
               (try? catalog.restore(id)) != nil {
                throw refusal
            }
            throw PartialRetirement(work: PathRules.windows.native(tree.url.path), refusal: refusal)
        }
    }
}
#endif
