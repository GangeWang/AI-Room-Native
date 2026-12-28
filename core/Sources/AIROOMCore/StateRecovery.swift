import Foundation

/// Cleans up saved state that stopped mid-work: after the app restarts, and before a
/// restored backup or import is first written.
@MainActor
public enum StateRecovery {
    /// Live and project rooms count as existing rooms even if none can be selected in the lounge.
    static func missingRoom(in rooms: [TeamRoom]) -> TeamRoom? {
        rooms.isEmpty ? TeamRoom() : nil
    }

    /// Recover saved rooms without creating a commander, launching a task or touching a repository.
    static func recoverCommands(in state: ArchiveState, now: Date = .now) {
        var changed = false
        for index in state.archive.commandRooms.rooms.indices {
            let before = state.archive.commandRooms.rooms[index]
            state.archive.commandRooms.rooms[index].markInterrupted(at: now)
            changed = changed || state.archive.commandRooms.rooms[index] != before
        }
        if changed { state.persist() }
    }

    /// Replies and project runs that were still going are marked interrupted, so an
    /// unconfirmed response is never promoted into another member's shared context.
    public static func interruptUnfinishedWork(in state: inout SavedState, reason: String) {
        #if os(Windows)
        // No desk request survives this launch or restore. Keep the exact text
        // (including partial output), attachments, drafts and session markers.
        for topic in state.conversations.indices {
            for row in state.conversations[topic].messages.indices {
                guard state.conversations[topic].messages[row].role == .assistant,
                      state.conversations[topic].messages[row].delivery == .inProgress else { continue }
                state.conversations[topic].messages[row].delivery = .interrupted
            }
        }
        #endif
        TeamRoom.interruptUnfinishedReplies(in: &state.rooms, reason: reason)
        LegacyProjectEngine.recoverInterruptedRuns(in: &state, reason: reason)
    }

    /// Prepare before the first write of the restored state: schedules and member chat are
    /// paused so nothing from the restored data starts on its own. True when anything was on.
    public static func prepareRestored(_ state: inout SavedState) -> Bool {
        let paused = state.autoChat.enabled || state.dailyOpening.enabled || state.schedules.contains(where: \.enabled)
        state.autoChat.enabled = false
        state.dailyOpening.enabled = false
        for index in state.schedules.indices { state.schedules[index].enabled = false }
        if let room = missingRoom(in: state.rooms) { state.rooms = [room] }
        interruptUnfinishedWork(in: &state, reason: RuntimeNote.executionInterrupted.text())
        return paused
    }
}
