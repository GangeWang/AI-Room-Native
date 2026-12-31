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
        let ui = RoundLimitConfirmation(RoundLimitPresentation(language: .english).panel(review), language: .english)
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

    func testLargeListKeepsSelectionAndOnlyBuildsVisibleRows() throws {
        let long = String(repeating: "目錄/", count: 30)
        let ui = sample(count: 4_000, long: long)
        let table = ui.table
        XCTAssertEqual(table.numberOfRows, 4_000)
        XCTAssertTrue(ui.alert.window.initialFirstResponder === ui.alert.buttons[0])
        XCTAssertEqual(table.rows(in: table.visibleRect).location, 0)
        XCTAssertEqual(ui.selectAllButton.title, "全選")
        XCTAssertTrue(table.allowsMultipleSelection)
        XCTAssertTrue(table.selectedRowIndexes.isEmpty)
        XCTAssertGreaterThan(table.bounds.width, table.visibleRect.width)
        let first = try visibleCell(0, in: ui)
        let before = table.visibleRect
        first.box.performClick(nil)
        XCTAssertEqual(table.visibleRect, before)
        XCTAssertEqual(ui.selectAllButton.state, .mixed)
        XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 0))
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
        XCTAssertTrue(ui.table.selectedRowIndexes.isEmpty)
        XCTAssertTrue(window.makeFirstResponder(ui.table))
        XCTAssertTrue(window.performKeyEquivalent(with: event))
        XCTAssertEqual(ui.answer(.alertSecondButtonReturn)?.1, Array(0..<2_100))
        XCTAssertEqual(ui.selectAllButton.state, .on)
        XCTAssertTrue(ui.alert.buttons[1].isEnabled)
        XCTAssertNil(window.defaultButtonCell)
        ui.selectAllButton.performClick(nil)
        XCTAssertFalse(ui.alert.buttons[1].isEnabled)
        XCTAssertNil(ui.answer(.alertSecondButtonReturn))
        ui.table.selectRowIndexes(IndexSet(integersIn: 200..<1_200), byExtendingSelection: false)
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
