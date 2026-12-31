import Foundation
import XCTest
@testable import AIROOMCore

@MainActor final class ProjectJournalCheck: XCTestCase {
    func testReplayAllPartialCombinationsOfAProductionJournal() async throws {
        let fm = FileManager.default
        for mask in 0..<8 {
            let root = fm.temporaryDirectory.appendingPathComponent("merge-520-\(UUID())", isDirectory: true)
            defer { try? fm.removeItem(at: root) }
            let owner = root.appendingPathComponent("owner")
            try fm.createDirectory(at: owner, withIntermediateDirectories: true)
            func put(_ text: String, _ name: String, in folder: URL) throws {
                try Data(text.utf8).write(to: folder.appendingPathComponent(name))
            }
            func get(_ name: String, in folder: URL) throws -> String {
                try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            }
            try put("old", "edit.txt", in: owner)
            try put("del", "remove.txt", in: owner)
            let rounds = try WorkspaceStaging(storage: root.appendingPathComponent("rounds"), maximumBytes: 12)
            let tasks = try WorkspaceStaging(storage: root.appendingPathComponent("tasks"), maximumBytes: 12)
            let space = ProjectWorkspace(rounds: rounds, tasks: tasks)
            var round = FlowRound(key: "r1", title: "Check", goal: "Journal")
            round.status = .executing
            var task = FlowTask(key: "t", roundKey: round.key, title: "Update", member: .codex, goal: "Work")
            task.addSupplement("Reduce size")
            let folder = try space.roundFolder(round.id, original: owner.path)
            let work = try space.taskFolder(task.id, round: round.id)
            try put("prior", "keep.txt", in: folder)
            try put("newer", "edit.txt", in: work)
            try put("added", "add.txt", in: work)
            try fm.removeItem(at: work.appendingPathComponent("remove.txt"))
            let before = try tasks.inventory(tasks.baselineDirectory(task.id))
            let after = try tasks.inventory(work)
            let edits = try WorkspaceStaging.compare(before, after).map {
                WorkspaceDirectory.Edit(path: $0.path, before: before[$0.path], after: after[$0.path])
            }
            XCTAssertEqual(edits.map(\.path), ["add.txt", "edit.txt", "remove.txt"])
            // Capture a journal written by the real transaction. Construct each
            // possible subset of the three effects only in this private round.
            let journal = tasks.stageDirectory(task.id).appendingPathComponent("write-back.json")
            var captured: Data?
            try WorkspaceDirectory(folder.standardizedFileURL).transact(edits, journal: journal) {
                captured = try Data(contentsOf: journal)
            }
            if mask & 1 == 0 { try fm.removeItem(at: folder.appendingPathComponent("add.txt")) }
            if mask & 2 == 0 { try put("old", "edit.txt", in: folder) }
            if mask & 4 == 0 { try put("del", "remove.txt", in: folder) }
            try XCTUnwrap(captured).write(to: journal)
            var plan = FlowPlan(objective: "", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [task])
            let pending = try FlowMergeRecovery(workspace: space, round: round).restore(&plan, whole: true)
            XCTAssertEqual(pending.count, 1)
            XCTAssertEqual(plan.tasks.first?.status, .fixing)
            XCTAssertTrue(tasks.wasInterrupted(task.id))
            XCTAssertEqual(try get("keep.txt", in: folder), "prior")
            XCTAssertEqual(try get("edit.txt", in: folder), "old")
            XCTAssertEqual(try get("remove.txt", in: folder), "del")
            XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("add.txt").path))
            XCTAssertEqual(try get("add.txt", in: work), "added")
            XCTAssertEqual(try get("edit.txt", in: work), "newer")
            XCTAssertFalse(fm.fileExists(atPath: work.appendingPathComponent("remove.txt").path))
            XCTAssertEqual(try get("edit.txt", in: owner), "old")
            XCTAssertEqual(try get("remove.txt", in: owner), "del")
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: owner.path).count, 2)
            print("JOURNAL520 mask=\(mask) privateOnly=true pending=1")
        }
    }
}
