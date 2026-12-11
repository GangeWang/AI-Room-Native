import Foundation

/// Cleans up saved state that stopped mid-work: after the app restarts, and before a
/// restored backup or import is first written.
@MainActor
public enum StateRecovery {
    /// Replies and project runs that were still going are marked interrupted, so an
    /// unconfirmed response is never promoted into another member's shared context.
    public static func interruptUnfinishedWork(in state: inout SavedState, reason: String) {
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
        if state.rooms.isEmpty { state.rooms = [TeamRoom()] }
        interruptUnfinishedWork(in: &state, reason: "Execution was interrupted")
        return paused
    }
}
