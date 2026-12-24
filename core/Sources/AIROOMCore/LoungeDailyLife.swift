import Foundation

/// The members' own small moments in a lounge room: the day's first greeting, and a short chat
/// between two of them. Each line is a single stateless call.
@MainActor
final class LoungeDailyLife: SavedStateBacked {
    private let context: LoungeRoomContext
    var state: any SavedStateHolding { context.state }

    init(context: LoungeRoomContext) { self.context = context }

    /// Notes that the window was opened. True the first time each day, when a member should greet.
    func windowOpened(now: Date) -> Bool {
        guard state.storageAvailable else { return false }
        // Showing a quit warning can activate the app. A same-day activation has
        // nothing to save and must not replace the notice behind that warning.
        let previousDay = archive.dailyOpening.lastDay
        let due = archive.dailyOpening.opened(now: now)
        guard archive.dailyOpening.lastDay != previousDay else { return false }
        persist()
        return due && !context.services.activity.liveActive && !context.running
    }

    /// The configured room, or the most recently used lounge room.
    private func dailyLifeRoom(_ preferred: UUID?) -> Int? {
        if let preferred, let index = archive.rooms.firstIndex(where: { $0.id == preferred && $0.isLounge }) { return index }
        return archive.rooms.indices.filter { archive.rooms[$0].isLounge }.max { archive.rooms[$0].updatedAt < archive.rooms[$1].updatedAt }
    }

    /// The next member in turn greets. Returns the room, or nil when nobody could.
    func greet(now: Date) async -> UUID? {
        guard let roomIndex = dailyLifeRoom(archive.dailyOpening.roomID) else { return nil }
        let present = context.presentMembers(in: roomIndex)
        guard let agent = MemberLife.nextGreeter(present.map(\.agent), last: archive.dailyOpening.lastAgent),
              let member = present.first(where: { $0.agent == agent }) else { return nil }
        archive.dailyOpening.lastAgent = agent
        let roomID = archive.rooms[roomIndex].id
        let prompt = MemberLife.openingPrompt(member: member, team: archive.members, room: archive.rooms[roomIndex],
                                              ownerName: context.ownerName, now: now)
        _ = await postLifeLine(roomID: roomID, member: member, prompt: prompt)
        return roomID
    }

    /// Two lines of small talk between two members, using their routines and relations.
    /// False when the room is busy or has no two members to talk.
    func chat(in roomID: UUID) async -> Bool {
        guard state.storageAvailable, !context.running, let roomIndex = context.index(of: roomID) else { return false }
        let pair = context.presentMembers(in: roomIndex).shuffled().prefix(2)
        guard pair.count == 2, let first = pair.first, let second = pair.last else { return false }
        let opener = MemberLife.chatPrompt(member: first, other: second, team: archive.members, ownerName: context.ownerName)
        if let line = await postLifeLine(roomID: roomID, member: first, prompt: opener), !context.stopped {
            let answer = MemberLife.chatPrompt(member: second, other: first, team: archive.members, ownerName: context.ownerName, reply: line)
            _ = await postLifeLine(roomID: roomID, member: second, prompt: answer)
        }
        return true
    }

    /// One stateless line in the room. Returns the text, or nil when it failed or was stopped
    /// (a failed line is removed; nothing is retried).
    private func postLifeLine(roomID: UUID, member: MemberCard, prompt: String) async -> String? {
        guard !context.running, let index = context.index(of: roomID) else { return nil }
        let runID = UUID(), entryID = UUID()
        context.running = true
        context.stopped = false
        context.runID = runID
        archive.rooms[index].entries.append(RoomEntry(id: entryID, speaker: .assistant, agent: member.agent,
            displayName: member.name, body: SystemNote.thinking.text(), delivery: .inProgress))
        context.placeholder = (roomID, entryID)
        persist()
        defer { context.runID = nil; context.running = false; context.placeholder = nil; persist() }
        do {
            let text = try await context.services.runner.runDetailed(id: runID, agent: member.agent, prompt: String(prompt.prefix(30_000)),
                                                                     settings: archive.settings, fallbackWorkspace: context.services.workspace,
                                                                     access: .readOnly, options: CLIRunOptions(), onUpdate: { _ in })
                .text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !context.stopped, !text.isEmpty else {
                if !context.stopped { archive.rooms.indices.forEach { archive.rooms[$0].entries.removeAll { $0.id == entryID } } }
                return nil
            }
            archive.finishRoomReply(roomID: roomID, entryID: entryID, text: String(text.prefix(2_000)), delivery: .completed)
            // This member's continued conversation never sees its own lines; let it start afresh with the full room.
            if let current = context.index(of: roomID) {
                archive.rooms[current].sessions[member.agent.rawValue] = nil
            }
            return text
        } catch {
            if !context.stopped { archive.rooms.indices.forEach { archive.rooms[$0].entries.removeAll { $0.id == entryID } } }
            context.services.report(.memberChatFailed(member: member.name, cause: error))
            return nil
        }
    }
}
