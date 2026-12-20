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

    func removeAll() { images.removeAll() }

    /// A member's uploaded picture, decrypted once.
    private func memberImage(_ attachment: ChatAttachment?) -> NSImage? {
        guard let attachment else { return nil }
        if let cached = images[attachment.id] { return cached }
        guard let data = try? state.persistence?.loadAttachment(id: attachment.id), let image = NSImage(data: data) else { return nil }
        images[attachment.id] = image
        return image
    }

    /// The uploaded portrait, else the built-in art.
    func portraitImage(_ agent: MemberID) -> NSImage? {
        memberImage(state.card(agent)?.portrait) ?? agent.templateArt.flatMap(StudioAsset.image)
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

    /// Identifies the picture `portraitImage` returns, for caching its cut-out.
    func portraitKey(_ agent: MemberID) -> String {
        if let upload = state.card(agent)?.portrait, memberImage(upload) != nil { return "upload:\(upload.id)" }
        return "art:\(agent.templateArt ?? agent.rawValue)"
    }
}
