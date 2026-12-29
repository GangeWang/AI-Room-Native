import AIROOMFiles
import Foundation

/// The attachments of one saved state, sealed like the state file, one file per attachment.
struct AttachmentVault {
    let directory: URL
    let files: SealedFiles

    private func hasDirectory() throws -> Bool {
        guard let entry = try TransactionFiles().entry(at: directory) else { return false }
        guard entry.kind == .directory else { throw CocoaError(.fileReadCorruptFile) }
        return true
    }

    func prepareDirectory() throws {
        let storage = try FileAccessPath.url(directory)
        if try !hasDirectory() {
            try TransactionFiles().createPrivateDirectory(directory)
            guard try hasDirectory() else { throw CocoaError(.fileNoSuchFile) }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: storage.path)
    }

    private func file(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).aesgcm") }

    func store(_ data: Data, id: UUID) throws {
        try prepareDirectory()
        try files.write(try files.seal(data), to: file(id))
    }

    func load(id: UUID) throws -> Data { try files.open(Data(contentsOf: FileAccessPath.url(file(id)))) }

    /// Reimporting a file may legitimately bring back the same attachment.
    /// Never replace another payload still referenced by the pre-import state.
    func newFiles(in incoming: [(id: UUID, data: Data)]) throws -> [(id: UUID, data: Data)] {
        guard try hasDirectory() else { return incoming }
        let disk = TransactionFiles()
        return try incoming.filter { item in
            guard let entry = try disk.entry(at: file(item.id)) else { return true }
            guard entry.kind == .regular, try load(id: item.id) == item.data else {
                throw CocoaError(.fileWriteFileExists)
            }
            return false
        }
    }

    /// Ids of the attachments stored here (pictures, avatars, files).
    func ids() throws -> [UUID] {
        let disk = TransactionFiles()
        // A new store can have no attachment folder. A failed listing must
        // never be published as a successful export with no attachments.
        guard try hasDirectory() else { return [] }
        return try disk.children(of: directory).filter { $0.pathExtension == "aesgcm" }
            .compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }
    }
}
