import AIROOMFiles
import Foundation

public enum AttachmentPreparation {
    /// Decrypts image/PDF attachments to a private temp folder; text files are inlined.
    public static func prepare(_ items: [ChatAttachment], from persistence: LocalStateStore?)
        throws -> (files: [PreparedAttachment], inline: String, scratch: URL?) {
        try prepare(items, from: persistence, temporary: FileManager.default.temporaryDirectory)
    }

    static func prepare(_ items: [ChatAttachment], from persistence: LocalStateStore?, temporary: URL)
        throws -> (files: [PreparedAttachment], inline: String, scratch: URL?) {
        guard !items.isEmpty else { return ([], "", nil) }
        guard let persistence else { throw CocoaError(.fileReadNoSuchFile) }
        let texts = try items.filter { $0.kind == .text }.map { item in
            (item, try persistence.loadAttachment(id: item.id))
        }
        let binaries = items.filter { $0.kind != .text }
        guard !binaries.isEmpty else { return ([], AttachmentPolicy.inline(texts), nil) }
        let scratch = try FileAccessPath.ordinary(temporary).appendingPathComponent("airoom-attachments-\(UUID().uuidString)", isDirectory: true)
        let disk = TransactionFiles()
        try disk.createPrivateDirectory(scratch)
        // The caller takes ownership only on success. An error on file N must
        // not strand the already decrypted files in a directory nobody received.
        var handedOff = false
        defer { if !handedOff { removeScratch(scratch) } }
        let files = try binaries.enumerated().map { index, item -> PreparedAttachment in
            let ext = item.kind == .pdf ? "pdf" : (item.fileName as NSString).pathExtension.lowercased()
            // A lounge request may reference the same stored picture twice.
            let file = scratch.appendingPathComponent("\(index)-\(item.id.uuidString).\(ext)", isDirectory: false)
            // The Windows extended prefix belongs only to the write. CLI clients
            // can normalize //?/ into /?/ before opening the attachment.
            try disk.writeNew(persistence.loadAttachment(id: item.id), to: file)
            return PreparedAttachment(attachment: item, file: file)
        }
        handedOff = true
        return (files, AttachmentPolicy.inline(texts), scratch)
    }

    static func removeScratch(_ scratch: URL?) {
        if let scratch { try? TransactionFiles().removeDirectory(scratch) }
    }
}
