import AppKit
import SwiftUI
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

/// Drive ChatView's real buttons with an isolated workspace and reversible trash.
@MainActor
final class DeskComparisonWindowTests: XCTestCase {
    private func waitFor(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Expected desk transition did not occur", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func button(_ label: String, in view: Any) -> AnyObject? {
        let node = view as AnyObject
        if node.accessibilityRole?() == .button, node.accessibilityLabel?() == label { return node }
        for child in (node.accessibilityChildren?() ?? nil) ?? [] {
            if let match = button(label, in: child) { return match }
        }
        return nil
    }

    private func shows(_ fragment: String, in view: Any) -> Bool {
        let node = view as AnyObject
        // SwiftUI static text exposes the AX value but need not conform to NSAccessibilityProtocol.
        if node.accessibilityRole?() == .staticText, let text = node as? NSObject,
           text.responds(to: NSSelectorFromString("accessibilityValue")),
           let value = text.value(forKey: "accessibilityValue") as? String, value.contains(fragment) { return true }
        return ((node.accessibilityChildren?() ?? nil) ?? []).contains { shows(fragment, in: $0) }
    }

    private func press(_ label: String, in view: Any, line: UInt = #line) throws {
        let control = try XCTUnwrap(button(label, in: view), label, line: line)
        XCTAssertTrue(control.isAccessibilityEnabled?() == true, label, line: line)
        // SwiftUI sometimes returns false for sheet buttons. Check the actual state after each press.
        _ = try XCTUnwrap(control.accessibilityPerformPress?(), label, line: line)
    }

    private struct Fixture {
        let model: WorkbenchModel
        let window: NSWindow
        let host: NSView
        let first, other: UUID
        let copy, second, trash: URL
        var note: URL { copy.appendingPathComponent("note.txt") }
        var blocked: URL { copy.appendingPathComponent(".env") }
    }

    private func withFailedComparison(_ check: @MainActor (Fixture) async throws -> Void) async throws {
        _ = NSApplication.shared
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("desk-ui-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        let original = root.appendingPathComponent("source"), trash = root.appendingPathComponent("trash")
        for url in [original, trash] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
        let desk = try DeskWorkspace(root: root.appendingPathComponent("desk")) { item in
            let next = trash.appendingPathComponent(UUID().uuidString)
            try fm.moveItem(at: item, to: next)
            return next
        }
        let file = original.appendingPathComponent("note.txt")
        try Data("original".utf8).write(to: file)
        var first = Conversation(agent: .codex, workFolder: original.path)
        first.draft = "First topic"
        var other = Conversation(agent: .codex, workFolder: original.path)
        other.draft = "Other topic"
        other.archived = true
        let disk = try LocalStateStore(root: root.appendingPathComponent("state"), protector: TestStateProtector())
        try disk.save(SavedState(settings: NativeSettings(language: .zhTW), conversations: [first, other]))
        try desk.beginRound(topic: first.id, agent: .codex, original: original.path)
        let copy = desk.staging.workingDirectory(first.id)
        try Data("first".utf8).write(to: copy.appendingPathComponent("note.txt"))
        try desk.beginRound(topic: first.id, agent: .codex, original: original.path)
        try Data("second".utf8).write(to: copy.appendingPathComponent("note.txt"))
        try Data("synthetic".utf8).write(to: copy.appendingPathComponent(".env"))
        let retained = desk.root.appendingPathComponent("rounds/retained-\(first.id)-\(UUID())")
        try fm.createDirectory(at: retained, withIntermediateDirectories: true)
        try Data("retained".utf8).write(to: retained.appendingPathComponent("keep.txt"))
        try desk.beginRound(topic: other.id, agent: .codex, original: original.path)
        let second = desk.staging.workingDirectory(other.id).appendingPathComponent("note.txt")
        try Data("other".utf8).write(to: second)
        let runner = FakeCLIRunner([:])
        let model = WorkbenchModel(store: disk, startsBackgroundWork: false, deskWorkspace: desk, runner: runner)
        try await waitFor { model.lifecycle.host.isLoaded }
        XCTAssertEqual(model.desk.activeTopic(for: .codex)?.id, first.id)
        try await withWorkbenchWindow(size: CGSize(width: 1_100, height: 790), content: {
            ChatView(agent: .codex, store: model.desk, memberLife: model.memberLife).workbenchEnvironment(model)
        }) { window, host in
            try await self.waitFor { model.desk.deskComparisonFailures[first.id] != nil }
            XCTAssertTrue(model.desk.deskUndoable.contains(first.id))
            try await self.waitFor { self.button("重新比對", in: host) != nil }
            try await check(Fixture(model: model, window: window, host: host, first: first.id, other: other.id,
                                    copy: copy, second: second, trash: trash))
        }
        XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "other")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "original")
        XCTAssertFalse(fm.fileExists(atPath: original.appendingPathComponent(".env").path))
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testWarningAndRetryInBothLanguagesNeverOfferApplyUntilComparisonSucceeds() async throws {
        try await withFailedComparison { f in
            try await waitFor { self.shows("無法比對工作副本", in: f.host) && self.shows(".env", in: f.host) }
            XCTAssertNotNil(button("在 Finder 顯示", in: f.host))
            XCTAssertNotNil(button("重新比對", in: f.host))
            XCTAssertNil(button("應用到原資料夾", in: f.host))
            f.model.preferences.setLanguage(.english)
            try await waitFor { self.shows("Could not compare the task copy", in: f.host) && self.shows(".env", in: f.host) }
            XCTAssertNotNil(button("Show in Finder", in: f.host))
            XCTAssertNil(button("Apply to original", in: f.host))
            try press("Compare again", in: f.host)
            XCTAssertNotNil(f.model.desk.deskComparisonFailures[f.first])
            try FileManager.default.removeItem(at: f.blocked)
            try press("Compare again", in: f.host)
            try await waitFor { self.button("Apply to original", in: f.host) != nil && !self.shows("Could not compare", in: f.host) }
            XCTAssertEqual(f.model.desk.deskChanges[f.first]?.map(\.path), ["note.txt"])
            try Data("blocked".utf8).write(to: f.blocked)
            f.model.desk.refreshDesk(f.first)
            try await waitFor { self.shows("Could not compare", in: f.host) && self.button("Apply to original", in: f.host) == nil }
            XCTAssertEqual(f.model.desk.deskChanges[f.first]?.map(\.path), ["note.txt"])
        }
    }

