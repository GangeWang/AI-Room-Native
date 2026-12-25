import AIROOMCore
import AIROOMIdentity
import AIROOMWording
import Foundation

/// What was said in a room, as the client draws it.
@MainActor
struct LoungeEntries {
    let host: WorkstationHost

    struct Picture: Encodable, Equatable, Identifiable {
        let id: UUID, fileName: String, mediaType: String
        /// What Codex was really asked for, when it said so.
        let prompt: String?

        init(_ image: RoomImage) {
            (id, fileName, mediaType) = (image.id, image.attachment.fileName, image.attachment.mediaType)
            prompt = image.revisedPrompt.flatMap { $0.isEmpty ? nil : $0 }
        }
    }
    struct Reaction: Encodable, Equatable { let id: UUID, emoji: String, agent: MemberID?, name: String }
    struct Row: Encodable, Equatable, Identifiable {
        let id: UUID
        /// owner, member, note (a line of the app) or reaction (one with nothing before it).
        let kind: String
        let agent: MemberID?, name: String, body: String, at: Date
        /// replying, interrupted, failed, or nil for one that is complete.
        let state: String?
        let isMinutes: Bool, pictures: [Picture]
        var reactions: [Reaction] = []
    }

    /// An emoji alone belongs to the message before it, as in other chat apps.
    func rows(of room: TeamRoom) -> [Row] {
        let language = host.archive.settings.language
        var rows: [Row] = []
        for entry in room.entries {
            if entry.isReaction, let last = rows.lastIndex(where: { $0.kind != "note" }) {
                rows[last].reactions.append(Reaction(id: entry.id, emoji: entry.body, agent: entry.agent, name: entry.displayName))
                continue
            }
            let state: String? = switch entry.delivery {
            case .inProgress: "replying"
            case .interrupted: "interrupted"
            case .failed: "failed"
            case .completed: nil
            }
            let kind = entry.speaker == .system ? "note" : entry.isReaction ? "reaction" : entry.agent == nil ? "owner" : "member"
            rows.append(Row(id: entry.id, kind: kind, agent: entry.agent, name: entry.displayedSpeaker(language: language),
                            body: entry.displayedBody(language: language), at: entry.createdAt, state: state,
                            isMinutes: entry.isMinutes, pictures: entry.images.map(Picture.init)))
        }
        return rows
    }

    /// The exported file reads like the page: the app's own names and lines follow the interface.
    /// The Mac app does the same in LoungeStore.roomMarkdown().
    func markdown(of room: TeamRoom) -> String {
        let language = host.archive.settings.language
        var room = room
        room.title = NamePresentation(language: language).room(room.title)
        for index in room.entries.indices {
            let entry = room.entries[index]
            room.entries[index].displayName = entry.displayedSpeaker(language: language)
            room.entries[index].body = entry.displayedBody(language: language)
        }
        return LoungeEngine.markdown(room: room, language: language)
    }
}
