import Foundation
import XCTest
@testable import AIROOMCore

/// A task waiting for room to rebase must not adopt another task's edit.
final class ProjectChoiceOverlapTests: XCTestCase {
    func testWaitingAfterChoosingRoundKeepsTheLaterEditForExplicitRetry() throws {
        try check(.useRound)
    }

    func testWaitingAfterChoosingProposalKeepsTheLaterEditForExplicitRetry() throws {
        try check(.useProposal)
    }

    func testUnexpectedDraftDoesNotInheritThePreviousChoice() throws {
        try check(.useRound, revisedDraft: true)
    }

    private func check(_ action: RoundLimitReview.Action, revisedDraft: Bool = false) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let owner = root.appendingPathComponent("original", isDirectory: true)
        try fm.createDirectory(at: owner, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func write(_ text: String, _ folder: URL, _ name: String) throws {
            try Data(text.utf8).write(to: folder.appendingPathComponent(name))
        }
        func read(_ folder: URL, _ name: String) throws -> String {
            try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
        }
        try write("A", owner, "x")
        try write("z", owner, "z")
        var flow = ProjectFlow(title: "Test", folder: owner.path, members: [.claude, .codex])
        flow.step = .executing
        flow.lead = .claude
        flow.paused = true
        var round = FlowRound(key: "r", title: "Round", goal: "Round")
        round.status = .executing
        var task = FlowTask(key: "t", roundKey: "r", title: "Task", member: .codex, goal: "Edit")
        task.status = .running
        var plan = FlowPlan(objective: "QA", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [task])
        flow.plan = plan
        let project = root.appendingPathComponent("flows/\(flow.id.uuidString)")
        func stage(_ name: String) throws -> WorkspaceStaging {
            try WorkspaceStaging(storage: project.appendingPathComponent(name), maximumFiles: 5, maximumBytes: 4)
        }
        let ws = try ProjectWorkspace(rounds: stage("rounds"), tasks: stage("tasks"))
        let work = try ws.roundFolder(round.id, original: owner.path)
        try write("zzz", work, "z")
        let draft = try ws.taskFolder(task.id, round: round.id)
        try fm.removeItem(at: draft.appendingPathComponent("z"))
        try write("B", draft, "x")
        try write("p", draft, "pending")
        try write("CCC", work, "x")
        try write("pp", work, "prior")
        try write("{", ws.tasks.stageDirectory(task.id), "write-back.json")
        let review = ProjectLimitRecovery(flow: flow, workspace: ws, root: root)
        let choice = try XCTUnwrap(review.review())
        XCTAssertTrue(choice.conflicted)
        try review.resolve(choice, action: action, indices: [])
        let reduction = try XCTUnwrap(review.review())
        let selected = reduction.items.indices.filter { ["prior", "z"].contains(reduction.items[$0].path) }
        XCTAssertEqual(selected.count, 2)
        try review.resolve(reduction, action: .reduce, indices: selected)
        let flowRecovery = FlowMergeRecovery(workspace: ws, round: round)
        let first = try XCTUnwrap(flowRecovery.restore(&plan, whole: true).first)
        try first.finish(in: ws.tasks)
        XCTAssertTrue(ws.tasks.wasInterrupted(task.id))
        try write("D", work, "x")
        if revisedDraft { try write("E", draft, "x") }
        plan.tasks[0].addSupplement("keep the later edit")
        FlowMergeRecovery.resume(&plan.tasks[0], in: ws)
        let second = try XCTUnwrap(flowRecovery.restore(&plan, whole: true).first)
        var calls = 0
        let preserve: (UUID, [String]) throws -> Void = { id, names in
            calls += 1
            XCTAssertEqual(id, task.id)
            XCTAssertEqual(names, ["x"])
        }
        if revisedDraft {
            XCTAssertThrowsError(try second.finish(in: ws.tasks, onOverlap: preserve))
            XCTAssertEqual(calls, 0)
        } else {
            try second.finish(in: ws.tasks, onOverlap: preserve)
            XCTAssertEqual(calls, 1)
        }
        XCTAssertEqual(ws.tasks.wasInterrupted(task.id), revisedDraft)
        XCTAssertEqual(try read(work, "x"), "D")
        XCTAssertEqual(try read(work, "z"), "z")
        XCTAssertEqual(try read(draft, "x"), revisedDraft ? "E" : "B")
        XCTAssertEqual(try read(draft, "pending"), "p")
        XCTAssertEqual(try read(owner, "x"), "A")
        XCTAssertEqual(try read(choice.backup, "before-0"), "CCC")
        XCTAssertEqual(try read(choice.backup, "proposed-0"), "B")
    }
}
