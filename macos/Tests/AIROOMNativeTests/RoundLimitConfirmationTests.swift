import AppKit
import XCTest
@testable import AIROOMWording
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
        let panel = RoundLimitPresentation(language: .english).panel(review)
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(panel)) as? [String: Any])
        XCTAssertNil(wire["conflicted"])
        XCTAssertNil(wire["canUseRound"])
        let ui = RoundLimitConfirmation(panel, language: .english)
        XCTAssertEqual(ui.alert.messageText, "Reduce this round’s working copy")
        XCTAssertNil(ui.alert.window.defaultButtonCell)
        XCTAssertEqual(ui.alert.buttons[0].keyEquivalent, "\u{1b}")
        XCTAssertFalse(ui.alert.buttons[1].isEnabled)
        XCTAssertNil(ui.answer(.alertSecondButtonReturn))
        ui.alert.layout()
        ui.alert.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(ui.table.numberOfRows, 3)
        XCTAssertEqual(ui.selectAllButton.title, "Select All")
        let cell = try XCTUnwrap(ui.table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? RoundLimitCell)
        cell.box.performClick(nil)
        XCTAssertTrue(ui.alert.buttons[1].isEnabled)
        XCTAssertTrue(ui.alert.window.firstResponder === ui.table)
        XCTAssertNil(ui.answer(.alertFirstButtonReturn))
        XCTAssertNil(ui.answer(.alertThirdButtonReturn))
        let selection = try XCTUnwrap(ui.answer(.alertSecondButtonReturn))
        XCTAssertEqual(selection.0, .reduce)
        XCTAssertEqual(selection.1, [1])
        try recovery.resolve(review, action: selection.0, indices: selection.1)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: work.path).sorted(), ["a", "c"])
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: owner.path).isEmpty)
    }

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

    func testConflictShowsThreeVersionsAndOnlyAcceptsExplicitGroupChoices() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try conflict(at: root)
        let review = try XCTUnwrap(data.recovery.review())
        let panel = RoundLimitPresentation(language: .zhTW).panel(review)
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(panel)) as? [String: Any])
        XCTAssertEqual(wire["conflicted"] as? Bool, true)
        XCTAssertEqual(wire["canUseRound"] as? Bool, true)
        XCTAssertTrue(panel.uncertain)
        XCTAssertEqual(panel.choices, [
            "[本輪與提案相同] \"same\"   本輪 0 B   任務起點 無   提案 0 B",
            "[衝突] \"變更.txt\"   本輪 3 B   任務起點 1 B   提案 2 B"
        ])
        let ui = RoundLimitConfirmation(panel, language: .zhTW)
        ui.alert.layout()
        ui.alert.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(ui.alert.buttons.map(\.title), ["取消", "以本輪版本續做", "以提案版本續做"])
        XCTAssertTrue(ui.alert.buttons.allSatisfy(\.isEnabled))
        XCTAssertNil(ui.alert.window.defaultButtonCell)
        XCTAssertTrue(ui.alert.window.initialFirstResponder === ui.alert.buttons[0])
        XCTAssertEqual(ui.alert.buttons[0].keyEquivalent, "\u{1b}")
        XCTAssertTrue(ui.alert.informativeText.contains("files.json"))
        XCTAssertTrue(ui.alert.informativeText.contains("驗收前不會修改原專案"))
        XCTAssertTrue(ui.alert.informativeText.contains("等成員再合入"))
        XCTAssertEqual((ui.backup.documentView as? NSTextView)?.string, review.backup.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: review.backup.appendingPathComponent("files.json").path))
        XCTAssertNil(ui.selectAllButton.superview)
        XCTAssertFalse(ui.table.allowsMultipleSelection)
        XCTAssertNil(try visibleCell(1, in: ui).box.superview)
        XCTAssertNil(ui.answer(.alertFirstButtonReturn))
        XCTAssertNil(ui.answer(.abort))
        let round = try XCTUnwrap(ui.answer(.alertSecondButtonReturn))
        let proposal = try XCTUnwrap(ui.answer(.alertThirdButtonReturn))
        XCTAssertEqual(round.0, .useRound)
        XCTAssertEqual(proposal.0, .useProposal)
        XCTAssertEqual(round.1, [])
        XCTAssertEqual(proposal.1, [])
        // A same-length change after opening the panel invalidates both answers.
        try Data("DD".utf8).write(to: data.proposal)
        XCTAssertThrowsError(try data.recovery.resolve(review, action: round.0, indices: round.1))
        XCTAssertThrowsError(try data.recovery.resolve(review, action: proposal.0, indices: proposal.1))
        XCTAssertEqual(try Data(contentsOf: data.live), Data("CCC".utf8))
        XCTAssertEqual(try Data(contentsOf: data.proposal), Data("DD".utf8))
    }

    func testOverfullDraftDisablesTheRoundButStillAllowsTheProposedDeletion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try conflict(at: root, deleting: true)
        let review = try XCTUnwrap(data.recovery.review())
        let panel = RoundLimitPresentation(language: .english).panel(review)
        XCTAssertEqual(panel.canUseRound, false)
        XCTAssertEqual(panel.choices, [
            "[Round matches proposal] \"same\"   Round 0 B   Task start absent   Proposal 0 B",
            "[Conflict] \"變更.txt\"   Round 3 B   Task start 1 B   Proposal absent"
        ])
        XCTAssertTrue(panel.message.contains("would exceed the task limit"))
        XCTAssertTrue(panel.message.contains("stays in the backup"))
        XCTAssertTrue(panel.message.contains("still use the proposal"))
        XCTAssertTrue(panel.message.contains("unmerged drafts"))
        let ui = RoundLimitConfirmation(panel, language: .english)
        XCTAssertEqual(ui.alert.buttons.map(\.title), ["Cancel", "Use round version", "Use proposal"])
        XCTAssertFalse(ui.alert.buttons[1].isEnabled)
        XCTAssertTrue(ui.alert.buttons[2].isEnabled)
        XCTAssertNil(ui.answer(.alertSecondButtonReturn))
        let proposal = try XCTUnwrap(ui.answer(.alertThirdButtonReturn))
        XCTAssertEqual(proposal.0, .useProposal)
        XCTAssertEqual(proposal.1, [])
        try data.recovery.resolve(review, action: proposal.0, indices: proposal.1)
        XCTAssertEqual(try Data(contentsOf: data.live), Data("CCC".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: data.proposal.path))
    }

    private func sample(count: Int, uncertain: Bool = false, long: String = "") -> RoundLimitConfirmation {
        let panel = RoundLimitPresentation.Panel(
            title: "files", message: "test", backup: "/private/sample/\(long)/backup",
            choices: (0..<count).map { "\($0 == count - 1 ? long : "")項目-\($0).txt" },
            uncertain: uncertain, primary: "test", secondary: uncertain ? "undo" : nil, cancel: "cancel")
        let ui = RoundLimitConfirmation(panel, language: .zhTW)
        ui.alert.layout()
        ui.alert.window.contentView?.layoutSubtreeIfNeeded()
        return ui
    }

    private func visibleCell(_ row: Int, in ui: RoundLimitConfirmation) throws -> RoundLimitCell {
        ui.table.scrollRowToVisible(row)
        ui.alert.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(ui.table.rows(in: ui.table.visibleRect).contains(row))
        return try XCTUnwrap(ui.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? RoundLimitCell)
    }

    private func press(_ key: String, code: UInt16, in ui: RoundLimitConfirmation, repeating: Bool = false) throws {
        XCTAssertTrue(ui.alert.window.firstResponder === ui.table)
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: key == " " ? [] : [.function, .numericPad],
            timestamp: 0, windowNumber: ui.alert.window.windowNumber, context: nil, characters: key,
            charactersIgnoringModifiers: key, isARepeat: repeating, keyCode: code))
        ui.table.keyDown(with: event)
    }

    private func clickName(_ row: Int, in ui: RoundLimitConfirmation, shift: Bool = false) throws {
        let cell = try visibleCell(row, in: ui)
        let label = try XCTUnwrap(cell.textField)
        let point = label.convert(NSPoint(x: 12, y: label.bounds.midY), to: nil)
        let window = ui.alert.window
        let hit = try XCTUnwrap(window.contentView?.hitTest(point))
        XCTAssertTrue(hit.isDescendant(of: ui.table))
        XCTAssertFalse(hit === cell.box)
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: shift ? .shift : [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        hit.mouseDown(with: event)
    }

    func testArrowsOnlyMoveTheCursorAndSpaceTogglesJustThatRow() throws {
        let ui = sample(count: 4_000)
        for index in 0..<5 { try visibleCell(index, in: ui).box.performClick(nil) }
        let five = Array(0..<5)
        XCTAssertEqual(ui.answer(.alertSecondButtonReturn)?.1, five)
        try press("\u{F701}", code: 125, in: ui)
        XCTAssertEqual(ui.table.selectedRow, 5)
        XCTAssertEqual(ui.answer(.alertSecondButtonReturn)?.1, five)
        XCTAssertEqual(try visibleCell(5, in: ui).box.state, .off)
        try press(" ", code: 49, in: ui)
        XCTAssertEqual(ui.answer(.alertSecondButtonReturn)?.1, Array(0...5))
        try press(" ", code: 49, in: ui, repeating: true)
        XCTAssertEqual(ui.answer(.alertSecondButtonReturn)?.1, Array(0...5))
        try press("\u{F700}", code: 126, in: ui)
        XCTAssertEqual(ui.table.selectedRow, 4)
        XCTAssertEqual(ui.answer(.alertSecondButtonReturn)?.1, Array(0...5))
        try press(" ", code: 49, in: ui)
        XCTAssertEqual(ui.answer(.alertSecondButtonReturn)?.1, [0, 1, 2, 3, 5])
        XCTAssertEqual(try visibleCell(4, in: ui).box.state, .off)
        XCTAssertEqual(ui.selectAllButton.state, .mixed)
        XCTAssertNil(ui.answer(.alertFirstButtonReturn))
    }

    func testFileNameAndCheckboxEachToggleOnceAndNavigationCannotAuthorizeReduction() throws {
        let ui = sample(count: 4_000)
        ui.table.focusVisibleRows()
        try press("\u{F701}", code: 125, in: ui)
        XCTAssertNil(ui.answer(.alertSecondButtonReturn))
        XCTAssertFalse(ui.alert.buttons[1].isEnabled)
        try clickName(0, in: ui)
        let first = try visibleCell(0, in: ui)
        XCTAssertEqual(first.box.accessibilityLabel(), first.textField?.stringValue)
        XCTAssertEqual(first.box.state, .on)
        XCTAssertEqual(ui.answer(.alertSecondButtonReturn)?.1, [0])
        try clickName(1, in: ui)
        XCTAssertEqual(ui.answer(.alertSecondButtonReturn)?.1, [0, 1])
        try clickName(0, in: ui)
        XCTAssertEqual(ui.answer(.alertSecondButtonReturn)?.1, [1])
        first.box.performClick(nil)
        XCTAssertEqual(first.box.state, .on)
        XCTAssertEqual(ui.answer(.alertSecondButtonReturn)?.1, [0, 1])
        try clickName(3_999, in: ui)
        XCTAssertEqual(ui.answer(.alertSecondButtonReturn)?.1, [0, 1, 3_999])
        XCTAssertEqual(try visibleCell(0, in: ui).box.state, .on)
        XCTAssertEqual(try visibleCell(1, in: ui).box.state, .on)
    }

    func testLargeListKeepsSelectionAndOnlyBuildsVisibleRows() throws {
        let long = String(repeating: "目錄/", count: 30)
        let ui = sample(count: 4_000, long: long)
        let table = ui.table
        XCTAssertEqual(table.numberOfRows, 4_000)
        XCTAssertTrue(ui.alert.window.initialFirstResponder === ui.alert.buttons[0])
        XCTAssertEqual(table.rows(in: table.visibleRect).location, 0)
        XCTAssertEqual(ui.selectAllButton.title, "全選")
        XCTAssertTrue(table.checkedRows.isEmpty)
        XCTAssertGreaterThan(table.bounds.width, table.visibleRect.width)
        let first = try visibleCell(0, in: ui)
        let before = table.visibleRect
        first.box.performClick(nil)
        XCTAssertEqual(table.visibleRect, before)
        XCTAssertEqual(ui.selectAllButton.state, .mixed)
        XCTAssertEqual(table.checkedRows, IndexSet(integer: 0))
        let last = try visibleCell(3_999, in: ui)
        XCTAssertEqual(last.textField?.stringValue, long + "項目-3999.txt")
        XCTAssertEqual(last.box.state, .off)
        let label = try XCTUnwrap(last.textField)
        XCTAssertGreaterThanOrEqual(label.bounds.width, label.intrinsicContentSize.width)
        last.box.performClick(nil)
        XCTAssertEqual(ui.answer(.alertSecondButtonReturn)?.1, [0, 3_999])
        let again = try visibleCell(0, in: ui)
        XCTAssertEqual(again.box.state, .on)
        again.box.performClick(nil)
        XCTAssertEqual(ui.answer(.alertSecondButtonReturn)?.1, [3_999])
        XCTAssertNil(ui.answer(.alertFirstButtonReturn))
        var rows = 0
        table.enumerateAvailableRowViews { _, _ in rows += 1 }
        XCTAssertGreaterThan(rows, 0)
        XCTAssertLessThan(rows, 100)
    }

    func testCommandASelectsOnlyTheFocusedListAndBulkSelectionIsReversible() throws {
        let ui = sample(count: 2_100)
        let window = ui.alert.window
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        XCTAssertTrue(window.makeFirstResponder(ui.backup.documentView))
        _ = ui.table.performKeyEquivalent(with: event)
        XCTAssertTrue(ui.table.checkedRows.isEmpty)
        XCTAssertTrue(window.makeFirstResponder(ui.table))
        XCTAssertTrue(window.performKeyEquivalent(with: event))
        XCTAssertEqual(ui.answer(.alertSecondButtonReturn)?.1, Array(0..<2_100))
        XCTAssertEqual(ui.selectAllButton.state, .on)
        XCTAssertTrue(ui.alert.buttons[1].isEnabled)
        XCTAssertNil(window.defaultButtonCell)
        ui.selectAllButton.performClick(nil)
        XCTAssertFalse(ui.alert.buttons[1].isEnabled)
        XCTAssertNil(ui.answer(.alertSecondButtonReturn))
        try clickName(200, in: ui)
        try clickName(1_199, in: ui, shift: true)
        XCTAssertEqual(ui.answer(.alertSecondButtonReturn)?.1, Array(200..<1_200))
        ui.selectAllButton.performClick(nil)
        XCTAssertEqual(ui.answer(.alertSecondButtonReturn)?.1, Array(0..<2_100))
    }

    func testBackupRemainsSelectableAndOwnershipAlwaysAppliesToTheWholeList() throws {
        let long = String(repeating: "folder/", count: 46)
        let ui = sample(count: 50, uncertain: true, long: long)
        let text = try XCTUnwrap(ui.backup.documentView as? NSTextView)
        XCTAssertTrue(text.isSelectable)
        XCTAssertFalse(text.isEditable)
        XCTAssertEqual(text.string, "/private/sample/\(long)/backup")
        XCTAssertNil(ui.selectAllButton.superview)
        XCTAssertNil(try visibleCell(49, in: ui).box.superview)
        XCTAssertNil(ui.answer(.alertFirstButtonReturn))
        XCTAssertEqual(ui.answer(.alertSecondButtonReturn)?.0, .keep)
        XCTAssertEqual(ui.answer(.alertThirdButtonReturn)?.0, .withdraw)
        XCTAssertEqual(ui.answer(.alertThirdButtonReturn)?.1, [])
    }
}
