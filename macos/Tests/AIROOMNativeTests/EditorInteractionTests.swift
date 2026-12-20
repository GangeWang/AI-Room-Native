import AppKit
import SwiftUI
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

@MainActor
final class EditorInteractionTests: XCTestCase {
    private let a = UUID()
    private let b = UUID()
    private let input = "字draft-123456789"
    private let runner = FakeCLIRunner([
        .claude: .init(result: .success(CLIRunResult(text: #"{"action":"speak","body":"reply"}"#))),
        .codex: .init(result: .success(CLIRunResult(text: "second reply")))
    ])

    private func fixture(second: String = "B") async throws -> (WorkbenchModel, LocalStateStore) {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("editors-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let disk = try LocalStateStore(root: root, protector: TestStateProtector())
        var meeting = LoungeState(style: .meeting)
        meeting.handRaise = false
        let rooms = [TeamRoom(title: "one", participants: [.claude], lounge: meeting),
                     TeamRoom(title: "two", participants: [.codex], lounge: meeting)]
        let projects = [ProjectRecord(id: a, title: "A", originalFolder: root.path, task: "task-A"),
                        ProjectRecord(id: b, title: "B", originalFolder: root.path, task: second)]
        let workflows = projects.map { TeamProjectWorkflow(id: $0.id, participants: [.claude, .codex]) }
        var saved = SavedState(rooms: rooms, projects: projects, teamWorkflows: workflows)
        for index in saved.members.indices {
            saved.members[index].persona = saved.members[index].agent == .claude ? "persona-A" : second
        }
        try disk.save(saved)
        let model = WorkbenchModel(store: disk, startsBackgroundWork: false, runner: runner,
                                   quotaReader: FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        try await wait { model.lifecycle.host.isLoaded }
        XCTAssertEqual(model.archiveStore.storage, .saved)
        return (model, disk)
    }

    private func wait(_ ready: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < end else {
                XCTFail("Editor did not reach the expected state", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func host<V: View>(_ view: V, _ model: WorkbenchModel) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1190, height: 940),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.workbenchEnvironment(model))
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private func children<T: NSView>(_ type: T.Type, in root: NSView?) -> [T] {
        guard let root else { return [] }
        if let match = root as? T { return [match] }
        return root.subviews.flatMap { children(type, in: $0) }
    }

    private func fields(_ window: NSWindow) -> [NSTextView] {
        children(NSTextView.self, in: window.contentView).filter { !$0.isFieldEditor && $0.isSelectable }
    }

    private func focus(_ window: NSWindow, _ value: String) async throws -> NSTextView {
        try await wait {
            window.contentView?.layoutSubtreeIfNeeded()
            return self.fields(window).contains { $0.isEditable && $0.string == value }
        }
        let editor = try XCTUnwrap(fields(window).first { $0.isEditable && $0.string == value })
        XCTAssertTrue(window.makeFirstResponder(editor))
        return editor
    }

    private func replace(_ editor: NSTextView, with value: String) {
        editor.selectAll(nil)
        editor.insertText(value, replacementRange: editor.selectedRange())
        XCTAssertEqual(editor.string, value)
    }

    private func mark(_ editor: NSTextView, _ value: String = "全形輸入１２３") {
        editor.selectAll(nil)
        editor.setMarkedText(value, selectedRange: NSRange(location: value.utf16.count, length: 0),
                             replacementRange: editor.selectedRange())
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(editor.string, value)
    }

    private func shortcut(_ window: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        _ = window.performKeyEquivalent(with: event)
    }

    private func clickDiscuss(_ editor: NSTextView) async throws {
        try await clickButton(below: editor) { NSPoint(x: $0.minX + 42, y: $0.minY - 30) }
    }

    // Drive the actual SwiftUI buttons in the row below this editor, in this window only.
    private func clickButton(below editor: NSTextView, at position: (NSRect) -> NSPoint) async throws {
        let window = try XCTUnwrap(editor.window)
        let scroll = try XCTUnwrap(editor.enclosingScrollView)
        window.contentView?.layoutSubtreeIfNeeded()
        let point = position(scroll.convert(scroll.bounds, to: nil))
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            let down = type == .leftMouseDown
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: down ? 0 : 1, clickCount: 1, pressure: down ? 1 : 0))
        }
        // AppKit controls can track the mouse synchronously during mouseDown.
        let down = try event(.leftMouseDown)
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
        window.sendEvent(down)
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
            if up.window === window { window.sendEvent(up) } else { NSApp.postEvent(up, atStart: true) }
        }
        try await Task.sleep(for: .milliseconds(100))
    }

    private func projectWindow(_ model: WorkbenchModel) -> NSWindow {
        let window = host(ProjectsView(store: model.legacyProjects), model)
        window.alphaValue = 0
        window.orderBack(nil)
        return window
    }

    private func selectB(_ window: NSWindow) async throws {
        let list = try XCTUnwrap(children(NSTableView.self, in: window.contentView).first)
        XCTAssertEqual(list.numberOfRows, 2)
        _ = window.makeFirstResponder(list)
        list.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        try await wait { list.selectedRow == 1 && !self.fields(window).contains { $0.string == "task-A" } }
    }

    private func assertReset(_ editor: NSTextView, _ expected: String,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(editor.string, expected, file: file, line: line)
        let history = try XCTUnwrap(editor.undoManager)
        // Calling AppKit with a stale range can abort XCTest on the old build.
        guard !history.canUndo && !history.canRedo else {
            return XCTFail("Previous edit still available after replacement", file: file, line: line)
        }
        _ = editor.tryToPerform(NSSelectorFromString("undo:"), with: nil)
        XCTAssertEqual(editor.string, expected, file: file, line: line)
    }

    private enum RoomAction { case send, newTopic, select, image }

    private func checkRoom(_ action: RoomAction) async throws {
        let (model, _) = try await fixture()
        let store = model.lounge
        if action == .image { store.selectRoom(try XCTUnwrap(store.loungeRooms.last?.id)) }
        let original = store.activeRoom?.id
        let window = host(RoomView(store: store), model)
        defer { window.close() }
        let editor = try await focus(window, "")
        replace(editor, with: input)
        try await wait { store.roomDraft == self.input }
        XCTAssertTrue(try XCTUnwrap(editor.undoManager).canUndo)
        switch action {
        case .send:
            try await Task.sleep(for: .milliseconds(80))
            try shortcut(window)
            try await wait { !store.roomRunning && self.runner.requests.count == 1 }
            XCTAssertEqual(store.roomEntries().first?.body, input)
        case .newTopic:
            store.createRoom(carryOver: false)
            XCTAssertNotEqual(store.activeRoom?.id, original)
        case .select:
            store.selectRoom(try XCTUnwrap(store.loungeRooms.last?.id))
            XCTAssertNotEqual(store.activeRoom?.id, original)
        case .image:
            XCTAssertTrue(store.canGenerateImage)
            store.generateImage(request: input, references: [])
            try await wait { !model.activity.anythingRunning && self.runner.requests.count == 1 }
        }
        try await wait { editor.string.isEmpty }
        XCTAssertTrue(window.firstResponder === editor)
        try assertReset(editor, "")
        XCTAssertEqual(store.roomDraft, "")
        XCTAssertEqual(runner.requests.count, action == .send || action == .image ? 1 : 0)
    }

    func testRoomSendClearsHistory() async throws { try await checkRoom(.send) }
    func testNewRoomClearsHistory() async throws { try await checkRoom(.newTopic) }
    func testSelectRoomClearsHistory() async throws { try await checkRoom(.select) }
    func testImageRequestClearsParentHistory() async throws { try await checkRoom(.image) }

    func testDiscussionButtonOnlySendsTheSelectedProjectAndClearsItsHistory() async throws {
        let (model, disk) = try await fixture()
        let store = model.legacyProjects
        let first = store.discussionTarget(for: a), second = store.discussionTarget(for: b)
        let window = projectWindow(model)
        defer { window.close() }
        let original = try await focus(window, "")
        replace(original, with: "only-for-project-A")
        try await wait { store[draft: first] == "only-for-project-A" }
        try await selectB(window)
        let editor = try await focus(window, "")
        try await clickDiscuss(editor)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(store[draft: first], "only-for-project-A")
        XCTAssertTrue(window.makeFirstResponder(editor))
        replace(editor, with: "only-for-project-B")
        try await wait { store[draft: second] == "only-for-project-B" }
        XCTAssertTrue(try XCTUnwrap(editor.undoManager).canUndo)
        try await Task.sleep(for: .milliseconds(100))
        try await clickDiscuss(editor)
        try await wait { !store.projectBusy && !self.runner.requests.isEmpty }
        XCTAssertEqual(runner.requests.map(\.agent), [.claude, .codex])
        for request in runner.requests {
            XCTAssertTrue(request.prompt.contains("only-for-project-B"))
            XCTAssertFalse(request.prompt.contains("only-for-project-A"))
        }
        XCTAssertEqual(store[draft: first], "only-for-project-A")
        XCTAssertEqual(store[draft: second], "")
        let saved = try disk.load().teamWorkflows
        XCTAssertTrue(try XCTUnwrap(saved.first { $0.id == a }).discussion.isEmpty)
        let entries = try XCTUnwrap(saved.first { $0.id == b }).discussion
        XCTAssertEqual(entries.first?.body, "only-for-project-B")
        XCTAssertEqual(entries.count, 3)
        try assertReset(editor, "")
    }

    func testSwitchingTasksDropsOutOfRangeUndo() async throws {
        let (model, _) = try await fixture()
        let window = projectWindow(model)
        defer { window.close() }
        let first = try await focus(window, "task-A")
        replace(first, with: input)
        try await wait { model.legacyProjects.projects.first?.task == self.input }
        XCTAssertTrue(try XCTUnwrap(first.undoManager).canUndo)
        try await selectB(window)
        let second = try await focus(window, "B")
        try assertReset(second, "B")
    }

    private enum PersonaAction { case change, reset, replace }

    private func checkPersona(_ action: PersonaAction) async throws {
        let (model, _) = try await fixture()
        let window = host(MembersView(), model)
        defer { window.close() }
        let first = try await focus(window, "persona-A")
        replace(first, with: input)
        try await wait { model.archiveStore.card(.claude)?.persona == self.input }
        XCTAssertTrue(try XCTUnwrap(first.undoManager).canUndo)
        switch action {
        case .change: model.focusedMember = .codex
        case .reset: model.resetMember(.claude)
        case .replace:
            var card = try XCTUnwrap(model.archiveStore.card(.claude))
            card.persona = "B"
            model.updateMember(card)
        }
        let expected = action == .reset ? "" : "B"
        let current = try await focus(window, expected)
        try assertReset(current, expected)
        XCTAssertEqual(model.archiveStore.card(action == .change ? .codex : .claude)?.persona, expected)
    }

    func testMemberSwitchDropsOutOfRangeUndo() async throws { try await checkPersona(.change) }
    func testMemberResetDropsOutOfRangeUndo() async throws { try await checkPersona(.reset) }
    func testPersonaReplacementDropsOutOfRangeUndo() async throws { try await checkPersona(.replace) }

    private func undoAndContinue(_ editor: NSTextView) {
        let action = NSSelectorFromString("undo:")
        _ = editor.tryToPerform(action, with: NSMenuItem(title: "Undo", action: action, keyEquivalent: "z"))
        XCTAssertEqual(editor.string, input)
        editor.insertText("!", replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
        XCTAssertEqual(editor.string, input + "!")
    }

    func testEqualTaskSwitchCannotWritePreviousTaskToNewProject() async throws {
        let (model, disk) = try await fixture(second: input)
        let window = projectWindow(model)
        defer { window.close() }
        let first = try await focus(window, "task-A")
        replace(first, with: input)
        try await wait { model.legacyProjects.projects.first?.task == self.input }
        try await selectB(window)
        try await Task.sleep(for: .milliseconds(120))
        let current = try await focus(window, input)
        undoAndContinue(current)
        try await Task.sleep(for: .milliseconds(100))
        let saved = try disk.load().projects
        XCTAssertEqual(saved.first { $0.id == a }?.task, input)
        XCTAssertEqual(saved.first { $0.id == b }?.task, input + "!")
    }

    func testEqualPersonaSwitchCannotWritePreviousPersonaToNewMember() async throws {
        let (model, disk) = try await fixture(second: input)
        let window = host(MembersView(), model)
        defer { window.close() }
        let first = try await focus(window, "persona-A")
        replace(first, with: input)
        try await wait { model.archiveStore.card(.claude)?.persona == self.input }
        model.focusedMember = .codex
        try await wait { model.focusedMember == nil }
        try await Task.sleep(for: .milliseconds(120))
        let current = try await focus(window, input)
        undoAndContinue(current)
        try await Task.sleep(for: .milliseconds(100))
        let saved = try disk.load().members
        XCTAssertEqual(saved.first { $0.agent == .claude }?.persona, input)
        XCTAssertEqual(saved.first { $0.agent == .codex }?.persona, input + "!")
    }

    func testRoomComposingBlocksImmediateAndRenderedShortcutsUntilCommit() async throws {
        let (model, disk) = try await fixture()
        let store = model.lounge
        store.roomDraft = "previous-draft"
        let window = host(RoomView(store: store), model)
        defer { window.close() }
        let view = try await focus(window, "previous-draft")
        mark(view)
        try shortcut(window)
        try await Task.sleep(for: .milliseconds(100))
        try shortcut(window)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertTrue(store.roomEntries().isEmpty)
        guard view.hasMarkedText() else { return XCTFail("Shortcut ended composition") }
        view.insertText("已選字", replacementRange: view.markedRange())
        try await Task.sleep(for: .milliseconds(100))
        try shortcut(window)
        try await wait { !store.roomRunning && !self.runner.requests.isEmpty }
        XCTAssertEqual(runner.requests.count, 1)
        let request = try XCTUnwrap(runner.requests.first)
        XCTAssertTrue(request.prompt.contains("已選字"))
        XCTAssertFalse(request.prompt.contains("previous-draft"))
        let room = try XCTUnwrap(try disk.load().rooms.first { $0.id == store.activeRoom?.id })
        XCTAssertEqual(room.entries.filter { $0.speaker == .user }.map(\.body), ["已選字"])
    }

    func testDiscussionButtonCannotSendMarkedTextAndSendsOnlyTheCommit() async throws {
        let (model, disk) = try await fixture()
        let store = model.legacyProjects
        let target = store.discussionTarget(for: a)
        store[draft: target] = "previous-draft"
        let window = projectWindow(model)
        defer { window.close() }
        let editor = try await focus(window, "previous-draft")
        mark(editor)
        try await Task.sleep(for: .milliseconds(100))
        try await clickDiscuss(editor)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertTrue(try XCTUnwrap(store.workflow(for: a)).discussion.isEmpty)
        guard editor.hasMarkedText() else { return XCTFail("Discussion ended composition") }
        editor.insertText("已選字", replacementRange: editor.markedRange())
        try await Task.sleep(for: .milliseconds(100))
        try await clickDiscuss(editor)
        try await wait { !store.projectBusy && !self.runner.requests.isEmpty }
        XCTAssertEqual(runner.requests.count, 2)
        for request in runner.requests {
            XCTAssertTrue(request.prompt.contains("已選字"))
            XCTAssertFalse(request.prompt.contains("previous-draft"))
        }
        let discussion = try XCTUnwrap(try disk.load().teamWorkflows.first { $0.id == a }).discussion
        XCTAssertEqual(discussion.filter { $0.speaker == .user }.map(\.body), ["已選字"])
    }

    func testCancellingMarkedReplacementsCannotSendEitherOldDraft() async throws {
        let (model, _) = try await fixture()
        let lounge = model.lounge
        let store = model.legacyProjects
        let target = store.discussionTarget(for: a)
        lounge.roomDraft = "old room"
        store[draft: target] = "old project"
        let room = host(RoomView(store: lounge), model)
        let project = projectWindow(model)
        defer { room.close(); project.close() }
        let field = try await focus(room, "old room")
        let discussion = try await focus(project, "old project")
        for editor in [field, discussion] {
            mark(editor)
            editor.insertText("", replacementRange: editor.markedRange())
            XCTAssertFalse(editor.hasMarkedText())
            XCTAssertEqual(editor.string, "")
        }
        try await Task.sleep(for: .milliseconds(100))
        try shortcut(room)
        try await clickDiscuss(discussion)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(lounge.roomDraft, "")
        XCTAssertEqual(store[draft: target], "")
        replace(discussion, with: "new project")
        try await Task.sleep(for: .milliseconds(100))
        try await clickDiscuss(discussion)
        try await wait { !store.projectBusy && self.runner.requests.count == 2 }
        XCTAssertEqual(store.workflow(for: a)?.discussion.first?.body, "new project")
    }

    func testDiscussionEditorTracksStorageAvailabilityAndRetainsDraft() async throws {
        let (model, disk) = try await fixture()
        let store = model.legacyProjects
        let target = store.discussionTarget(for: a)
        let backup = try disk.backup()
        let file = disk.root.appendingPathComponent("state.aesgcm")
        let damaged = Data("unreadable".utf8)
        let window = projectWindow(model)
        defer { window.close() }
        let editor = try await focus(window, "")
        replace(editor, with: "original")
        try await wait { store[draft: target] == "original" }
        try damaged.write(to: file)
        model.restore(from: backup)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        try await Task.sleep(for: .milliseconds(140))
        XCTAssertFalse(editor.isEditable)
        XCTAssertEqual(editor.string, "original")
        try await clickDiscuss(editor)
        XCTAssertEqual(store[draft: target], "original")
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        try await wait { editor.isEditable }
        XCTAssertTrue(window.makeFirstResponder(editor))
        replace(editor, with: "memory")
        try await wait { store[draft: target] == "memory" }
        try await clickDiscuss(editor)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(store[draft: target], "memory")
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        model.restore(from: backup)
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .saved)
        let fresh = try await focus(window, "")
        replace(fresh, with: "restored")
        try await Task.sleep(for: .milliseconds(100))
        try await clickDiscuss(fresh)
        try await wait { !store.projectBusy && self.runner.requests.count == 2 }
        XCTAssertEqual(store.workflow(for: a)?.discussion.first?.body, "restored")
    }

    func testUncommittedTaskAndPersonaStayOutOfStorageDuringRedraws() async throws {
        let (model, disk) = try await fixture()
        let project = projectWindow(model)
        let members = host(MembersView(), model)
        defer { project.close(); members.close() }
        let task = try await focus(project, "task-A")
        let persona = try await focus(members, "persona-A")
        mark(task)
        mark(persona)
        var card = try XCTUnwrap(model.archiveStore.card(.claude))
        card.motto = "unrelated change"
        model.updateMember(card)
        try await Task.sleep(for: .milliseconds(120))
        let before = try disk.load()
        XCTAssertEqual(before.projects.first { $0.id == a }?.task, "task-A")
        XCTAssertEqual(before.members.first { $0.agent == .claude }?.persona, "persona-A")
        guard task.hasMarkedText(), persona.hasMarkedText() else { return XCTFail("Lost composition") }
        task.insertText("confirmed task", replacementRange: task.markedRange())
        persona.insertText("confirmed persona", replacementRange: persona.markedRange())
        try await Task.sleep(for: .milliseconds(100))
        let after = try disk.load()
        XCTAssertEqual(after.projects.first { $0.id == a }?.task, "confirmed task")
        XCTAssertEqual(after.members.first { $0.agent == .claude }?.persona, "confirmed persona")
        XCTAssertEqual(after.members.first { $0.agent == .claude }?.motto, "unrelated change")
    }

    func testRestoreWithIdenticalRecordsResetsActiveEditors() async throws {
        let (model, disk) = try await fixture()
        let project = projectWindow(model)
        let members = host(MembersView(), model)
        defer { project.close(); members.close() }
        let task = try await focus(project, "task-A")
        let persona = try await focus(members, "persona-A")
        replace(task, with: input)
        replace(persona, with: input)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(try XCTUnwrap(task.undoManager).canUndo)
        XCTAssertTrue(try XCTUnwrap(persona.undoManager).canUndo)
        let backup = try disk.backup()
        model.restore(from: backup)
        try await Task.sleep(for: .milliseconds(140))
        try assertReset(task, input)
        try assertReset(persona, input)
        XCTAssertEqual(try disk.load().projects.first { $0.id == a }?.task, input)
        XCTAssertEqual(try disk.load().members.first { $0.agent == .claude }?.persona, input)
    }

    func testRoomSwitchDropsRedoEvenIfBothDraftsAreEmpty() async throws {
        let (model, _) = try await fixture()
        let store = model.lounge
        let window = host(RoomView(store: store), model)
        defer { window.close() }
        let field = try await focus(window, "")
        replace(field, with: input)
        let history = try XCTUnwrap(field.undoManager)
        history.undo()
        XCTAssertTrue(history.canRedo)
        XCTAssertEqual(store.roomDraft, "")
        let previous = store.activeRoom?.id
        store.selectRoom(try XCTUnwrap(store.loungeRooms.last?.id))
        XCTAssertNotEqual(store.activeRoom?.id, previous)
        try await Task.sleep(for: .milliseconds(120))
        try assertReset(field, "")
        XCTAssertTrue(window.firstResponder === field)
    }

    func testRefusedRoomSendKeepsTheDraftAndUndo() async throws {
        let (model, _) = try await fixture()
        let lounge = model.lounge
        let window = host(RoomView(store: lounge), model)
        defer { window.close() }
        let editor = try await focus(window, "")
        let tooLong = String(repeating: "字", count: 8_001)
        replace(editor, with: tooLong)
        try await Task.sleep(for: .milliseconds(100))
        try shortcut(window)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(lounge.roomDraft == tooLong)
        XCTAssertTrue(editor.string == tooLong)
        XCTAssertTrue(runner.requests.isEmpty)
        let undo = try XCTUnwrap(editor.undoManager)
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(lounge.roomDraft, "")
    }

    func testRoomAnswerPrefixEndsCompositionWithoutLeavingSendLocked() async throws {
        // Typing again would clear a stale composition flag and hide a blocked shortcut.
        try await checkAnswerFromComposition(continuation: "")
    }

    private func checkAnswerFromComposition(continuation: String) async throws {
        let (model, _) = try await fixture()
        let lounge = model.lounge
        let window = host(RoomView(store: lounge), model)
        defer { window.close() }
        let field = try await focus(window, "")
        mark(field, "answer")
        try await Task.sleep(for: .milliseconds(100))
        lounge.answerQuestion(LoungeQuestion(from: .claude, text: "fixture", entryID: UUID()))
        try await wait { field.string.hasPrefix("@") }
        XCTAssertTrue(field.string.hasSuffix("answer"))
        XCTAssertFalse(field.hasMarkedText())
        XCTAssertTrue(window.firstResponder === field)
        XCTAssertEqual(field.selectedRange(), NSRange(location: field.string.utf16.count, length: 0))
        let expected = field.string + continuation
        if !continuation.isEmpty {
            field.insertText(continuation, replacementRange: field.selectedRange())
        }
        XCTAssertEqual(lounge.roomDraft, expected)
        try await Task.sleep(for: .milliseconds(90))
        try shortcut(window)
        try await wait { !self.runner.requests.isEmpty && !lounge.roomRunning }
        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertEqual(lounge.roomEntries().first?.body, expected)
    }

    func testSameIDRestoreRejectsUpdatesFromThePreviousNativeViewsBeforeRedraw() async throws {
        let (model, disk) = try await fixture()
        let backup = try disk.backup()
        let project = projectWindow(model)
        let members = host(MembersView(), model)
        defer { project.close(); members.close() }
        let task = try await focus(project, "task-A")
        let persona = try await focus(members, "persona-A")
        replace(task, with: "edited task")
        replace(persona, with: "edited persona")
        model.restore(from: backup)
        // Simulate the last input callbacks from the editors still attached to the old archive.
        replace(task, with: "late task")
        replace(persona, with: "late persona")
        try await Task.sleep(for: .milliseconds(160))
        let restored = try disk.load()
        XCTAssertEqual(restored.projects.first { $0.id == a }?.task, "task-A")
        XCTAssertEqual(restored.members.first { $0.agent == .claude }?.persona, "persona-A")
        XCTAssertEqual(task.string, "task-A")
        XCTAssertEqual(persona.string, "persona-A")
    }

    func testResetOfAlreadyEmptyPersonaRemovesItsRedo() async throws {
        let (model, disk) = try await fixture()
        model.resetMember(.claude)
        let window = host(MembersView(), model)
        defer { window.close() }
        let editor = try await focus(window, "")
        replace(editor, with: "temporary")
        let history = try XCTUnwrap(editor.undoManager)
        history.undo()
        XCTAssertTrue(history.canRedo)
        XCTAssertEqual(editor.string, "")
        model.resetMember(.claude)
        try await Task.sleep(for: .milliseconds(140))
        try assertReset(editor, "")
        XCTAssertEqual(try disk.load().members.first { $0.agent == .claude }?.persona, "")
    }

    func testNewCompositionInSameTurnAsTaskEditSurvivesRefresh() async throws {
        let (model, disk) = try await fixture()
        let window = projectWindow(model)
        defer { window.close() }
        let field = try await focus(window, "task-A")
        replace(field, with: "committed")
        mark(field, "新字")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(field.string, "新字")
        XCTAssertTrue(field.hasMarkedText())
        XCTAssertEqual(try disk.load().projects.first { $0.id == a }?.task, "committed")
        guard field.hasMarkedText() else { return }
        field.unmarkText()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(try disk.load().projects.first { $0.id == a }?.task, "新字")
    }

    func testRoomWithIdenticalMarkedReplacementRequiresConfirmation() async throws {
        let (model, _) = try await fixture()
        let store = model.lounge
        store.roomDraft = "same"
        let window = host(RoomView(store: store), model)
        defer { window.close() }
        let field = try await focus(window, "same")
        mark(field, "same")
        try shortcut(window)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertTrue(field.hasMarkedText())
        field.unmarkText()
        try await Task.sleep(for: .milliseconds(100))
        try shortcut(window)
        try await wait { !store.roomRunning && !self.runner.requests.isEmpty }
        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertEqual(store.roomEntries().first?.body, "same")
    }

    func testRefusedDiscussionKeepsUndoAndTheOtherProjectsDraft() async throws {
        let (model, _) = try await fixture()
        let store = model.legacyProjects
        let first = store.discussionTarget(for: a), second = store.discussionTarget(for: b)
        store[draft: first] = "start"
        store[draft: second] = "keep"
        let window = projectWindow(model)
        defer { window.close() }
        let editor = try await focus(window, "start")
        replace(editor, with: "   ")
        try await Task.sleep(for: .milliseconds(90))
        try await clickDiscuss(editor)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(store[draft: first], "   ")
        let history = try XCTUnwrap(editor.undoManager)
        XCTAssertTrue(history.canUndo)
        history.undo()
        XCTAssertEqual(store[draft: first], "start")
        XCTAssertEqual(store[draft: second], "keep")
    }

    func testAcceptedDiscussionRefilledBeforeRedrawHasNoOldHistory() async throws {
        let (model, _) = try await fixture()
        let store = model.legacyProjects
        let target = store.discussionTarget(for: a)
        let window = projectWindow(model)
        defer { window.close() }
        let editor = try await focus(window, "")
        replace(editor, with: input)
        try await wait { store[draft: target] == self.input }
        XCTAssertTrue(try XCTUnwrap(editor.undoManager).canUndo)
        store.discussProject(target)
        XCTAssertEqual(store[draft: target], "")
        store[draft: target] = input
        try await wait { !store.projectBusy && self.runner.requests.count == 2 }
        try await Task.sleep(for: .milliseconds(100))
        try assertReset(editor, input)
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(store[draft: target], input)
    }

    private func checkAnswerContinuation(_ draft: String) async throws {
        let (model, _) = try await fixture()
        let lounge = model.lounge
        let name = try XCTUnwrap(model.archiveStore.card(.claude)?.name)
        lounge.roomDraft = draft
        let window = host(RoomView(store: lounge), model)
        defer { window.close() }
        let field = try await focus(window, draft)
        lounge.answerQuestion(LoungeQuestion(from: .claude, text: "fixture", entryID: UUID()))
        let expected = "@\(name) " + draft
        try await wait { field.string == expected }
        XCTAssertTrue(window.firstResponder === field)
        XCTAssertEqual(field.selectedRange(), NSRange(location: expected.utf16.count, length: 0))
        field.insertText("好", replacementRange: field.selectedRange())
        XCTAssertEqual(field.string, expected + "好")
        XCTAssertEqual(lounge.roomDraft, expected + "好")
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testRoomAnswerTypesAfterMentionInEmptyDraft() async throws {
        try await checkAnswerContinuation("")
    }

    func testRoomAnswerTypesAfterMentionAndExistingDraft() async throws {
        try await checkAnswerContinuation("abc")
    }

    func testRoomAnswerUsesUTF16AfterMultilineDraft() async throws {
        try await checkAnswerContinuation("第一行\n🫖")
    }

    func testRoomAnswerWithoutPrefixChangePreservesSelection() async throws {
        let (model, _) = try await fixture()
        let lounge = model.lounge
        lounge.roomDraft = "@Claude Code abc"
        let window = host(RoomView(store: lounge), model)
        defer { window.close() }
        let field = try await focus(window, lounge.roomDraft)
        let selection = NSRange(location: field.string.utf16.count - 3, length: 3)
        field.setSelectedRange(selection)
        lounge.answerQuestion(LoungeQuestion(from: .claude, text: "fixture", entryID: UUID()))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(field.selectedRange(), selection)
        field.insertText("好", replacementRange: field.selectedRange())
        XCTAssertEqual(lounge.roomDraft, "@Claude Code 好")
    }

    func testRoomDrawButtonWaitsForTheConfirmedDraft() async throws {
        let (model, _) = try await fixture()
        let lounge = model.lounge
        lounge.selectRoom(try XCTUnwrap(lounge.loungeRooms.last?.id))
        XCTAssertTrue(lounge.canGenerateImage)
        lounge.roomDraft = "old request"
        let window = host(RoomView(store: lounge), model)
        window.alphaValue = 0
        window.animationBehavior = .none
        window.orderBack(nil)
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.close()
        }
        let editor = try await focus(window, "old request")
        func clickDraw() async throws {
            // Draw is immediately to the left of Send.
            try await clickButton(below: editor) { NSPoint(x: $0.maxX - 118, y: $0.minY - 34) }
        }
        mark(editor)
        try await Task.sleep(for: .milliseconds(100))
        try await clickDraw()
        guard window.attachedSheet == nil else { return XCTFail("Draw opened during composition") }
        guard editor.hasMarkedText() else { return XCTFail("Draw interrupted composition") }
        XCTAssertTrue(runner.requests.isEmpty)

        editor.insertText("已選字", replacementRange: editor.markedRange())
        try await wait { lounge.roomDraft == "已選字" }
        try await Task.sleep(for: .milliseconds(100))
        try await clickDraw()
        try await wait { window.attachedSheet != nil }
        let sheet = try XCTUnwrap(window.attachedSheet)
        sheet.alphaValue = 0
        try await wait { self.fields(sheet).contains { $0.isEditable && $0.string == "已選字" } }
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testRevertingTaskReplacementDoesNotReviveDiscardedComposition() async throws {
        let (model, disk) = try await fixture()
        let store = model.legacyProjects
        let window = projectWindow(model)
        defer { window.close() }
        let field = try await focus(window, "task-A")
        mark(field)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(field.hasMarkedText())
        XCTAssertEqual(try disk.load().projects.first?.task, "task-A")
        store.updateProjectTask(id: a, task: "external change")
        try await wait { field.string == "external change" }
        XCTAssertFalse(field.hasMarkedText())

        // Returning to the original value must not bring the old candidate back.
        store.updateProjectTask(id: a, task: "task-A")
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(field.string, "task-A")
        XCTAssertFalse(field.hasMarkedText())
        field.insertText("!", replacementRange: NSRange(location: field.string.utf16.count, length: 0))
        XCTAssertEqual(try disk.load().projects.first?.task, "task-A!")
    }

    func testProjectTaskEditorTracksStorageAvailability() async throws {
        let (model, disk) = try await fixture()
        let backup = try disk.backup()
        let file = disk.root.appendingPathComponent("state.aesgcm")
        let damaged = Data("unreadable".utf8)
        let window = projectWindow(model)
        defer { window.close() }
        let field = try await focus(window, "task-A")
        try damaged.write(to: file)
        model.restore(from: backup)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        try await Task.sleep(for: .milliseconds(140))
        XCTAssertFalse(field.isEditable)
        XCTAssertEqual(field.string, "task-A")
        model.legacyProjects.updateProjectTask(id: a, task: "blocked")
        guard model.legacyProjects.projects.first?.task == "task-A" else {
            return XCTFail("Task changed while storage was unavailable")
        }
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        let memory = try await focus(window, "task-A")
        replace(memory, with: "memory only")
        try await wait { model.legacyProjects.projects.first?.task == "memory only" }
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        model.restore(from: backup)
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .saved)
        let restored = try await focus(window, "task-A")
        replace(restored, with: "saved task")
        try await wait { model.legacyProjects.projects.first?.task == "saved task" }
        XCTAssertEqual(try disk.load().projects.first?.task, "saved task")
    }

    func testRoomAnswerContinuesAfterMarkedTextBeforeSending() async throws {
        try await checkAnswerFromComposition(continuation: "好")
    }
}
