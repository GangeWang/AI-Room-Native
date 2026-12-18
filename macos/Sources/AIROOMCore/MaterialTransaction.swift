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
    private struct Manifest: Codable {
        let id: UUID
        let directory: UInt64
        let encrypted: Bool
        let attachments: [UUID]
    }

    let root: URL
    private let files: TransactionFiles
    private let removeLink: (URL) throws -> Void
    private let removeStage: (URL) throws -> Void

    init(root: URL, files: TransactionFiles = TransactionFiles(),
         removeLink: ((URL) throws -> Void)? = nil,
         removeStage: ((URL) throws -> Void)? = nil) {
        self.root = root
        self.files = files
        self.removeLink = removeLink ?? files.unlinkIfPresent
        self.removeStage = removeStage ?? files.removeDirectory
    }

    /// Serialize recovery, publication and export, including across app processes.
    func locked<T>(_ body: () throws -> T) throws -> T {
        try files.withExclusiveAccess(to: root, body)
    }

    private func marker(_ folder: URL) -> URL { folder.appendingPathComponent("airoom-material-v1") }

    func begin(ids: [UUID], encrypted: Bool) throws -> URL {
        let id = UUID()
        let folder = root.appendingPathComponent(".material-\(id)", isDirectory: true)
        try files.createPrivateDirectory(folder)
        do {
            guard let metadata = try files.entry(at: folder), metadata.kind == .directory else {
                throw CocoaError(.fileNoSuchFile)
            }
            let manifest = Manifest(id: id, directory: metadata.number, encrypted: encrypted, attachments: ids)
            try files.writeNew(JSONEncoder().encode(manifest), to: marker(folder))
            return folder
        } catch {
            try? removeStage(folder)
            throw error
        }
    }

    private func file(_ id: UUID, under folder: URL) -> URL {
        folder.appendingPathComponent("attachments/\(id).aesgcm")
    }

    func install(_ id: UUID, from folder: URL) throws {
        try files.linkExclusive(from: file(id, under: folder), to: file(id, under: root))
    }

    func recover() throws {
        let items = try files.children(of: root)
        for folder in items where folder.lastPathComponent.hasPrefix(".material-") {
            try finish(folder)
        }
    }

    func finish(_ folder: URL) throws {
        guard let directory = try files.entry(at: folder), directory.kind == .directory,
              try files.entry(at: marker(folder))?.kind == .regular,
              let manifest = try? JSONDecoder().decode(Manifest.self, from: files.read(marker(folder))),
              folder.lastPathComponent == ".material-\(manifest.id)",
              manifest.directory == directory.number else { return } // Legacy or unrelated directories.
        let state = folder.appendingPathComponent(manifest.encrypted ? "state.aesgcm" : "state.json")
        if let staged = try files.entry(at: state) {
            guard staged.kind == .regular else { throw CocoaError(.fileReadCorruptFile) }
            var remaining: [String] = []
            for id in manifest.attachments {
                let source = file(id, under: folder), target = file(id, under: root)
                do {
                    guard try files.entry(at: source.deletingLastPathComponent())?.kind == .directory,
                          try files.entry(at: target.deletingLastPathComponent())?.kind == .directory,
                          let original = try files.entry(at: source), original.kind == .regular,
                          try files.entry(at: target) == original else { continue }
                    try removeLink(target)
                } catch {
                    remaining.append("\(target.lastPathComponent) (\(error.localizedDescription))")
                }
            }
            if !remaining.isEmpty {
                throw AttachmentRollbackError(cause: CocoaError(.fileWriteUnknown), remaining: remaining)
            }
        }
        // At this point either the rename succeeded or all our links are gone.
        // A cleanup failure can be retried, never report an already committed save as failed.
        try? removeStage(folder)
    }
}
