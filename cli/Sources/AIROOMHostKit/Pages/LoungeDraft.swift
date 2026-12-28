import AIROOMCore
import AIROOMIdentity
import Foundation

/// The message being written in the lounge, whom it is for and which question it answers. Like
/// on the Mac it is not saved to disk. Each topic keeps its own text for this session.
@MainActor
final class LoungeDraft {
    /// `after` is the owner's last message: a draft typed before it is not the draft that follows it.
    struct Known: Encodable, Equatable { let text: String, edit: Int, after: UUID?, target: MemberID?, answering: UUID? }

    private struct Entry {
        var text = ""
        var chosen: MemberID?, question: UUID?
    }

    private var topics: [UUID: Entry] = [:]
    /// One editor counts its changes across all topics, including switches.
    private var edit = 0

    func type(_ words: String, edit: Int, in id: UUID) {
        topics[id, default: Entry()].text = words
        self.edit = edit
    }

    func choose(_ agent: MemberID?, in id: UUID) { topics[id, default: Entry()].chosen = agent }

    /// The answer goes to whoever asked, unless the owner already named someone.
    func answer(_ asked: LoungeQuestion, by name: String, in id: UUID) {
        var entry = topics[id] ?? Entry()
        entry.question = asked.id
        if !entry.text.hasPrefix("@") { entry.text = "@\(name) " + entry.text }
        topics[id] = entry
    }

    func clear(in id: UUID) {
        topics[id]?.text = ""
        topics[id]?.question = nil
    }

    func text(in id: UUID) -> String { topics[id]?.text ?? "" }
    /// Someone who left the room or was switched off is no longer asked.
    func target(in room: TeamRoom, of enabled: [MemberID]) -> MemberID? {
        guard let chosen = topics[room.id]?.chosen, room.participants.contains(chosen), enabled.contains(chosen) else { return nil }
        return chosen
    }
    func answering(in room: TeamRoom) -> UUID? {
        guard let question = topics[room.id]?.question, room.lounge.pendingQuestions.contains(where: { $0.id == question }) else { return nil }
        return question
    }

    func known(in room: TeamRoom, of enabled: [MemberID]) -> Known {
        Known(text: text(in: room.id), edit: edit, after: room.entries.last { $0.speaker == .user && ArchiveText.owner.matches($0.displayName) }?.id,
              target: target(in: room, of: enabled), answering: answering(in: room))
    }
}
