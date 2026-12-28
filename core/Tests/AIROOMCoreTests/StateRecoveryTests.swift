import Foundation
import XCTest
@testable import AIROOMCore

/// What a restart and a restore do to work that stopped halfway.
@MainActor
final class StateRecoveryTests: XCTestCase {
    private func stateWithWorkInFlight() -> SavedState {
        var state = SavedState(members: MemberCard.defaults)
        state.rooms = [TeamRoom(entries: [
            RoomEntry(speaker: .assistant, agent: .claude, displayName: "Claude", body: "half a repl", delivery: .inProgress),
            RoomEntry(speaker: .assistant, agent: .codex, displayName: "Codex", body: "done", delivery: .completed),
        ])]
        state.projects = [ProjectRecord(title: "Fixture", originalFolder: "/tmp/x", phase: .executing)]
        return state
    }

    func testSavedDeskNoteLifetimeDoesNotDependOnWording() async throws {
        var topic = Conversation(agent: .claude)
        let plain = try JSONEncoder().encode(topic)
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("retainedFileNotes"))
        topic.noteRetainedFiles("A decision with no legacy prefix")
        topic.noteUndo("A future translation")
        topic.sessionNotes.append("An existing client")
        let encoded = try JSONEncoder().encode(topic)
        var saved = try JSONDecoder().decode(Conversation.self, from: encoded)
        XCTAssertEqual(saved, topic)
        XCTAssertEqual(saved.sessionNotes, ["A decision with no legacy prefix", "A future translation", "An existing client"])
        saved.consumeContinuationNotes()
        XCTAssertEqual(saved.sessionNotes, ["A decision with no legacy prefix"])
        XCTAssertEqual(saved.notesForNewSession, saved.sessionNotes)
        saved.sessionNotes = []
        XCTAssertTrue(saved.notesForNewSession.isEmpty)
        XCTAssertTrue(saved.sessionNotes.isEmpty)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(saved), as: UTF8.self).contains("retainedFileNotes"))
    }

    func testUnfinishedRepliesAndProjectRunsAreMarkedInterrupted() {
        var state = stateWithWorkInFlight()
        StateRecovery.interruptUnfinishedWork(in: &state, reason: "Interrupted by app restart")
        XCTAssertEqual(state.rooms[0].entries.map(\.delivery), [.interrupted, .completed])
        XCTAssertTrue(state.rooms[0].entries[0].body.hasPrefix("Interrupted by app restart"))
        XCTAssertEqual(state.rooms[0].entries[1].body, "done", "finished replies stay as they were")
        XCTAssertEqual(state.projects[0].phase, .failed)
        XCTAssertTrue(state.projects[0].report.hasPrefix("Interrupted by app restart"))
    }

    #if os(Windows)
    func testWindowsRestoreInterruptsOnlyUnfinishedAssistantRepliesIncludingArchivedTopics() {
        let messages: [ChatMessage] = [
            ChatMessage(role: .user, body: "保留", delivery: .inProgress),
            ChatMessage(role: .assistant, body: "舊回覆"),
            ChatMessage(role: .assistant, body: "一", delivery: .inProgress),
            ChatMessage(role: .assistant, body: "二", delivery: .interrupted),
            ChatMessage(role: .assistant, body: "三", delivery: .failed),
            ChatMessage(role: .assistant, body: "四", delivery: .completed),
            ChatMessage(role: .assistant, body: "五", delivery: .inProgress)
        ]
        var history = Conversation(agent: .codex, messages: messages, archived: true)
        history.sessionID = "prior"
        history.sessionThrough = messages[5].id
        history.sessionNotes = ["不要覆寫"]
        let empty = Conversation(agent: .claude, draft: "尚未送出")
        var state = SavedState(conversations: [empty, history])
        var expected = history
        expected.messages[2].delivery = .interrupted
        expected.messages[6].delivery = .interrupted
        for _ in 0..<2 {
            _ = StateRecovery.prepareRestored(&state)
            XCTAssertEqual(state.conversations, [empty, expected])
        }
    }
    #endif

    func testARestoredStatePausesEverythingThatWouldStartOnItsOwn() {
        var state = stateWithWorkInFlight()
        state.autoChat.enabled = true
        state.schedules = [ScheduledActivity(name: "中午", action: .reminder, text: "休息", hour: 12, minute: 0)]
        XCTAssertTrue(state.schedules[0].enabled)
        XCTAssertTrue(StateRecovery.prepareRestored(&state))
        XCTAssertFalse(state.autoChat.enabled)
        XCTAssertFalse(state.dailyOpening.enabled)
        XCTAssertFalse(state.schedules[0].enabled)
        XCTAssertEqual(state.rooms[0].entries[0].delivery, .interrupted)
        XCTAssertTrue(state.rooms[0].entries[0].body.hasPrefix("Execution was interrupted"))
        XCTAssertEqual(state.projects[0].phase, .failed)
    }

    func testNothingIsReportedPausedWhenNothingWasOnAndARoomIsAlwaysThere() {
        var state = SavedState(members: MemberCard.defaults)
        state.autoChat.enabled = false
        state.dailyOpening.enabled = false
        state.rooms = []
        XCTAssertFalse(StateRecovery.prepareRestored(&state))
        XCTAssertEqual(state.rooms.count, 1)
    }
}
