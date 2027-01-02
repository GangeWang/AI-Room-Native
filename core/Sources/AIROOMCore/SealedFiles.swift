import AIROOMFiles
import Foundation

/// Files only this device can open: sealed with the device key and put in place in one step.
struct SealedFiles {
    private static let magic = Data("AIROOM1\n".utf8)
    let protector: any StateProtector
    let publish: @Sendable (URL, URL) throws -> Void
    let setPermissions: @Sendable (URL) throws -> Void

    func open(_ data: Data) throws -> Data {
        guard data.starts(with: Self.magic) else { throw StateProtectionError.invalidCiphertext }
        return try protector.open(Data(data.dropFirst(Self.magic.count)))
    }

    func seal(_ data: Data) throws -> Data { Self.magic + (try protector.seal(data)) }

    func openState(_ data: Data) throws -> SavedState { try JSONDecoder().decode(SavedState.self, from: open(data)) }
    func seal(_ state: SavedState) throws -> Data { try seal(JSONEncoder().encode(state)) }

    /// Permission errors must happen before the old record is replaced. A failed
    /// save tells callers (notably project deletion) to keep using that record.
    func write(_ data: Data, to file: URL) throws {
        // The project journal is not protected by the archive lock. It
        // must never register a file for cleanup by another archive opener.
        try write(data, to: file, tracking: nil)
    }

    func write(_ data: Data, to file: URL, tracking outputKind: ArchiveWriteRecovery.Output?,
               published: () -> Void = {}) throws {
        let disk = TransactionFiles()
        let parent = file.deletingLastPathComponent(), token = UUID()
        let staging = parent.appendingPathComponent(".write-\(token)", isDirectory: true)
        try disk.createPrivateDirectory(staging)
        let folder = try disk.entry(at: staging)
        let temporary = staging.appendingPathComponent(file.lastPathComponent)
        var ticket: ArchiveWriteRecovery.Ticket?
        var journalItem: ArchiveStagingFiles.Identity?
        defer {
            if let ticket { ticket.finish() }
            else if folder?.kind == .directory, (try? disk.entry(at: staging)) == folder {
                // Only the live journal writer has this in-memory evidence.
                // A failed archive registration does not authorize a fallback.
                if let journalItem {
                    _ = try? ArchiveStagingFiles.inspect(temporary, deleting: true) { current, read in
                        guard current == journalItem else { return false }
                        var remaining = data[...]
                        while !remaining.isEmpty {
                            let chunk = try read()
                            guard !chunk.isEmpty, remaining.starts(with: chunk) else { return false }
                            remaining = remaining.dropFirst(chunk.count)
                        }
                        return try read().isEmpty
                    }
                }
                try? disk.removeEmptyDirectory(staging)
            }
        }
        let output = try FileAccessPath.url(temporary)
        try data.write(to: output, options: .withoutOverwriting)
        if let outputKind, outputKind.name == file.lastPathComponent {
            let root: URL
            if case .state = outputKind { root = parent }
            else { root = parent.deletingLastPathComponent() }
            ticket = ArchiveWriteRecovery(root: root, protector: protector).track(outputKind, stage: token, expected: data)
        } else if outputKind == nil {
            journalItem = try? ArchiveStagingFiles.identity(temporary, directory: false)
        }
        try setPermissions(output)
        try publish(temporary, file)
        // A draft moved to the backup slot is still temporary. Register its
        // new name before the write-stage proof is retired.
        published()
    }
}
