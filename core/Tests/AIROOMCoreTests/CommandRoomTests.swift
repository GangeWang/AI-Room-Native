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

    func testReassigningTaskIDsLeavesAUniqueRoomEqual() {
        let room = CommandRoom(title: "Unique", goal: "g", folder: "/tmp/a", commander: .claude,
                               members: [.claude], tasks: [CommandTask(member: .claude, instruction: "First"),
                                                           CommandTask(member: .claude, instruction: "Second")])

        let repaired = room.reassigningDuplicateTaskIDs {
            XCTFail("Unique tasks already have their IDs.")
            return UUID()
        }

        XCTAssertEqual(repaired, room)
    }

    func testReassigningThreeIdenticalTaskIDsPreservesRecordsAndReferences() {
        let first = CommandTask(member: .claude, instruction: "First", status: .done, result: "Original result")
        let second = CommandTask(id: first.id, member: .codex, instruction: "Second", declaredFiles: ["notes.md"],
                                 status: .done, result: "Written", commits: ["abc123"], unclaimedChanges: ["draft.md"],
                                 finishedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let third = CommandTask(id: first.id, member: .claude, instruction: "Third")
        let later = CommandTask(member: .codex, instruction: "Later unique task")
        let missingTaskID = UUID()
        let entries = [CommandEntry(kind: .taskResult, body: "Original result", taskID: first.id),
                       CommandEntry(kind: .dispatch, body: "Missing task", taskID: missingTaskID)]
        let approval = CommandApproval(action: .commit(path: "notes.md", change: .deleted, removedFraction: 1),
                                       reason: .deletesFile, taskID: first.id)
        let room = CommandRoom(title: "Repair", goal: "g", folder: "/tmp/a", commander: .claude,
                               members: [.claude, .codex], entries: entries,
                               tasks: [first, second, third, later], approvals: [approval])
        let secondID = UUID()
        let thirdID = UUID()
        var candidates = [later.id, missingTaskID, secondID, secondID, thirdID].makeIterator()
        var expected = room
        expected.tasks[1].id = secondID
        expected.tasks[2].id = thirdID

        let repaired = room.reassigningDuplicateTaskIDs {
            if let candidate = candidates.next() { return candidate }
            XCTFail("The supplied IDs should be enough.")
            return UUID()
        }

        XCTAssertEqual(repaired, expected)
    }

    func testRoomListRepairsDuplicateTaskIDsAndRoundTrips() throws {
        let completed = CommandTask(member: .claude, instruction: "First", status: .done, result: "Done")
        let queued = CommandTask(id: completed.id, member: .codex, instruction: "Second")
        let room = CommandRoom(title: "Repair", goal: "g", folder: "/tmp/a", commander: .claude,
                               members: [.claude, .codex], tasks: [completed, queued])
        let otherRoom = CommandRoom(title: "Other room", goal: "g", folder: "/tmp/b", commander: .claude,
                                    members: [.claude], tasks: [completed])
        let unreadable = JSONValue.object(["status": .string("superseded"), "futureField": .array([.bool(true)])])
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let readable = try decoder.decode([JSONValue].self, from: encoder.encode(CommandRoomList([room, otherRoom])))
        let saved = try encoder.encode(readable + [unreadable])

        let restored = try decoder.decode(CommandRoomList.self, from: saved)

        let repaired = try XCTUnwrap(restored.rooms.first)
        let reassigned = try XCTUnwrap(repaired.tasks.last)
        XCTAssertEqual(repaired.tasks.first, completed)
        XCTAssertNotEqual(reassigned.id, completed.id)
        var expected = queued
        expected.id = reassigned.id
        XCTAssertEqual(reassigned, expected)
        XCTAssertEqual(restored.rooms.last, otherRoom)
        XCTAssertEqual(restored.unreadable, [unreadable])
        let resaved = try encoder.encode(restored)
        XCTAssertEqual(try decoder.decode(CommandRoomList.self, from: resaved), restored)
        XCTAssertEqual(try decoder.decode([JSONValue].self, from: resaved).last, unreadable)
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
