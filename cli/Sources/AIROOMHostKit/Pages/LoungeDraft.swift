import AIROOMCore
import AIROOMIdentity
import Foundation

/// The message being written in the lounge, whom it is for and which question it answers. Like
/// the Mac app's it is not saved, and it belongs to one topic: another topic starts empty.
@MainActor
final class LoungeDraft {
    /// `after` is the owner's last message: a draft typed before it is not the draft that follows it.
    struct Known: Encodable, Equatable { let text: String, edit: Int, after: UUID?, target: MemberID?, answering: UUID? }

    private var room: UUID?
    private(set) var text = ""
    /// The client's count of its own edits, so it can tell its echo from a change made here.
    private var edit = 0
    private var chosen: MemberID?, question: UUID?

    private func enter(_ id: UUID) {
        guard room != id else { return }
        (room, text, chosen, question) = (id, "", nil, nil)
    }

    func type(_ words: String, edit: Int, in id: UUID) {
        enter(id)
        (text, self.edit) = (words, edit)
    }

    func choose(_ agent: MemberID?, in id: UUID) { enter(id); chosen = agent }

    /// The answer goes to whoever asked, unless the owner already named someone.
    func answer(_ asked: LoungeQuestion, by name: String, in id: UUID) {
        enter(id)
        question = asked.id
        if !text.hasPrefix("@") { text = "@\(name) " + text }
    }

    func clear() { (text, question) = ("", nil) }

    func text(in id: UUID) -> String { id == room ? text : "" }
    /// Someone who left the room or was switched off is no longer asked.
    func target(in room: TeamRoom, of enabled: [MemberID]) -> MemberID? {
        guard room.id == self.room, let chosen, room.participants.contains(chosen), enabled.contains(chosen) else { return nil }
        return chosen
    }
    func answering(in room: TeamRoom) -> UUID? {
        guard room.id == self.room, room.lounge.pendingQuestions.contains(where: { $0.id == question }) else { return nil }
        return question
    }

    func known(in room: TeamRoom, of enabled: [MemberID]) -> Known {
        Known(text: text(in: room.id), edit: edit, after: room.entries.last { $0.speaker == .user && ArchiveText.owner.matches($0.displayName) }?.id,
              target: target(in: room, of: enabled), answering: answering(in: room))
    }
}
