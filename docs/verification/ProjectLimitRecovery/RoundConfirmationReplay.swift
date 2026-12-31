import AppKit
import XCTest
import AIROOMWording
@testable import AIROOMCore
@testable import AIROOMNative

@MainActor final class RoundConfirmationReplay: XCTestCase {
    private func press(_ ui: RoundLimitConfirmation, button: Int, row: Int? = nil) -> NSApplication.ModalResponse {
        let alert = ui.alert
        let timer = Timer(timeInterval: 0.4, repeats: false) { _ in
            MainActor.assumeIsolated {
                let visible = alert.window.isVisible
                XCTAssertTrue(visible)
                let scroll = alert.accessoryView as? NSScrollView
                let document = scroll?.documentView
                let rect = document?.frame ?? .zero
                XCTAssertGreaterThan(rect.width, 300)
                XCTAssertGreaterThan(rect.height, 20)
                XCTAssertNil(alert.window.defaultButtonCell)
                if let row {
                    let box = ui.boxes[row]
                    box.scrollToVisible(box.bounds)
                    box.performClick(nil)
                    XCTAssertTrue(alert.buttons[1].isEnabled)
                    XCTAssertEqual(box.state, .on)
                    XCTAssertFalse(box.visibleRect.isEmpty)
                }
                print("PANEL2B visible=\(visible) title=\(alert.messageText) document=\(rect.width)x\(rect.height) action=\(alert.buttons[button].title) rows=\(ui.boxes.count)")
                if alert.buttons[button].isEnabled {
                    alert.buttons[button].performClick(nil)
                } else { NSApp.abortModal() }
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        return alert.runModal()
    }

    func testAppKitWindows() throws {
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
        let draft = try ws.taskFolder(task.id, round: round.id)
        for name in ["common","other"] { try Data(name.utf8).write(to: draft.appendingPathComponent(name)) }
        try Data("common".utf8).write(to: work.appendingPathComponent("common"))
        try Data("prior".utf8).write(to: work.appendingPathComponent("prior"))
        try Data().write(to: tasks.stageDirectory(task.id).appendingPathComponent("write-back.json"))
        let recovery = ProjectLimitRecovery(flow: flow, workspace: ws, root: root)
        let question = try XCTUnwrap(recovery.review())
        let first = RoundLimitConfirmation(RoundLimitPresentation(language: .zhTW).panel(question))
        XCTAssertNil(first.answer(press(first, button: 0)))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: work.path).sorted(), ["common","prior"])
        let next = RoundLimitConfirmation(RoundLimitPresentation(language: .english).panel(question))
        let keep = try XCTUnwrap(next.answer(press(next, button: 1)))
        XCTAssertEqual(keep.0, .keep)
        try recovery.resolve(question, action: keep.0, indices: keep.1)
        for i in 0..<40 {
            try Data("QA".utf8).write(to: work.appendingPathComponent("測試檔名-\(i).txt"))
        }
        let review = try XCTUnwrap(recovery.review())
        let ui = RoundLimitConfirmation(RoundLimitPresentation(language: .zhTW).panel(review))
        let picked = try XCTUnwrap(ui.answer(press(ui, button: 1, row: 41)))
        XCTAssertEqual(picked.0, .reduce)
        XCTAssertEqual(picked.1,[41])
        try recovery.resolve(review, action: picked.0, indices: picked.1)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: work.path).count, 41)
        XCTAssertNotNil(try recovery.review())
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: owner.path).isEmpty)
    }
}
