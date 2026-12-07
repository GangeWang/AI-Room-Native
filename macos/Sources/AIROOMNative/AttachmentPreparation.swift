import Foundation
import AIROOMCore

enum AttachmentPreparation {
    /// Decrypts image/PDF attachments to a private temp folder; text files are inlined.
    static func prepare(_ items: [ChatAttachment], from persistence: LocalStateStore?)
        throws -> (files: [PreparedAttachment], inline: String, scratch: URL?) {
        guard let persistence, !items.isEmpty else { return ([], "", nil) }
        let texts = items.filter { $0.kind == .text }.compactMap { item in
            (try? persistence.loadAttachment(id: item.id)).map { (item, $0) }
        }
        let binaries = items.filter { $0.kind != .text }
        guard !binaries.isEmpty else { return ([], AttachmentPolicy.inline(texts), nil) }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-attachments-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let files = try binaries.map { item -> PreparedAttachment in
            let ext = item.kind == .pdf ? "pdf" : (item.fileName as NSString).pathExtension.lowercased()
            let file = scratch.appendingPathComponent("\(item.id.uuidString).\(ext)")
            try persistence.loadAttachment(id: item.id).write(to: file, options: .atomic)
            return PreparedAttachment(attachment: item, file: file)
        }
        return (files, AttachmentPolicy.inline(texts), scratch)
    }
}
