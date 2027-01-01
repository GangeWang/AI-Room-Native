import AppKit
import AIROOMCore

/// Decoded images belong to one archive. A restore can replace the bytes under the same attachment ID.
@MainActor
final class MemberImageCache {
    private let state: ArchiveState
    private var images: [UUID: NSImage] = [:]

    init(state: ArchiveState) {
        self.state = state
    }

    var onAvailable: (() -> Void)?
    private var retry: Task<Void, Never>?

    func removeAll() {
        retry?.cancel()
        retry = nil
        images.removeAll()
    }

    /// A busy store is shared by every member. Coalesce retries, and wake
    /// the visible cards only when the store stops reporting contention.
    private func retryAfterUnlock(_ id: UUID) {
        guard retry == nil else { return }
        retry = Task { [weak self] in
            _ = await AttachmentPreviewReader.read {
                self?.state.persistence?.previewAttachment(id: id) ?? .unavailable
            }
            guard !Task.isCancelled else { return }
            self?.retry = nil
            self?.onAvailable?()
        }
    }

    /// A member's uploaded picture, decrypted once.
    private func memberImage(_ attachment: ChatAttachment?) -> NSImage? {
        guard let attachment else { return nil }
        if let cached = images[attachment.id] { return cached }
        let result = state.persistence?.previewAttachment(id: attachment.id)
        if result == .busy { retryAfterUnlock(attachment.id) }
        guard let data = result?.data, let image = NSImage(data: data) else { return nil }
        images[attachment.id] = image
        return image
    }

    /// The uploaded portrait, else the built-in art.
    func portraitImage(_ agent: MemberID) -> NSImage? { portrait(agent)?.image }

    /// Return the key with the image. An unlock between two reads must not
    /// store the fallback art under an uploaded image's key.
    func portrait(_ agent: MemberID) -> (image: NSImage, key: String)? {
        if let upload = state.card(agent)?.portrait, let image = memberImage(upload) {
            return (image, "upload:\(upload.id)")
        }
        guard let image = agent.templateArt.flatMap(StudioAsset.image) else { return nil }
        return (image, "art:\(agent.templateArt ?? agent.rawValue)")
    }

    func avatarSource(_ agent: MemberID) -> AvatarSource? {
        let card = state.card(agent)
        if let image = memberImage(card?.avatar), image.size.width > 0, image.size.height > 0 {
            // An uploaded avatar always covers the circle.
            let cover = max(1, Double(image.size.width / image.size.height))
            let fallback = PortraitFaceAnchor(x: 0.5, y: 0.5, zoom: cover)
            return AvatarSource(image: image, anchor: card?.avatarImageCrop ?? fallback, defaultAnchor: fallback,
                                zoomRange: cover...max(cover, 8), isUploadedAvatar: true)
        }
        if let image = memberImage(card?.portrait) {
            let fallback = PortraitFaceAnchor(x: 0.5, y: 0.15, zoom: 3)
            return AvatarSource(image: image, anchor: card?.avatarCrop ?? fallback, defaultAnchor: fallback,
                                zoomRange: 1...8, isUploadedAvatar: false)
        }
        guard let image = agent.templateArt.flatMap(StudioAsset.image) else { return nil }
        let face = card?.look?.face ?? MemberTemplate.initialFace
        return AvatarSource(image: image, anchor: card?.avatarCrop ?? face, defaultAnchor: face,
                            zoomRange: 2.5...7, isUploadedAvatar: false)
    }
}
