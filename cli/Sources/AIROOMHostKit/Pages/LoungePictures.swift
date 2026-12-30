import AIROOMCore
#if os(Windows)
import AIROOMFiles
#endif
import AIROOMIdentity
import Foundation

/// Pictures Codex draws in the lounge. References picked from the disk are held in memory until
/// the request goes out; the core seals them together with it.
@MainActor
final class LoungePictures {
    private let door: LoungeDoor
    private let draft: LoungeDraft
    private var picked: [UUID: LoungeImageReference] = [:]

    init(door: LoungeDoor, draft: LoungeDraft) { (self.door, self.draft) = (door, draft) }

    private struct File: Decodable { let file: String }
    private struct Request: Decodable { let room: UUID, text: String, references: [UUID] }
    private struct Copy: Decodable { let picture: UUID, path: String }
    /// `bytes` in base64: the client shows exactly what would be sent.
    private struct Pick: Encodable { let picture: LoungeEntries.Picture, bytes: String }

    private var images: ImageGenerationEngine { door.host.loungeSession.images }

    func canDraw(in room: TeamRoom?) -> Bool { images.availableMember(in: room) != nil }

    func add(to commands: HostCommands, changed: @escaping () -> Void) {
        commands.onAsk("lounge.pickReference") { [self] (with: File) in
            try door.canSave()
            guard picked.count < LoungeImageReference.limit else { throw door.refusal(.tooManyReferences) }
            var reference: LoungeImageReference?
            try door.carryOut { reference = images.pickReference(URL(fileURLWithPath: with.file)) }
            guard let reference, let preview = reference.preview else { throw door.refusal(.noSuchPicture) }
            picked[reference.id] = reference
            return Pick(picture: LoungeEntries.Picture(reference.image), bytes: preview.base64EncodedString())
        }
        // One the owner took out again, or all of them when the request was closed.
        commands.on("lounge.dropReference") { [self] (with: One) in
            guard picked.removeValue(forKey: with.picture) != nil else { throw door.refusal(.noSuchPicture) }
        }
        commands.on("lounge.dropReferences") { [self] (_: Nothing) in picked = [:] }
        commands.on("lounge.draw") { [self] (with: Request) in
            let room = try door.room(with.room)
            try door.canSave()
            guard canDraw(in: room) else { throw door.refusal(.cannotDraw) }
            let words = with.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty, words.count <= 4_000 else { throw door.refusal(.badRequest) }
            guard with.references.count <= LoungeImageReference.limit else { throw door.refusal(.tooManyReferences) }
            let references = try with.references.map(reference)
            var isAccepted = false
            try door.carryOut {
                isAccepted = door.host.loungeSession.generateImage(request: words, references: references, in: room.id) { draft.clear(in: room.id) }
            }
            guard isAccepted else { throw door.refusal(.cannotDraw) }
            picked = [:]
            changed()
        }
        commands.on("lounge.savePicture") { [self] (with: Copy) in
            try door.canSave()
            guard let image = stored(with.picture), let data = images.imageData(image) else { throw door.refusal(.noSuchPicture) }
            do {
                var file = URL(fileURLWithPath: with.path)
                #if os(Windows)
                file = try FileAccessPath.url(file)
                #endif
                try data.write(to: file, options: .atomic)
            }
            catch { throw HostError("failed", door.words.roomFailure(error)) }
        }
    }
    private struct One: Decodable { let picture: UUID }

    private func reference(_ id: UUID) throws -> LoungeImageReference {
        if let known = picked[id] { return known }
        guard let image = stored(id) else { throw door.refusal(.noSuchPicture) }
        return LoungeImageReference(stored: image)
    }

    private func stored(_ id: UUID) -> RoomImage? {
        door.host.archive.rooms.lazy.filter(\.isLounge).flatMap(\.entries).flatMap(\.images).first { $0.id == id }
    }
}
