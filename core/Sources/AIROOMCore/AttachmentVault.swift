import AIROOMCrypto
import AIROOMFiles
import Foundation

/// The attachments of one saved state, sealed like the state file, one file per attachment.
struct AttachmentVault {
    let directory: URL
    let files: SealedFiles

    private func hasDirectory() throws -> Bool {
        guard let entry = try TransactionFiles().entry(at: directory) else { return false }
        guard entry.kind == .directory else { throw AttachmentError.redirectedFolder }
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
        try files.write(try files.seal(data), to: file(id), tracking: .attachment(id))
    }

    func load(id: UUID) throws -> Data { try files.open(Data(contentsOf: FileAccessPath.url(file(id)))) }

    struct ImportPlan {
        var additions: [(id: UUID, data: Data)]
        var repairs: [UUID: (entry: TransactionFiles.Entry, digest: Data)] = [:]
    }

    /// Only portable import may repair a damaged local copy. In particular,
    /// failing to read the bytes or to obtain the key is never evidence of damage.
    func planImport(_ incoming: [(id: UUID, data: Data)]) throws -> ImportPlan {
        guard try hasDirectory() else { return ImportPlan(additions: incoming) }
        let disk = TransactionFiles()
        var plan = ImportPlan(additions: [])
        for item in incoming {
            let url = file(item.id)
            guard let entry = try disk.entry(at: url) else {
                plan.additions.append(item)
                continue
            }
            guard entry.kind == .regular else { throw CocoaError(.fileWriteFileExists) }
            let bytes = try disk.read(url)
            let existing: Data?
            do {
                existing = try files.open(bytes)
            } catch StateProtectionError.invalidCiphertext {
                existing = nil
            } catch where AuthenticatedCipher.rejectsBox(error) {
                existing = nil
            }
            if existing == nil {
                plan.repairs[item.id] = (entry, PlatformSHA256().hash(bytes))
                plan.additions.append(item)
            } else if existing != item.data {
                throw CocoaError(.fileWriteFileExists)
            }
        }
        return plan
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
