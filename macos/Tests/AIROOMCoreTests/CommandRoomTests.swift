import Foundation
import XCTest
@testable import AIROOMCore

final class CommandRoomTests: XCTestCase {
    func testZeroBudgetMeansNoLimit() {
        var budget = CommandBudget(limit: 0)
        XCTAssertTrue(budget.isUnlimited)
        XCTAssertNil(budget.remaining)
        budget.spend(10_000)
        XCTAssertTrue(budget.allows(1_000))
    }

    func testLimitedBudgetStopsAtItsLimit() {
        var budget = CommandBudget(limit: 3)
        XCTAssertTrue(budget.allows(3))
        XCTAssertFalse(budget.allows(4))
        budget.spend(2)
        XCTAssertEqual(budget.remaining, 1)
        XCTAssertTrue(budget.allows())
        budget.spend()
        XCTAssertEqual(budget.remaining, 0)
        XCTAssertFalse(budget.allows())
    }

    func testNegativeBudgetValuesAreClampedToZero() throws {
        let budget = CommandBudget(limit: -5, used: -2)
        XCTAssertEqual(budget.limit, 0)
        XCTAssertEqual(budget.used, 0)
        XCTAssertTrue(budget.isUnlimited)

        var edited = CommandBudget(limit: 10)
        edited.limit = -1 // e.g. typed into the budget field
        XCTAssertEqual(edited.limit, 0)
        XCTAssertTrue(edited.allows(), "A negative entry means no limit, never an exhausted budget.")

        let saved = try JSONDecoder().decode(CommandBudget.self, from: Data(#"{"limit":-3,"used":-4}"#.utf8))
        XCTAssertEqual(saved, CommandBudget(limit: 0, used: 0))
    }

    func testRelaunchMarksRunningWorkInterruptedAndPausesTheRoom() {
        let done = CommandTask(member: .claude, instruction: "a", status: .done)
        let running = CommandTask(member: .codex, instruction: "b", status: .running)
        let queued = CommandTask(member: .claude, instruction: "c", status: .queued)
        let waiting = CommandTask(member: .codex, instruction: "d", status: .waitingQuota)
        var room = CommandRoom(title: "t", goal: "g", folder: "/tmp/x", commander: .claude, members: [.claude, .codex],
                               status: .running, tasks: [done, running, queued, waiting])
        let now = Date(timeIntervalSince1970: 1_000)
        room.markInterrupted(at: now)
        XCTAssertEqual(room.status, .paused)
        XCTAssertEqual(room.tasks.map(\.status), [.done, .interrupted, .interrupted, .interrupted])
        XCTAssertEqual(room.tasks[1].finishedAt, now)
        XCTAssertNil(room.tasks[0].finishedAt, "Finished work keeps its own record.")
        XCTAssertTrue(room.activeTasks.isEmpty)
    }

    func testRelaunchLeavesAFinishedRoomFinished() {
        var room = CommandRoom(title: "t", goal: "g", folder: "/tmp/x", commander: .claude, members: [.claude],
                               status: .finished)
        room.markInterrupted()
        XCTAssertEqual(room.status, .finished)
    }

    func testPendingApprovalsAreTheUndecidedOnes() {
        let open = CommandApproval(action: .push(branch: "command-room/x"), reason: .remote)
        let decided = CommandApproval(action: .spend(calls: 1), reason: .budgetExhausted, decision: .approved)
        let room = CommandRoom(title: "t", goal: "g", folder: "/tmp/x", commander: .claude, members: [.claude],
                               approvals: [open, decided])
        XCTAssertEqual(room.pendingApprovals.map(\.id), [open.id])
    }

    func testRoomRoundTripsThroughSavedState() throws {
        var state = SavedState()
        let task = CommandTask(member: .codex, instruction: "Write notes.md", declaredFiles: ["notes.md"],
                               status: .done, result: "done", commits: ["abc123"], unclaimedChanges: ["README.md"])
        let approval = CommandApproval(action: .commit(path: "old.txt", change: .deleted, removedFraction: 1),
                                       reason: .deletesFile, taskID: task.id)
        state.commandRooms = CommandRoomList([CommandRoom(title: "Notes", goal: "Write notes", folder: "/tmp/repo",
                                          branch: "command-room/20261204-notes", commander: .claude,
                                          members: [.claude, .codex], budget: CommandBudget(limit: 20, used: 3),
                                          status: .paused,
                                          entries: [CommandEntry(kind: .owner, body: "Go", taskID: nil)],
                                          tasks: [task], approvals: [approval])])
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(SavedState.self, from: data)
        XCTAssertEqual(decoded.commandRooms, state.commandRooms)
    }

    func testAStateWithoutCommandRoomsLoadsWithNone() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let data = try Data(contentsOf: directory.appendingPathComponent("Fixtures/state-0.4.0.json"))
        XCTAssertNil(String(data: data, encoding: .utf8)?.range(of: "commandRooms"))
        let state = try JSONDecoder().decode(SavedState.self, from: data)
        XCTAssertEqual(state.commandRooms, CommandRoomList())
        XCTAssertFalse(state.members.isEmpty, "The rest of the old state still loads.")
    }

    func testARoomThisVersionCannotReadIsKeptAndWrittenBack() throws {
        let good = CommandRoom(title: "Good", goal: "g", folder: "/tmp/a", commander: .claude, members: [.claude])
        var newer = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(good)) as? [String: Any])
        newer["id"] = UUID().uuidString
        newer["status"] = "superseded" // a status a later version added
        let list: [Any] = [newer, try JSONSerialization.jsonObject(with: JSONEncoder().encode(good)), "not even a room"]
        let state = try JSONDecoder().decode(SavedState.self,
                                             from: JSONSerialization.data(withJSONObject: ["commandRooms": list]))
        XCTAssertEqual(state.commandRooms.rooms, [good], "The readable room still loads.")
        XCTAssertEqual(state.commandRooms.unreadable.count, 2)

        // Saving again keeps both unreadable entries, unchanged.
        let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any]
        let rooms = try XCTUnwrap(saved?["commandRooms"] as? [Any])
        XCTAssertEqual(rooms.count, 3)
        XCTAssertEqual((rooms[1] as? [String: Any])?["status"] as? String, "superseded")
        XCTAssertEqual(rooms[2] as? String, "not even a room")
    }
}
