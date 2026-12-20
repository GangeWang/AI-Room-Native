import AppKit
import SwiftUI
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

@MainActor
final class LegacyDiscussionDraftTests: XCTestCase {
    private let a = UUID()
    private let b = UUID()
    private let runner = FakeCLIRunner([
        .claude: .init(result: .success(CLIRunResult(text: "First reply"))),
        .codex: .init(result: .success(CLIRunResult(text: "Second reply")))
    ])

    private func fixture() async throws -> (WorkbenchModel, LocalStateStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("discussion-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let persistence = try LocalStateStore(root: root, protector: TestStateProtector())
        let projects = [
            ProjectRecord(id: a, title: "Project A", originalFolder: root.path, task: "task-A"),
            ProjectRecord(id: b, title: "Project B", originalFolder: root.path, task: "task-B")
        ]
        let workflows = projects.map { TeamProjectWorkflow(id: $0.id, participants: [.claude, .codex]) }
        try persistence.save(SavedState(projects: projects, teamWorkflows: workflows))
        let model = WorkbenchModel(store: persistence, startsBackgroundWork: false, runner: runner,
                                   quotaReader: FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        try await waitFor { model.lifecycle.host.isLoaded }
        XCTAssertEqual(model.archiveStore.storage, .saved)
        return (model, persistence)
    }

    private func waitFor(line: UInt = #line, _ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Window or store did not reach expected state", line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func views<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        if let view = root as? T { return [view] }
        return root.subviews.flatMap { views(type, in: $0) }
    }

    private func discussion(in window: NSWindow, task: String) async throws -> NSTextView {
        let root = try XCTUnwrap(window.contentView)
        func fields() -> [NSTextView] {
            views(NSTextView.self, in: root).filter { $0.isEditable && !$0.isFieldEditor }
        }
        try await waitFor {
            root.layoutSubtreeIfNeeded()
            return fields().count == 2 && fields().contains { $0.string == task }
        }
        return try XCTUnwrap(fields().first { $0.string != task })
    }

    private func type(_ text: String, into editor: NSTextView) throws {
        XCTAssertTrue(try XCTUnwrap(editor.window).makeFirstResponder(editor))
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        XCTAssertEqual(editor.string, text)
    }

    private func click(_ point: NSPoint, in window: NSWindow) throws {
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: type == .leftMouseDown ? 0 : 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
        }
        let down = try event(.leftMouseDown)
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
        window.sendEvent(down)
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
            if up.window === window { window.sendEvent(up) } else { NSApp.postEvent(up, atStart: true) }
        }
    }

    func testLegacySheetKeepsLayoutOnDeselectInDarkMode() async throws {
        try await checkLegacySheet(appearance: .darkAqua)
    }

    func testResizedLegacySheetKeepsLayoutOnDeselectInLightMode() async throws {
        try await checkLegacySheet(appearance: .aqua, resize: NSSize(width: 1080, height: 744))
    }

