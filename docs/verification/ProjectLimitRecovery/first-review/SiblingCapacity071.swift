import Foundation
import XCTest
@testable import AIROOMCore

/// The 1,998 shared files have distinct contents. Both original task copies are full.
private let shared = (0..<1998).map { "shared-\($0).txt" }

private func verify(_ folder: URL, _ expected: [String]) throws {
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    XCTAssertEqual(Set(names), Set(shared + expected))
    for name in names {
        let contents = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
        XCTAssertEqual(contents, name)
    }
}

#if QA530_PRODUCER
@MainActor final class SiblingCapacity071: XCTestCase {
    func testOriginalWrite() async throws {
        let folder = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["QA526_DIR"]), isDirectory: true)
        let owner = folder.appendingPathComponent("owner")
        let fm = FileManager.default
        try fm.createDirectory(at: owner, withIntermediateDirectories: true)
        for name in shared + ["y", "z"] { try Data(name.utf8).write(to: owner.appendingPathComponent(name)) }
        var flow = ProjectFlow(title: "Capacity", folder: owner.path, members: [.claude, .codex])
        flow.step = .executing
        flow.paused = true
        flow.lead = .claude
        var round = FlowRound(key: "one", title: "One", goal: "Keep unrelated files")
        round.status = .executing
        var first = FlowTask(key: "B", roundKey: "one", title: "B", member: .claude, goal: "Add b and remove y")
        first.status = .done
        var task = FlowTask(key: "A", roundKey: "one", title: "A", member: .codex, goal: "Add a and remove z")
        task.status = .running
        flow.plan = FlowPlan(objective: "Capacity", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [first, task])
        try JSONEncoder().encode(flow).write(to: folder.appendingPathComponent("plan.json"))
        let ws = try ProjectWorkspace(root: folder, flowID: flow.id)
        let target = try ws.roundFolder(round.id, original: owner.path)
        let draft = try ws.taskFolder(task.id, round: round.id)
        let sibling = try ws.taskFolder(first.id, round: round.id)
        try fm.removeItem(at: sibling.appendingPathComponent("y"))
        try Data("b".utf8).write(to: sibling.appendingPathComponent("b"))
        try fm.removeItem(at: draft.appendingPathComponent("z"))
        try Data("a".utf8).write(to: draft.appendingPathComponent("a"))
        try ws.mergeTask(first.id, round: round.id)
        try verify(target, ["b", "z"])
        try verify(draft, ["a", "y"])
        try Data(task.id.uuidString.utf8).write(to: folder.appendingPathComponent("armed"))
        try ws.mergeTask(task.id, round: round.id)
        XCTFail("Expected the legacy writer to stop just after installing a.")
    }
}
#else
@MainActor final class SiblingCapacity071: ProjectFlowBenchCase {
    private func waitForFinish() async throws {
        for _ in 0..<3600 {
            if !running { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("Project operation still running after 180 seconds.")
    }

    func testAcceptOnlyPendingDeletionAfterAlignment() async throws {
        let folder = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["QA530_071"]), isDirectory: true)
        let owner = folder.appendingPathComponent("owner")
        let flow = try JSONDecoder().decode(ProjectFlow.self, from: Data(contentsOf: folder.appendingPathComponent("plan.json")))
        let state = try FailingState(root: folder)
        state.archive.projectFlows = [flow]
        let ws = try ProjectWorkspace(root: folder, flowID: flow.id)
        XCTAssertEqual(ws.rounds.maximumFiles, 2000)
        XCTAssertEqual(ws.tasks.maximumFiles, 2000)
        let round = try XCTUnwrap(flow.activeRound?.id)
        let target = ws.rounds.workingDirectory(round)
        try verify(target, ["a", "b", "z"])
        let runner = members(plan: plan) { folder in
            // The previous intent to remove z must survive alignment, even with no new edits.
            try verify(folder, ["a"])
        }
        let flows = coordinator(state, runner)
        let bench = Bench(id: flow.id, state: state, runner: runner, flows: flows, source: owner)
        let card = try XCTUnwrap(flows.reviewRoundLimit(flow.id))
        XCTAssertTrue(card.uncertain)
        XCTAssertEqual(card.items.map(\.path), ["a"])
        try flows.resolveRoundLimit(card, action: .keep)
        let shrink = try XCTUnwrap(flows.reviewRoundLimit(flow.id))
        XCTAssertFalse(shrink.uncertain)
        XCTAssertEqual(shrink.items.map(\.path), ["a", "b"])
        let index = try XCTUnwrap(shrink.items.firstIndex { $0.path == "b" })
        try flows.resolveRoundLimit(shrink, action: .reduce, indices: [index])
        XCTAssertNil(try flows.reviewRoundLimit(flow.id))
        try verify(target, ["a", "z"])
        let note = "Continue removing z"
        XCTAssertTrue(flows.supplementTask(flow.id, member: .codex, text: note))
        flows.resume(flow.id)
        try await waitForFinish()
        XCTAssertEqual(bench.flow.step, .acceptance)
        guard bench.flow.step == .acceptance else { return }
        try verify(owner, ["y", "z"])
        try verify(target, ["a"])
        flows.acceptRound(flow.id)
        try await waitForFinish()
        XCTAssertEqual(bench.flow.step, .completed)
        XCTAssertTrue(bench.flow.plan?.tasks.allSatisfy { $0.status == .done } == true)
        XCTAssertEqual(runner.requests.filter { $0.access == .stagedWrite }.count, 1)
        XCTAssertEqual(writes(bench, note), 1)
        try verify(owner, ["a"])
        print("CAPACITY530 original=2000 interrupted=2001 reduced=2000 ownerBefore=unchanged ownerAfter=1999 supplement=1")
    }
}
#endif