    func testUndoAfterFailedComparisonKeepsFirstRoundAndClearsWarning() async throws {
        try await withFailedComparison { f in
            try await waitFor { self.shows("無法比對工作副本", in: f.host) }
            XCTAssertNotNil(button("撤銷最近一輪", in: f.host))
            f.model.activity.state.busyAgents.insert(.codex)
            try await waitFor { self.button("撤銷最近一輪", in: f.host)?.isAccessibilityEnabled?() == false }
            f.model.activity.state.busyAgents.remove(.codex)
            f.model.preferences.setLanguage(.english)
            try await waitFor { self.shows("Could not compare", in: f.host) }
            XCTAssertEqual(try String(contentsOf: f.note, encoding: .utf8), "second")
            try press("Undo last round", in: f.host)
            try await waitFor { self.button("Apply to original", in: f.host) != nil && !self.shows("Could not compare", in: f.host) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: f.blocked.path))
            XCTAssertEqual(try String(contentsOf: f.note, encoding: .utf8), "first")
            XCTAssertNil(f.model.desk.deskComparisonFailures[f.first])
            XCTAssertFalse(f.model.desk.deskUndoable.contains(f.first))
            XCTAssertNil(button("Undo last round", in: f.host))
        }
    }

    func testDiscardConfirmationCannotDiscardEitherCopyAfterTopicSwitch() async throws {
        try await withFailedComparison { f in
            let desk = f.model.desk
            f.model.preferences.setLanguage(.english)
            @MainActor func openConfirmation() async throws -> NSWindow {
                try await waitFor { self.button("Compare again", in: f.host) != nil && self.button("Discard copy", in: f.host) != nil }
                try press("Discard copy", in: f.host)
                try await waitFor { f.window.attachedSheet.flatMap { self.button("Discard task copy", in: $0) } != nil }
                return try XCTUnwrap(f.window.attachedSheet)
            }
            let stale = try await openConfirmation()
            desk.openTopic(f.other)
            XCTAssertEqual(desk.activeTopic(for: .codex)?.id, f.other)
            try press("Discard task copy", in: stale)
            try await waitFor { f.window.attachedSheet == nil }
            XCTAssertTrue(FileManager.default.fileExists(atPath: f.note.path), "The original topic lost its task copy")
            XCTAssertTrue(FileManager.default.fileExists(atPath: f.second.path), "The new topic lost its task copy")
            XCTAssertEqual(try String(contentsOf: f.note, encoding: .utf8), "second")
            XCTAssertEqual(try String(contentsOf: f.second, encoding: .utf8), "other")
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: f.trash.path).isEmpty)
            try await waitFor { self.button("Apply to original", in: f.host) != nil }
            desk.openTopic(f.first)
            XCTAssertEqual(desk.activeTopic(for: .codex)?.id, f.first)
            let valid = try await openConfirmation()
            try press("Discard task copy", in: valid)
            try await waitFor { f.window.attachedSheet == nil && !FileManager.default.fileExists(atPath: f.copy.path) }
            XCTAssertNil(desk.deskComparisonFailures[f.first])
            let moved = try FileManager.default.contentsOfDirectory(at: f.trash, includingPropertiesForKeys: nil)
            XCTAssertEqual(moved.count, 1)
            let retained = try XCTUnwrap(moved.first).appendingPathComponent("keep.txt")
            XCTAssertEqual(try String(contentsOf: retained, encoding: .utf8), "retained")
        }
    }
}
