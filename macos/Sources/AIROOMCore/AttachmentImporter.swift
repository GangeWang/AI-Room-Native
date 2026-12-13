import Foundation

/// A snapshot held by the new-topic sheet. It has no file in the sealed store yet.
public struct PickedMaterial: Sendable {
    public let attachment: ChatAttachment
    let data: Data
}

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
                    let attachment: ChatAttachment
                    do { attachment = try AttachmentPolicy.classify(fileName: url.lastPathComponent, data: data) }
                    catch AttachmentError.unsupported(let name) where !executor.acceptsFiles {
                        // A text-only member must not be told it could take a picture or a PDF.
                        throw AttachmentError.unsupportedTextOnly(name)
                    }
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

    /// Keep the bytes selected by the owner even if the source changes before Start.
    /// The sheet can discard these values without having to undo any writes.
    public func pickMaterial(_ urls: [URL], existingCount: Int = 0) -> (files: [PickedMaterial], problems: [String]) {
        let available = max(0, AttachmentPolicy.maxPerMessage - max(0, existingCount))
        var problems: [String] = []
        var files: [PickedMaterial] = []
        for url in urls.prefix(available) {
            do { files.append(try readMaterial(url)) }
            catch { problems.append(error.localizedDescription) }
        }
        if urls.count > available { problems.append(AttachmentError.tooMany.localizedDescription) }
        return (files, problems)
    }

    private func readMaterial(_ url: URL) throws -> PickedMaterial {
        try fileAccess.withAccess(to: url) {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { throw AttachmentError.unsupported(url.lastPathComponent) }
            guard let size = values.fileSize, size <= AttachmentPolicy.maxPDFBytes else {
                throw AttachmentError.tooLarge(url.lastPathComponent)
            }
            let data = try Data(contentsOf: url)
            let attachment = try AttachmentPolicy.classify(fileName: url.lastPathComponent, data: data)
            return PickedMaterial(attachment: attachment, data: data)
        }
    }

    /// Immediate import for callers that already have a destination.
    public func importMaterial(_ urls: [URL]) -> (attachments: [ChatAttachment], problems: [String]) {
        var problems: [String] = []
        let attachments = urls.prefix(AttachmentPolicy.maxPerMessage).compactMap { url -> ChatAttachment? in
            do {
                let file = try readMaterial(url)
                try persistence.storeAttachment(file.data, id: file.attachment.id)
                return file.attachment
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
