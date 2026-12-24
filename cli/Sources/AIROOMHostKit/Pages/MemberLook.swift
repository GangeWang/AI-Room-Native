import AIROOMCore
import AIROOMIdentity
import Foundation

/// How a member is drawn anywhere: name, color, artwork and its framing.
/// `art` is a file that ships with the app; `portrait` and `avatar` are the
/// owner's own pictures, read with `attachment.read`.
struct MemberLook: Encodable, Equatable {
    let id: MemberID, name: String, color: String, executor: String
    let art: String?, portrait: UUID?, avatar: UUID?
    let face: PortraitFaceAnchor?, avatarFace: PortraitFaceAnchor?
    let scale: Double, offsetX: Double, offsetY: Double

    init(_ card: MemberCard) {
        let builtIn = card.agent == .claude ? "claudia" : card.agent == .codex ? "gptia" : nil
        let template = MemberTemplate.all.first { $0.id == card.template ?? builtIn }
        id = card.agent
        name = card.name
        color = card.color.isEmpty ? template?.color ?? "" : card.color
        executor = card.executorName
        art = template?.art
        portrait = card.portrait?.id
        avatar = card.avatar?.id
        face = card.avatarCrop ?? (card.portrait == nil ? template?.face : MemberTemplate.initialFace)
        avatarFace = card.avatarImageCrop
        scale = card.portraitScale ?? 1
        offsetX = card.portraitOffset?.clamped.x ?? 0
        offsetY = card.portraitOffset?.clamped.y ?? 0
    }
}
