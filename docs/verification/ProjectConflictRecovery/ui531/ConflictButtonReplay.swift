import AppKit
import XCTest
@testable import AIROOMWording
@testable import AIROOMCore
@testable import AIROOMNative

@MainActor
final class ConflictButtonReplay: XCTestCase {
    /// The two copies each fit. Merging the pending additions would exceed
    /// three files. Replacing a proposed deletion would also overfill the draft.
    private func conflict(at root: URL, deleting: Bool = false) throws
        -> (recovery: ProjectLimitRecovery, live: URL, proposal: URL) {
        let fm = FileManager.default
        let owner = root.appendingPathComponent("owner")
        try fm.createDirectory(at: owner, withIntermediateDirectories: true)
        let path = "變更.txt"
        try Data("A".utf8).write(to: owner.appendingPathComponent(path))
        let rounds = try WorkspaceStaging(storage: root.appendingPathComponent("rounds"), maximumFiles: 3)
        let tasks = try WorkspaceStaging(storage: root.appendingPathComponent("tasks"), maximumFiles: 3)
        let ws = ProjectWorkspace(rounds: rounds, tasks: tasks)
        var flow = ProjectFlow(title: "test", folder: owner.path, members: [.codex])
        flow.step = .executing
        var round = FlowRound(key: "r", title: "round", goal: "edit")
        round.status = .executing
        var task = FlowTask(key: "t", roundKey: round.key, title: "task", member: .codex, goal: "edit")
        task.status = .running
        flow.plan = FlowPlan(objective: "test", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [task])
        let work = try ws.roundFolder(round.id, original: owner.path)
        let draft = try ws.taskFolder(task.id, round: round.id)
        let live = work.appendingPathComponent(path), proposal = draft.appendingPathComponent(path)
        try Data("CCC".utf8).write(to: live)
        if deleting {
            try fm.removeItem(at: proposal)
            try Data().write(to: draft.appendingPathComponent("extra"))
        } else {
            try Data("BB".utf8).write(to: proposal)
        }
        for copy in [work, draft] { try Data().write(to: copy.appendingPathComponent("same")) }
        try Data().write(to: work.appendingPathComponent("sibling"))
        try Data().write(to: draft.appendingPathComponent("pending"))
        try Data().write(to: tasks.stageDirectory(task.id).appendingPathComponent("write-back.json"))
        return (ProjectLimitRecovery(flow: flow, workspace: ws, root: root), live, proposal)
    }

    func testVisibleConflictWindowsAndButtonDispatch() throws {
        for (language, deleting, button) in [(InterfaceLanguage.zhTW, false, 0), (.zhTW, false, 1), (.english, false, 2), (.english, true, 2)] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let data = try conflict(at: root, deleting: deleting)
            let review = try XCTUnwrap(data.recovery.review())
            let panel = RoundLimitPresentation(language: language).panel(review)
            let ui = RoundLimitConfirmation(panel, language: language)
            let timer = Timer(timeInterval: 0.35, repeats: false) { _ in
                MainActor.assumeIsolated {
                    let window = ui.alert.window
                    let buttons = ui.alert.buttons
                    XCTAssertTrue(window.isVisible)
                    XCTAssertEqual(ui.table.numberOfRows, 2)
                    XCTAssertEqual(buttons.count, 3)
                    XCTAssertNil(window.defaultButtonCell)
                    XCTAssertEqual(buttons[1].isEnabled, !deleting)
                    XCTAssertTrue(buttons[2].isEnabled)
                    XCTAssertNil(ui.selectAllButton.superview)
                    print("APPKIT531 window=\(window.frame.size) screen=\(String(describing: window.screen?.visibleFrame.size)) action=\(buttons[button].title) canUseRound=\(buttons[1].isEnabled)")
                    let target = buttons[button]
                    let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
                    XCTAssertTrue(window.contentView?.hitTest(point) === target)
                    if button == 0 {
                        let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
                        if !window.performKeyEquivalent(with: esc) { XCTFail("Escape"); NSApp.abortModal() }
                    } else if target.isEnabled { target.performClick(nil) } else { NSApp.abortModal() }
                }
            }
            RunLoop.main.add(timer, forMode: .modalPanel)
            defer { timer.invalidate() }
            ui.alert.layout()
            let response = ui.alert.runModal()
            XCTAssertEqual(response.rawValue, 1000 + button)
            let answer = ui.answer(response)
            if button == 0 { XCTAssertNil(answer) }
            else {
                let selection = try XCTUnwrap(answer)
                XCTAssertEqual(selection.0, button == 1 ? .useRound : .useProposal)
                XCTAssertEqual(selection.1, [])
                try data.recovery.resolve(review, action: selection.0, indices: selection.1)
            }
            XCTAssertEqual(try Data(contentsOf: data.live), Data("CCC".utf8))
        }
    }
}
