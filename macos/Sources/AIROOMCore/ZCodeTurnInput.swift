import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// ZCode reads the desk/roundtable's private copies while the turn is running.
/// Validate all of them before starting a session: a missing file otherwise
/// becomes a text placeholder in ZCode. Never grant the model folder access.
struct ZCodeTurnInput {
    private let files: [PreparedAttachment]

    init(attachments: [PreparedAttachment], check: () throws -> Void,
         read: (URL) throws -> Data = ZCodeTurnInput.readFile) throws {
        guard attachments.count <= AttachmentPolicy.maxPerMessage else { throw AttachmentError.tooMany }
        for item in attachments {
            try check()
            let info = item.attachment
            try PrivacyGuard.validatePrompt(info.fileName)
            guard info.kind != .text, item.file.isFileURL else { throw AttachmentError.unsupported(info.fileName) }
            let limit = info.kind == .pdf ? AttachmentPolicy.maxPDFBytes : AttachmentPolicy.maxImageBytes
            guard info.byteCount <= limit else { throw AttachmentError.tooLarge(info.fileName) }
            let data: Data
            do { data = try read(item.file) }
            catch { throw NativeCLIError.processFailed("ZCode 無法讀取附件，請重新附上：\(info.fileName)") }
            try check()
            guard data.count <= limit else { throw AttachmentError.tooLarge(info.fileName) }
            guard data.count == info.byteCount, !data.isEmpty else {
                throw NativeCLIError.processFailed("ZCode 附件內容不完整，請重新附上：\(info.fileName)")
            }
            if info.kind == .pdf {
                guard info.mediaType == "application/pdf", data.starts(with: Data("%PDF-".utf8)),
                      let provider = CGDataProvider(data: data as CFData),
                      let document = CGPDFDocument(provider) else { throw PDFInputError.unreadable }
                guard !document.isEncrypted || document.isUnlocked else { throw PDFInputError.locked }
                guard document.numberOfPages > 0 else { throw PDFInputError.unreadable }
            } else {
                guard AttachmentPolicy.images[item.file.pathExtension.lowercased()] == info.mediaType,
                      let source = CGImageSourceCreateWithData(data as CFData, nil),
                      CGImageSourceGetCount(source) > 0, CGImageSourceGetStatus(source) == .statusComplete,
                      let type = CGImageSourceGetType(source), UTType(type as String)?.preferredMIMEType == info.mediaType else {
                    throw AttachmentError.unsupported(info.fileName)
                }
            }
        }
        files = attachments
    }

    func parameters(sessionID: String, prompt: String) -> [String: Any] {
        var params: [String: Any] = ["sessionId": sessionID, "content": prompt, "toolDenylist": ZCode.disallowedTools]
        if !files.isEmpty {
            params["attachments"] = files.map { item -> [String: Any] in
                let info = item.attachment
                return ["kind": info.kind.rawValue, "filename": info.fileName, "mimeType": info.mediaType,
                        "sizeBytes": info.byteCount, "localPath": item.file.path]
            }
        }
        return params
    }

    /// session/send can succeed even if ZCode later replaces a file with a
    /// placeholder. Match this turn's private copies, not historical filenames.
    func verifyReceipt(_ snapshot: [String: Any], completed: Bool) throws -> Bool {
        guard !files.isEmpty else { return true }
        let messages = snapshot["messages"] as? [[String: Any]] ?? []
        let user = messages.last { ($0["info"] as? [String: Any])?["role"] as? String == "user" }
        let parts = user?["parts"] as? [[String: Any]] ?? []
        var pending = false
        for file in files {
            let part = parts.first { part in
                guard part["type"] as? String == "file" else { return false }
                let meta = part["metadata"] as? [String: Any]
                if let path = meta?["originalUrl"] as? String { return path == file.file.path }
                return part["filename"] as? String == file.file.lastPathComponent
            }
            let metadata = part?["metadata"] as? [String: Any]
            if metadata?["errorCode"] as? String != nil || metadata?["storageKind"] as? String == "metadata_only" {
                throw NativeCLIError.processFailed("ZCode 無法讀取附件：\(file.attachment.fileName)。本輪未自動重送。")
            }
            if part == nil {
                guard !completed else {
                    throw NativeCLIError.processFailed("無法確認 ZCode 收到附件：\(file.attachment.fileName)。本輪未自動重送。")
                }
                pending = true
            }
        }
        return !pending
    }

    private static func readFile(_ url: URL) throws -> Data {
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink == false,
              let size = attributes.fileSize, size <= AttachmentPolicy.maxPDFBytes else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }
}