    private func checkLegacySheet(appearance: NSAppearance.Name, resize: NSSize? = nil) async throws {
        _ = NSApplication.shared
        let (model, _) = try await fixture()
        let store = model.legacyProjects
        let parent = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1150, height: 800),
                              styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        parent.alphaValue = 0
        parent.appearance = NSAppearance(named: appearance)
        parent.animationBehavior = .none
        defer {
            if let sheet = parent.attachedSheet { parent.endSheet(sheet) }
            parent.close()
        }
        parent.contentView = NSHostingView(rootView:
            ProjectRoomView(store: model.projectFlow, legacyProjects: store).workbenchEnvironment(model))
        parent.orderBack(nil)
        parent.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        // The Older projects button is the last control in the left sidebar.
        try click(NSPoint(x: 48, y: 24), in: parent)
        try await waitFor { parent.attachedSheet != nil }
        let sheet = try XCTUnwrap(parent.attachedSheet)
        sheet.alphaValue = 0
        sheet.appearance = parent.appearance
        let root = try XCTUnwrap(sheet.contentView)
        let editor = try await discussion(in: sheet, task: "task-A")
        try type("draft A", into: editor)
        let table = try XCTUnwrap(views(NSTableView.self, in: root).first)
        try await waitFor { table.selectedRow == 0 }
        try await Task.sleep(for: .milliseconds(350))
        if let resize {
            sheet.setContentSize(resize)
            try await Task.sleep(for: .milliseconds(350))
        }
        let start = root.bounds.size
        XCTAssertGreaterThanOrEqual(start.width, 960)
        XCTAssertGreaterThanOrEqual(start.height, 640)
        let list = try XCTUnwrap(table.enclosingScrollView)
        let left = list.convert(list.bounds, to: root)
        // A click below the rows clears List selection. Drive that change on the
        // real table without relying on a key window in the XCTest runner.
        XCTAssertTrue(sheet.makeFirstResponder(table))
        table.deselectAll(nil)
        try await waitFor { table.selectedRow == -1 && editor.window == nil }
        try await Task.sleep(for: .milliseconds(350))
        root.layoutSubtreeIfNeeded()
        let empty = list.convert(list.bounds, to: root)
        XCTAssertEqual(root.bounds.width, start.width, accuracy: 1)
        XCTAssertEqual(root.bounds.height, start.height, accuracy: 1)
        XCTAssertEqual(empty.minX, left.minX, accuracy: 1)
        XCTAssertEqual(empty.minY, left.minY, accuracy: 1)
        XCTAssertEqual(empty.width, left.width, accuracy: 1)
        XCTAssertEqual(empty.height, left.height, accuracy: 1)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let restored = try await discussion(in: sheet, task: "task-A")
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(root.bounds.width, start.width, accuracy: 1)
        XCTAssertEqual(root.bounds.height, start.height, accuracy: 1)
        XCTAssertEqual(restored.string, "draft A")
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testSwitchViaProjectListKeepsDiscussionDraftsAndRequestsSeparate() async throws {
        _ = NSApplication.shared
        let (model, persistence) = try await fixture()
        let store = model.legacyProjects
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1100, height: 820),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: ProjectsView(store: store).workbenchEnvironment(model))
        let targetB = store.discussionTarget(for: b)
        let first = try await discussion(in: window, task: "task-A")
        let list = try XCTUnwrap(views(NSTableView.self, in: try XCTUnwrap(window.contentView)).first)
        XCTAssertEqual(list.numberOfRows, 2)
        func select(_ row: Int, task: String) async throws -> NSTextView {
            _ = window.makeFirstResponder(list)
            list.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            let editor = try await discussion(in: window, task: task)
            XCTAssertEqual(list.selectedRow, row)
            return editor
        }

        try type("only-for-project-A", into: first)
        let second = try await select(1, task: "task-B")
        let firstVisitToB = second.string
        // Call the same entry point as the discussion button, even if it is disabled.
        store.discussProject(targetB)
        try await waitFor { !store.projectBusy }
        XCTAssertTrue(try XCTUnwrap(store.workflow(for: b)).discussion.isEmpty)
        guard firstVisitToB.isEmpty, runner.requests.isEmpty else {
            return XCTFail("Switching to B exposed A's draft or started a discussion without a B draft")
        }

        try type("only-for-project-B", into: second)
        let back = try await select(0, task: "task-A")
        XCTAssertEqual(back.string, "only-for-project-A")
        let again = try await select(1, task: "task-B")
        XCTAssertEqual(again.string, "only-for-project-B")
        store.discussProject(targetB)
        try await waitFor { !store.projectBusy && again.string.isEmpty }
        XCTAssertEqual(runner.requests.map(\.agent), [.claude, .codex])
        for request in runner.requests {
            XCTAssertTrue(request.prompt.contains("only-for-project-B"))
            XCTAssertFalse(request.prompt.contains("only-for-project-A"))
        }
        let saved = try persistence.load()
        XCTAssertTrue(try XCTUnwrap(saved.teamWorkflows.first { $0.id == a }).discussion.isEmpty)
        let sent = try XCTUnwrap(saved.teamWorkflows.first { $0.id == b }).discussion
        XCTAssertEqual(sent.map(\.body), ["only-for-project-B", "First reply", "Second reply"])
        let remaining = try await select(0, task: "task-A")
        XCTAssertEqual(remaining.string, "only-for-project-A")

        // A window may still have undo actions. They must not transfer text to the new target.
        try type("matching", into: remaining)
        let matching = try await select(1, task: "task-B")
        try type("matching", into: matching)
        let original = try await select(0, task: "task-A")
        XCTAssertEqual(original.string, "matching")
        XCTAssertTrue(window.makeFirstResponder(original))
        // Do not invoke AppKit with a stale range on a broken build. Only B was edited
        // in that editor, so a reused editor must have ended its previous undo history.
        guard original !== matching || original.undoManager?.canUndo != true else {
            return XCTFail("The same editor kept an undo action across the project switch")
        }
        let undo = NSSelectorFromString("undo:")
        _ = original.tryToPerform(undo, with: NSMenuItem(title: "Undo", action: undo, keyEquivalent: "z"))
        XCTAssertEqual(original.string, "matching")
        original.insertText("!", replacementRange: NSRange(location: original.string.utf16.count, length: 0))
        XCTAssertEqual(original.string, "matching!")
        XCTAssertEqual(store[draft: targetB], "matching")
        XCTAssertEqual(store[draft: store.discussionTarget(for: a)], "matching!")
    }

    func testIdenticalDraftsClearOnlyTheAcceptedProjectAndNeverPersistWhileUnsent() async throws {
        let (model, persistence) = try await fixture()
        let store = model.legacyProjects
        let first = store.discussionTarget(for: a)
        let second = store.discussionTarget(for: b)
        let stateFile = persistence.root.appendingPathComponent("state.aesgcm")
        let before = try Data(contentsOf: stateFile)
        let text = "完全相同的文字"
        store[draft: first] = text
        store[draft: second] = text
        XCTAssertEqual(try Data(contentsOf: stateFile), before)
        store[draft: second] = ""
        XCTAssertEqual(store[draft: first], text)
        XCTAssertEqual(store[draft: second], "")
        store[draft: second] = text
        store.discussProject(first)
        XCTAssertTrue(store.projectBusy)
        XCTAssertEqual(store[draft: first], "")
        XCTAssertEqual(store[draft: second], text)
        // Busy until the main actor releases this turn. No second send is accepted.
        store.discussProject(second)
        XCTAssertEqual(store[draft: second], text)
        store[draft: first] = "next message"
        try await waitFor { !store.projectBusy }
        XCTAssertEqual(store[draft: first], "next message")
        XCTAssertEqual(store[draft: second], text)
        XCTAssertEqual(runner.requests.map(\.agent), [.claude, .codex])
        XCTAssertTrue(runner.requests.allSatisfy { $0.prompt.contains(text) && !$0.prompt.contains("next message") })
        let saved = try persistence.load()
        XCTAssertEqual(saved.teamWorkflows.first { $0.id == a }?.discussion.first?.body, text)
        XCTAssertTrue(try XCTUnwrap(saved.teamWorkflows.first { $0.id == b }).discussion.isEmpty)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(saved), as: UTF8.self).contains("next message"))
        let reopened = WorkbenchModel(store: persistence, startsBackgroundWork: false, runner: runner,
                                      quotaReader: FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        try await waitFor { reopened.lifecycle.host.isLoaded }
        XCTAssertEqual(reopened.archiveStore.storage, .saved)
        let fresh = reopened.legacyProjects
        XCTAssertEqual(fresh[draft: fresh.discussionTarget(for: a)], "")
        XCTAssertEqual(fresh[draft: fresh.discussionTarget(for: b)], "")
    }

    func testInvalidDraftAndFailedRestoreDoNotDiscardEitherProject() async throws {
        let (model, persistence) = try await fixture()
        let store = model.legacyProjects
        let first = store.discussionTarget(for: a)
        let second = store.discussionTarget(for: b)
        store[draft: second] = "keep this"
        for text in ["  \n", String(repeating: "草", count: 3_001)] {
            store[draft: first] = text
            store.discussProject(first)
            XCTAssertFalse(store.projectBusy)
            XCTAssertTrue(store[draft: first] == text)
            XCTAssertEqual(store[draft: second], "keep this")
        }
        store[draft: first] = "still editing"
        model.restore(from: persistence.root.appendingPathComponent("missing.airoombackup"))
        XCTAssertEqual(store.discussionTarget(for: a), first)
        XCTAssertEqual(store[draft: first], "still editing")
        XCTAssertEqual(store[draft: second], "keep this")
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertTrue(try persistence.load().teamWorkflows.allSatisfy { $0.discussion.isEmpty })
    }

    func testSuccessfulRestoreDropsDraftsAndRejectsLateEditsAndActionsForReusedIDs() async throws {
        let (model, persistence) = try await fixture()
        let store = model.legacyProjects
        let old = store.discussionTarget(for: a)
        let backup = try persistence.backup()
        store[draft: old] = "before restore"
        store[draft: store.discussionTarget(for: b)] = "another old draft"
        model.restore(from: backup)
        let current = store.discussionTarget(for: a)
        XCTAssertNotEqual(current, old)
        XCTAssertEqual(store[draft: current], "")
        XCTAssertEqual(store[draft: store.discussionTarget(for: b)], "")
        store[draft: current] = "after restore"
        XCTAssertEqual(store[draft: old], "")
        store[draft: old] = "late callback"
        XCTAssertEqual(store[draft: current], "after restore")
        store.discussProject(old)
        XCTAssertFalse(store.projectBusy)
        XCTAssertEqual(store[draft: current], "after restore")
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertTrue(try persistence.load().teamWorkflows.allSatisfy { $0.discussion.isEmpty })
    }

    func testWaitingForRestoreBlocksEditsAndMemoryOnlyKeepsDraftsWithoutSending() async throws {
        let (model, persistence) = try await fixture()
        let store = model.legacyProjects
        let first = store.discussionTarget(for: a)
        let second = store.discussionTarget(for: b)
        let backup = try persistence.backup()
        let file = persistence.root.appendingPathComponent("state.aesgcm")
        let damaged = Data("unreadable".utf8)
        store[draft: first] = "previous"
        try damaged.write(to: file)
        model.restore(from: backup)
        XCTAssertNotNil(model.lifecycle.host.unverifiedCopy)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        store[draft: first] = "blocked"
        store.discussProject(first)
        XCTAssertEqual(store[draft: first], "previous")
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        store[draft: second] = "memory only"
        store.discussProject(second)
        XCTAssertEqual(store[draft: second], "memory only")
        XCTAssertEqual(store[draft: first], "previous")
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertFalse(store.projectBusy)
        XCTAssertEqual(try Data(contentsOf: file), damaged)
    }
}
