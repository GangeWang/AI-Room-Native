import Foundation

/// Brings files the owner picked into the sealed attachment store. Each kind of upload keeps
/// its own rules; what they share is reading the file with the owner's permission and
/// storing it encrypted. Problems come back as status lines, in the order they happened.
public struct AttachmentImporter {
    private let persistence: LocalStateStore
    private let fileAccess: any ScopedFileAccess

    /// `fileAccess` defaults to the platform's own way of reading a picked file.
    public init(persistence: LocalStateStore, fileAccess: (any ScopedFileAccess)? = nil) {
        self.persistence = persistence
        self.fileAccess = fileAccess ?? PlatformDefaults.fileAccess
    }

    /// Files for a member's next message: up to the per-message limit, each regular file
    /// small enough, of a kind the member's program can read.
    public func addToMessage(_ urls: [URL], existing: [ChatAttachment],
                             executor: Executor) -> (attachments: [ChatAttachment], problems: [String]) {
        var list = existing
        var problems: [String] = []
        for url in urls {
            guard list.count < AttachmentPolicy.maxPerMessage else {
                problems.append(AttachmentError.tooMany.localizedDescription); break
            }
            do {
                let attachment = try fileAccess.withAccess(to: url) { () throws -> ChatAttachment in
                    let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                    guard values.isRegularFile == true, (values.fileSize ?? 0) <= AttachmentPolicy.maxPDFBytes else {
                        throw AttachmentError.tooLarge(url.lastPathComponent)
                    }
                    let data = try Data(contentsOf: url)
                    let attachment = try AttachmentPolicy.classify(fileName: url.lastPathComponent, data: data)
                    if attachment.kind == .pdf && executor == .codex { throw AttachmentError.pdfNotSupported(attachment.fileName) }
                    if attachment.kind != .text && !executor.acceptsFiles { throw AttachmentError.filesNotSupported(attachment.fileName) }
                    try persistence.storeAttachment(data, id: attachment.id)
                    return attachment
                }
                list.append(attachment)
            } catch {
                problems.append(error.localizedDescription)
            }
        }
        return (list, problems)
    }

    /// Material for a roundtable: the first files up to the per-message limit.
    public func importMaterial(_ urls: [URL]) -> (attachments: [ChatAttachment], problems: [String]) {
        var problems: [String] = []
        let attachments = urls.prefix(AttachmentPolicy.maxPerMessage).compactMap { url -> ChatAttachment? in
            do {
                return try fileAccess.withAccess(to: url) { () throws -> ChatAttachment in
                    let data = try Data(contentsOf: url)
                    let attachment = try AttachmentPolicy.classify(fileName: url.lastPathComponent, data: data)
                    try persistence.storeAttachment(data, id: attachment.id)
                    return attachment
                }
            } catch { problems.append(error.localizedDescription); return nil }
        }
        return (attachments, problems)
    }

    /// A picture for a member's portrait or avatar: at most 8 MB, PNG, JPG or WebP, and
    /// one `decodes` can open (the App checks with its own image decoder).
    public func importMemberImage(_ url: URL, language: InterfaceLanguage,
                                  decodes: (Data) -> Bool) -> Result<ChatAttachment, AttachmentImportFailure> {
        fileAccess.withAccess(to: url) { storeMemberImage(url, language: language, decodes: decodes) }
    }

    private func storeMemberImage(_ url: URL, language: InterfaceLanguage,
                                  decodes: (Data) -> Bool) -> Result<ChatAttachment, AttachmentImportFailure> {
        guard let data = try? Data(contentsOf: url), data.count <= 8 * 1_048_576 else {
            return .failure(AttachmentImportFailure(message: LocalizedUI.text("圖片需在 8 MB 以內。", language: language)))
        }
        guard let type = GeneratedImages.imageType(data), decodes(data) else {
            return .failure(AttachmentImportFailure(message: LocalizedUI.text("只支援 PNG、JPG 或 WebP 圖片。", language: language)))
        }
        let attachment = ChatAttachment(fileName: url.lastPathComponent, kind: .image, mediaType: type.mediaType, byteCount: data.count)
        do { try persistence.storeAttachment(data, id: attachment.id) }
        catch { return .failure(AttachmentImportFailure(message: error.localizedDescription)) }
        return .success(attachment)
    }
}

/// Why a picked file was not stored, as a line for the status bar.
public struct AttachmentImportFailure: Error, Equatable {
    public let message: String
}
