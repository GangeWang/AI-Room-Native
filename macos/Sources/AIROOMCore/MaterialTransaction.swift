import Foundation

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
    private let removeLink: (URL) throws -> Void
    private let removeStage: (URL) throws -> Void

    init(root: URL, removeLink: @escaping (URL) throws -> Void = { url in
        if unlink(url.path) != 0 && errno != ENOENT { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }, removeStage: @escaping (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) {
        self.root = root
        self.removeLink = removeLink
        self.removeStage = removeStage
    }

    /// Serialize recovery, publication and export, including across app processes.
    /// The kernel drops the lock when an interrupted writer exits.
    func locked<T>(_ body: () throws -> T) throws -> T {
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        return try body()
    }

    private func info(_ url: URL) throws -> stat? {
        var value = stat()
        if lstat(url.path, &value) == 0 { return value }
        if errno == ENOENT { return nil }
        throw POSIXError(.init(rawValue: errno) ?? .EIO)
    }

    private func marker(_ folder: URL) -> URL { folder.appendingPathComponent("airoom-material-v1") }

    func begin(ids: [UUID], encrypted: Bool) throws -> URL {
        let id = UUID()
        let folder = root.appendingPathComponent(".material-\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            guard let metadata = try info(folder) else { throw CocoaError(.fileNoSuchFile) }
            let manifest = Manifest(id: id, directory: UInt64(metadata.st_ino), encrypted: encrypted, attachments: ids)
            try JSONEncoder().encode(manifest).write(to: marker(folder), options: .withoutOverwriting)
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
        // link() is exclusive: it cannot replace an earlier attachment.
        if link(file(id, under: folder).path, file(id, under: root).path) != 0 {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
    }

    func recover() throws {
        let items = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        for folder in items where folder.lastPathComponent.hasPrefix(".material-") {
            try finish(folder)
        }
    }

    func finish(_ folder: URL) throws {
        guard let stat = try info(folder), stat.st_mode & S_IFMT == S_IFDIR,
              let token = try info(marker(folder)), token.st_mode & S_IFMT == S_IFREG,
              let manifest = try? JSONDecoder().decode(Manifest.self, from: Data(contentsOf: marker(folder))),
              folder.lastPathComponent == ".material-\(manifest.id)",
              manifest.directory == UInt64(stat.st_ino) else { return } // Legacy or unrelated directories.
        let state = folder.appendingPathComponent(manifest.encrypted ? "state.aesgcm" : "state.json")
        if let staged = try info(state) {
            guard staged.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadCorruptFile) }
            var remaining: [String] = []
            for id in manifest.attachments {
                let source = file(id, under: folder), target = file(id, under: root)
                do {
                    guard try info(source.deletingLastPathComponent()).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true,
                          try info(target.deletingLastPathComponent()).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true,
                          let a = try info(source), a.st_mode & S_IFMT == S_IFREG,
                          let b = try info(target), b.st_mode & S_IFMT == S_IFREG,
                          a.st_dev == b.st_dev, a.st_ino == b.st_ino else { continue }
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
