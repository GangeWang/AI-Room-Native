import Foundation
import AIROOMFiles

/// ZCode reads the desk/roundtable's private copies while the turn is running.
/// Validate all of them before starting a session: a missing file otherwise
/// becomes a text placeholder in ZCode. Never grant the model folder access.
struct ZCodeTurnInput {
    private let files: [PreparedAttachment]

    init(attachments: [PreparedAttachment], inspector: any AttachmentInspecting, check: () throws -> Void,
         read: (URL) throws -> Data = { try MediaFiles.readAttachment($0, maximumBytes: AttachmentPolicy.maxPDFBytes) }) throws {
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
            catch { throw NativeCLIError.processFailed(FailureNote.zcodeAttachmentUnreadable.text(info.fileName)) }
            try check()
            guard data.count <= limit else { throw AttachmentError.tooLarge(info.fileName) }
            guard data.count == info.byteCount, !data.isEmpty else {
                throw NativeCLIError.processFailed(FailureNote.zcodeAttachmentIncomplete.text(info.fileName))
            }
            if info.kind == .pdf {
                guard info.mediaType == "application/pdf", data.starts(with: Data("%PDF-".utf8)) else {
                    throw PDFInputError.unreadable
                }
                switch inspector.pdfState(data) {
                case .unreadable: throw PDFInputError.unreadable
                case .locked: throw PDFInputError.locked
                case .readable: break
                }
            } else {
                guard AttachmentPolicy.images[item.file.pathExtension.lowercased()] == info.mediaType else {
                    throw AttachmentError.unsupported(info.fileName)
                }
                switch inspector.imageState(data) {
                case .readable(let mimeType) where mimeType == info.mediaType: break
                case .readable: throw AttachmentError.unsupported(info.fileName)
                case .unreadable: throw AttachmentError.unreadableImage(info.fileName)
                case .tooManyPixels: throw AttachmentError.tooManyPixels(info.fileName)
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
                throw NativeCLIError.processFailed(FailureNote.zcodeAttachmentFailed.text(file.attachment.fileName))
            }
            if part == nil {
                guard !completed else {
                    throw NativeCLIError.processFailed(FailureNote.zcodeAttachmentUnconfirmed.text(file.attachment.fileName))
                }
                pending = true
            }
        }
        return !pending
    }
}
