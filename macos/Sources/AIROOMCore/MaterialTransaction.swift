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

    private struct WideDirectory: Codable, Equatable {
        let volume: UInt64
        let low: UInt64
        let high: UInt64

        init(_ entry: Entry) {
            volume = entry.volume
            low = entry.number
            high = entry.upperNumber
        }
    }

    private struct Manifest: Codable {
        let id: UUID
        // Mutually exclusive. Older readers require "directory" and will
        // safely ignore a wide marker rather than compare a truncated ID.
        let directory: UInt64?
        let wideDirectory: WideDirectory?
        let encrypted: Bool
        let attachments: [UUID]

        init(id: UUID, directory: Entry, encrypted: Bool, attachments: [UUID]) {
            self.id = id
            self.directory = directory.acceptsLegacyDirectoryNumber ? directory.number : nil
            wideDirectory = directory.acceptsLegacyDirectoryNumber ? nil : WideDirectory(directory)
            self.encrypted = encrypted
            self.attachments = attachments
        }

        func matches(_ entry: Entry) -> Bool {
            if let wideDirectory {
                return directory == nil && wideDirectory == WideDirectory(entry)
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

    private func marker(_ folder: URL) -> URL { folder.appendingPathComponent("airoom-material-v1") }

    func begin(ids: [UUID], encrypted: Bool) throws -> URL {
        let id = UUID()
        let folder = root.appendingPathComponent(".material-\(id)", isDirectory: true)
        try files.createPrivateDirectory(folder)
        do {
            guard let metadata = try inspect(folder), metadata.kind == .directory else {
                throw CocoaError(.fileNoSuchFile)
            }
            let manifest = Manifest(id: id, directory: metadata, encrypted: encrypted, attachments: ids)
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
        guard let directory = try inspect(folder), directory.kind == .directory,
              try inspect(marker(folder))?.kind == .regular,
              let manifest = try? JSONDecoder().decode(Manifest.self, from: files.read(marker(folder))),
              folder.lastPathComponent == ".material-\(manifest.id)",
              manifest.matches(directory) else { return } // Legacy or unrelated directories.
        let state = folder.appendingPathComponent(manifest.encrypted ? "state.aesgcm" : "state.json")
        if let staged = try inspect(state) {
            guard staged.kind == .regular else { throw CocoaError(.fileReadCorruptFile) }
            var remaining: [String] = []
            for id in manifest.attachments {
                let source = file(id, under: folder), target = file(id, under: root)
                do {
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
        // At this point either the rename succeeded or all our links are gone.
        // A cleanup failure can be retried, never report an already committed save as failed.
        try? removeStage(folder)
    }
}
