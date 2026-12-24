import Foundation

/// The attachments of one saved state, sealed like the state file, one file per attachment.
struct AttachmentVault {
    let directory: URL
    let files: SealedFiles

    func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    private func file(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).aesgcm") }

    func store(_ data: Data, id: UUID) throws {
        try prepareDirectory()
        try files.write(try files.seal(data), to: file(id))
    }

    func load(id: UUID) throws -> Data { try files.open(Data(contentsOf: file(id))) }

    /// Ids of the attachments stored here (pictures, avatars, files).
    func ids() -> [UUID] {
        let stored = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return stored.filter { $0.pathExtension == "aesgcm" }
            .compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }
    }
}
