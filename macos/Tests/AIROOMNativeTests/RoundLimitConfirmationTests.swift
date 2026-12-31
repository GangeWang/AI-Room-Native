import AppKit
import XCTest
import AIROOMWording
@testable import AIROOMCore
@testable import AIROOMNative

@MainActor
final class RoundLimitConfirmationTests: XCTestCase {
    func testOnlyAnExplicitSelectionAllowsReductionAndCancelDoesNothing() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let owner = root.appendingPathComponent("owner")
        try fm.createDirectory(at: owner, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let rounds = try WorkspaceStaging(storage: root.appendingPathComponent("rounds"), maximumFiles: 2)
        let tasks = try WorkspaceStaging(storage: root.appendingPathComponent("tasks"))
        let ws = ProjectWorkspace(rounds: rounds, tasks: tasks)
        var flow = ProjectFlow(title: "test", folder: owner.path, members: [.codex])
        flow.step = .executing
        var round = FlowRound(key: "x", title: "test", goal: "goal")
        round.status = .executing
        let task = FlowTask(key: "t", roundKey: round.key, title: "task", member: .codex, goal: "test")
        flow.plan = FlowPlan(objective: "test", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [task])
        let work = try ws.roundFolder(round.id, original: owner.path)
        for name in ["a", "b", "c"] { try Data(name.utf8).write(to: work.appendingPathComponent(name)) }
        let recovery = ProjectLimitRecovery(flow: flow, workspace: ws, root: root)
        let review = try XCTUnwrap(recovery.review())
        let ui = RoundLimitConfirmation(RoundLimitPresentation(language: .english).panel(review))
        XCTAssertEqual(ui.alert.messageText, "Reduce this round’s working copy")
        XCTAssertNil(ui.alert.window.defaultButtonCell)
        XCTAssertEqual(ui.alert.buttons[0].keyEquivalent, "\u{1b}")
        XCTAssertFalse(ui.alert.buttons[1].isEnabled)
        XCTAssertNil(ui.answer(.alertSecondButtonReturn))
        XCTAssertEqual(ui.boxes.count, 3)
        ui.boxes[1].performClick(nil)
        XCTAssertTrue(ui.alert.buttons[1].isEnabled)
        XCTAssertNil(ui.answer(.alertFirstButtonReturn))
        XCTAssertNil(ui.answer(.alertThirdButtonReturn))
        let selection = try XCTUnwrap(ui.answer(.alertSecondButtonReturn))
        XCTAssertEqual(selection.0, .reduce)
        XCTAssertEqual(selection.1, [1])
        try recovery.resolve(review, action: selection.0, indices: selection.1)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: work.path).sorted(), ["a", "c"])
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: owner.path).isEmpty)
    }
}
