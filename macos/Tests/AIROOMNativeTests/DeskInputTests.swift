import AppKit
import SwiftUI
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

final class DeskInputTests: XCTestCase {
    @MainActor
    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("desk-input-\(UUID())")
        let runner = FakeCLIRunner([.codex: .init(result: .success(CLIRunResult(text: "fixture reply")))])
        let persistence: LocalStateStore
        let model: WorkbenchModel
        var desk: DeskStore { model.desk }
        var value: String { desk.chatDrafts[.codex] ?? "" }

        init(unreadable: Bool = false) throws {
            persistence = try LocalStateStore(root: root, protector: TestStateProtector())
            try persistence.save(SavedState(conversations: [
                Conversation(agent: .codex, messages: [ChatMessage(role: .assistant, body: "first")], draft: "ａａ２２ｂｂ３３ｃｃ４４ｄｄ５５"),
                Conversation(agent: .claude, draft: "unrelated")
            ]))
            if unreadable { try Data("damaged".utf8).write(to: root.appendingPathComponent("state.aesgcm")) }
            model = WorkbenchModel(store: persistence, startsBackgroundWork: false, runner: runner)
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }

    @MainActor
    private func waitFor(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    private func mount(_ fixture: Fixture, focus: Bool = true) async throws -> NSWindow {
        _ = NSApplication.shared
        try await waitFor { fixture.model.lifecycle.host.isLoaded }
        let view = ChatView(agent: .codex, store: fixture.desk, memberLife: fixture.model.memberLife)
            .workbenchEnvironment(fixture.model)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 970, height: 710),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await waitFor { self.editor(in: host, includeDisabled: !focus) != nil }
        if focus {
            let editor = try XCTUnwrap(editor(in: host))
            XCTAssertTrue(window.makeFirstResponder(editor))
        }
        return window
    }

    @MainActor
    private func editor(in root: NSView?, includeDisabled: Bool = false) -> NSTextView? {
        if let view = root as? NSTextView, !view.isFieldEditor, includeDisabled || view.isEditable { return view }
        for child in root?.subviews ?? [] {
            if let view = editor(in: child, includeDisabled: includeDisabled) { return view }
        }
        return nil
    }

    @MainActor
    private func mark(_ value: String, in view: NSTextView) {
        view.selectAll(nil)
        view.setMarkedText(value, selectedRange: NSRange(location: value.utf16.count, length: 0),
                           replacementRange: view.selectedRange())
        XCTAssertTrue(view.hasMarkedText())
        XCTAssertEqual(view.string, value)
    }

    @MainActor
    private func sendShortcut(in window: NSWindow) throws -> Bool {
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                characters: "\r", charactersIgnoringModifiers: "\r",
                                                isARepeat: false, keyCode: 36))
        return window.performKeyEquivalent(with: key)
    }

    @MainActor
    func testVisibleCompositionReplacesPreviousDraft() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let editor = try XCTUnwrap(editor(in: window.contentView))
        XCTAssertEqual(editor.string, "ａａ２２ｂｂ３３ｃｃ４４ｄｄ５５")
        mark("ｒｅｄ１１２２", in: editor)
        XCTAssertEqual(fixture.value, "ｒｅｄ１１２２")
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(editor.string, fixture.value)
        _ = try sendShortcut(in: window)
        XCTAssertTrue(fixture.runner.requests.isEmpty)
        XCTAssertEqual(fixture.value, "ｒｅｄ１１２２")
        editor.unmarkText()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(try sendShortcut(in: window))
        try await waitFor { !fixture.runner.requests.isEmpty && !fixture.desk.isBusy(.codex) }
        XCTAssertEqual(fixture.runner.requests.count, 1)
        let request = try XCTUnwrap(fixture.runner.requests.first)
        XCTAssertTrue(request.prompt.contains("ｒｅｄ１１２２"))
        XCTAssertFalse(request.prompt.contains("ａａ２２ｂｂ３３ｃｃ４４ｄｄ５５"))
        XCTAssertEqual(fixture.desk.messages(for: .codex).last { $0.role == .user }?.body, "ｒｅｄ１１２２")
        XCTAssertEqual(fixture.desk.chatDrafts[.claude], "unrelated")
        try await waitFor { editor.string.isEmpty }
    }

    @MainActor
    func testCommittedCandidateAndPlainTypingReachTheRunner() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let view = try XCTUnwrap(editor(in: window.contentView))
        mark("ㄓㄨ", in: view)
        view.insertText("中文", replacementRange: view.markedRange())
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(fixture.value, "中文")
        let line = "\nascii316"
        view.insertText(line, replacementRange: NSRange(location: view.string.utf16.count, length: 0))
        XCTAssertEqual(fixture.value, "中文" + line)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(try sendShortcut(in: window))
        try await waitFor { !fixture.runner.requests.isEmpty && !fixture.desk.isBusy(.codex) }
        let request = try XCTUnwrap(fixture.runner.requests.first)
        XCTAssertTrue(request.prompt.contains("中文" + line))
        XCTAssertFalse(request.prompt.contains("ㄓㄨ"))
        XCTAssertEqual(fixture.desk.messages(for: .codex).last { $0.role == .user }?.body, "中文" + line)
    }

    @MainActor
    func testCancellingMarkedTextCannotSubmitOldCharacters() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let view = try XCTUnwrap(editor(in: window.contentView))
        mark("取消", in: view)
        view.insertText("", replacementRange: view.markedRange())
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(view.string, "")
        XCTAssertEqual(fixture.value, "")
        try await Task.sleep(for: .milliseconds(60))
        _ = try sendShortcut(in: window)
        XCTAssertEqual(fixture.desk.messages(for: .codex).count, 1)
        XCTAssertTrue(fixture.runner.requests.isEmpty)
        view.insertText("plain", replacementRange: view.selectedRange())
        XCTAssertEqual(fixture.value, "plain")
    }

    @MainActor
    func testSwitchingTopicsDuringCompositionKeepsEachTextAndAttachment() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let first = try XCTUnwrap(fixture.desk.activeTopic(for: .codex)?.id)
        let attachment = fixture.root.appendingPathComponent("fixture.txt")
        try Data("fixture".utf8).write(to: attachment)
        fixture.desk.addAttachments([attachment], to: .codex)
        let file = try XCTUnwrap(fixture.desk.chatAttachments[.codex]?.first)
        let original = try XCTUnwrap(editor(in: window.contentView))
        mark("ｒｅｄ１１２２", in: original)
        fixture.desk.newTopic(for: .codex)
        let second = try XCTUnwrap(fixture.desk.activeTopic(for: .codex)?.id)
        XCTAssertNotEqual(first, second)
        // A previous edit can finish before SwiftUI applies the new target.
        original.insertText("late", replacementRange: original.markedRange())
        XCTAssertEqual(fixture.value, "")
        XCTAssertEqual(fixture.desk.chatAttachments[.codex], [])
        try await waitFor { self.editor(in: window.contentView)?.string == "" }
        let next = try XCTUnwrap(editor(in: window.contentView))
        next.insertText("second", replacementRange: next.selectedRange())
        XCTAssertEqual(fixture.value, "second")
        fixture.desk.openTopic(first)
        try await waitFor { self.editor(in: window.contentView)?.string == "ｒｅｄ１１２２" }
        XCTAssertEqual(fixture.desk.chatAttachments[.codex], [file])
        XCTAssertEqual(fixture.desk.chatDrafts[.claude], "unrelated")
        let stored = try fixture.persistence.load().conversations
        XCTAssertEqual(stored.first { $0.id == first }?.draft, "ｒｅｄ１１２２")
        XCTAssertEqual(stored.first { $0.id == second }?.draft, "second")
        XCTAssertTrue(fixture.runner.requests.isEmpty)
    }

    @MainActor
    func testRecreatingDeskAndRelaunchingKeepsTheVisibleReplacement() async throws {
        let fixture = try Fixture()
        let first = try await mount(fixture)
        let view = try XCTUnwrap(editor(in: first.contentView))
        mark("ｒｅｄ１１２２", in: view)
        first.contentView = nil
        first.close()
        let second = try await mount(fixture)
        defer { second.close() }
        XCTAssertEqual(editor(in: second.contentView)?.string, "ｒｅｄ１１２２")
        try await waitFor { fixture.desk.activeTopic(for: .codex)?.draft == "ｒｅｄ１１２２" }
        let reopened = WorkbenchModel(store: fixture.persistence, startsBackgroundWork: false, runner: fixture.runner)
        try await waitFor { reopened.lifecycle.host.isLoaded }
        XCTAssertEqual(reopened.desk.chatDrafts[.codex], "ｒｅｄ１１２２")
        XCTAssertEqual(reopened.desk.chatDrafts[.claude], "unrelated")
        XCTAssertTrue(fixture.runner.requests.isEmpty)
    }

    @MainActor
    func testUnreadableLaunchDisablesTheDeskEditorEvenWithoutARestoreSheet() async throws {
        let fixture = try Fixture(unreadable: true)
        let window = try await mount(fixture, focus: false)
        defer { window.close() }
        XCTAssertEqual(fixture.model.archiveStore.storage, .unavailable)
        XCTAssertNil(fixture.model.lifecycle.host.unverifiedCopy)
        let field = try XCTUnwrap(editor(in: window.contentView, includeDisabled: true))
        XCTAssertFalse(field.isEditable)
        XCTAssertNil(editor(in: window.contentView))
        XCTAssertTrue(fixture.runner.requests.isEmpty)
    }

    @MainActor
    func testSuspensionRejectsPendingEditsAndMemoryOnlyNeverWrites() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let view = try XCTUnwrap(editor(in: window.contentView))
        let backup = try fixture.persistence.backup()
        let main = fixture.root.appendingPathComponent("state.aesgcm")
        let broken = Data("unreadable".utf8)
        try broken.write(to: main)
        let original = fixture.value
        fixture.model.restore(from: backup)
        XCTAssertNotNil(fixture.model.lifecycle.host.unverifiedCopy)
        mark("pending", in: view)
        XCTAssertEqual(fixture.value, original)
        view.unmarkText()
        try await waitFor { !view.isEditable && view.string == original }
        fixture.model.cancelUnverifiedRestore()
        XCTAssertEqual(fixture.model.archiveStore.storage, .memoryOnly)
        try await waitFor { view.isEditable }
        mark("memory", in: view)
        view.unmarkText()
        XCTAssertEqual(fixture.value, "memory")
        try await Task.sleep(for: .milliseconds(910))
        XCTAssertEqual(try Data(contentsOf: main), broken)
        _ = try sendShortcut(in: window)
        XCTAssertTrue(fixture.runner.requests.isEmpty)
        XCTAssertEqual(fixture.value, "memory")
        fixture.model.restore(from: backup)
        try await waitFor { !view.isEditable }
        fixture.model.confirmUnverifiedRestore()
        XCTAssertEqual(fixture.model.archiveStore.storage, .saved)
        try await waitFor { view.isEditable && view.string == original }
        XCTAssertTrue(fixture.runner.requests.isEmpty)
    }

    @MainActor
    func testOverlongVisibleInputIsNotTruncatedIntoASendableMessage() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let view = try XCTUnwrap(editor(in: window.contentView))
        let limit = String(repeating: "龍", count: 30_000)
        mark(limit + "茶", in: view)
        view.unmarkText()
        try await waitFor { fixture.desk.activeTopic(for: .codex)?.draft == limit }
        XCTAssertEqual(view.string, limit + "茶")
        XCTAssertTrue(try sendShortcut(in: window))
        XCTAssertTrue(fixture.runner.requests.isEmpty)
        XCTAssertEqual(fixture.value, limit + "茶")
        XCTAssertEqual(fixture.desk.messages(for: .codex).count, 1)
        view.insertText("", replacementRange: NSRange(location: limit.utf16.count, length: 1))
        XCTAssertEqual(fixture.value, limit)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(try sendShortcut(in: window))
        try await waitFor { !fixture.runner.requests.isEmpty }
        XCTAssertEqual(fixture.desk.messages(for: .codex).last { $0.role == .user }?.body, limit)
    }

    @MainActor
    func testRestoringSameTopicDuringCompositionResetsTheInputMethod() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let topic = fixture.desk.activeTopic(for: .codex)?.id
        let backup = try fixture.persistence.backup()
        let view = try XCTUnwrap(editor(in: window.contentView))
        mark("pending", in: view)
        try await Task.sleep(for: .milliseconds(80))
        fixture.model.restore(from: backup)
        XCTAssertEqual(fixture.desk.activeTopic(for: .codex)?.id, topic)
        try await waitFor { self.editor(in: window.contentView)?.string == "ａａ２２ｂｂ３３ｃｃ４４ｄｄ５５" }
        let restored = try XCTUnwrap(editor(in: window.contentView))
        XCTAssertFalse(restored.hasMarkedText())
        XCTAssertTrue(try sendShortcut(in: window))
        try await waitFor { !fixture.runner.requests.isEmpty }
        let request = try XCTUnwrap(fixture.runner.requests.first)
        XCTAssertTrue(request.prompt.contains("ａａ２２ｂｂ３３ｃｃ４４ｄｄ５５"))
        XCTAssertFalse(request.prompt.contains("pending"))
    }

    @MainActor
    func testEmptyMarkedReplacementCanStillSendOnlyTheAttachment() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let item = fixture.root.appendingPathComponent("message.txt")
        try Data("body from file".utf8).write(to: item)
        fixture.desk.addAttachments([item], to: .codex)
        let view = try XCTUnwrap(editor(in: window.contentView))
        mark("cancelled", in: view)
        view.insertText("", replacementRange: view.markedRange())
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(try sendShortcut(in: window))
        try await waitFor { !fixture.runner.requests.isEmpty }
        let request = try XCTUnwrap(fixture.runner.requests.first)
        XCTAssertTrue(request.prompt.contains("body from file"))
        XCTAssertFalse(request.prompt.contains("cancelled"))
        XCTAssertFalse(request.prompt.contains("ａａ２２ｂｂ３３ｃｃ４４ｄｄ５５"))
        XCTAssertEqual(fixture.desk.messages(for: .codex).last { $0.role == .user }?.attachments.count, 1)
    }

    @MainActor
    func testShortcutDuringReplacementDoesNotRaceTheNextRender() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let view = try XCTUnwrap(editor(in: window.contentView))
        mark("拼音", in: view)
        _ = try sendShortcut(in: window)
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertTrue(fixture.runner.requests.isEmpty)
        XCTAssertEqual(fixture.desk.messages(for: .codex).count, 1)
        XCTAssertEqual(fixture.value, "拼音")
        XCTAssertTrue(view.hasMarkedText())
    }

    @MainActor
    func testUnrelatedEditsKeepSelectionAndMultilineComposition() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let view = try XCTUnwrap(editor(in: window.contentView))
        let body = "🐉🍵\n舊稿"
        view.selectAll(nil)
        view.insertText(body, replacementRange: view.selectedRange())
        let old = (body as NSString).range(of: "舊稿")
        view.setMarkedText("ㄒ", selectedRange: NSRange(location: 1, length: 0), replacementRange: old)
        let selection = view.selectedRange()
        fixture.desk.chatDrafts[.claude] = "other member"
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(view.selectedRange(), selection)
        XCTAssertTrue(view.hasMarkedText())
        XCTAssertEqual(fixture.value, "🐉🍵\nㄒ")
        view.insertText("新稿", replacementRange: view.markedRange())
        XCTAssertEqual(fixture.value, "🐉🍵\n新稿")
        XCTAssertEqual(fixture.desk.chatDrafts[.claude], "other member")
        XCTAssertTrue(fixture.runner.requests.isEmpty)
        XCTAssertGreaterThan(view.bounds.width, 150)
        XCTAssertGreaterThan(view.bounds.height, 25)
    }

    @MainActor
    func testCompositionStateCanChangeWithoutChangingTheDraft() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let view = try XCTUnwrap(editor(in: window.contentView))
        let original = fixture.value
        mark(original, in: view)
        try await Task.sleep(for: .milliseconds(80))
        _ = try sendShortcut(in: window)
        XCTAssertTrue(fixture.runner.requests.isEmpty)
        XCTAssertEqual(fixture.value, original)
        XCTAssertEqual(fixture.desk.messages(for: .codex).count, 1)
        view.unmarkText()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(try sendShortcut(in: window))
        try await waitFor { !fixture.runner.requests.isEmpty }
        XCTAssertEqual(fixture.desk.messages(for: .codex).last { $0.role == .user }?.body, original)
    }

    @MainActor
    func testNewAndReopenedTopicsKeepKeyboardFocus() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let original = try XCTUnwrap(fixture.desk.activeTopic(for: .codex))
        let first = try XCTUnwrap(editor(in: window.contentView))
        XCTAssertTrue(window.firstResponder === first)
        fixture.desk.newTopic(for: .codex)
        try await waitFor { self.editor(in: window.contentView)?.string == "" }
        window.contentView?.layoutSubtreeIfNeeded()
        let next = try XCTUnwrap(editor(in: window.contentView))
        XCTAssertTrue(window.firstResponder === next)
        let focused = try XCTUnwrap(window.firstResponder as? NSTextView)
        focused.insertText("without clicking", replacementRange: focused.selectedRange())
        XCTAssertEqual(fixture.value, "without clicking")
        fixture.desk.openTopic(original.id)
        try await waitFor { self.editor(in: window.contentView)?.string == original.draft }
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.firstResponder === editor(in: window.contentView))
        XCTAssertFalse(original.draft.isEmpty)
        XCTAssertEqual(editor(in: window.contentView)?.selectedRange(), NSRange(location: 0, length: 0))
        XCTAssertTrue(fixture.runner.requests.isEmpty)
    }

    @MainActor
    func testRestoreKeepsFocusAndEndsCompositionEvenWithIdenticalText() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let backup = try fixture.persistence.backup()
        let view = try XCTUnwrap(editor(in: window.contentView))
        let initial = fixture.value
        mark(initial, in: view)
        try await Task.sleep(for: .milliseconds(80))
        fixture.model.restore(from: backup)
        try await Task.sleep(for: .milliseconds(200))
        window.contentView?.layoutSubtreeIfNeeded()
        let restored = try XCTUnwrap(editor(in: window.contentView))
        XCTAssertTrue(window.firstResponder === restored)
        XCTAssertFalse(restored.hasMarkedText())
        XCTAssertEqual(restored.string, initial)
        XCTAssertEqual(fixture.value, initial)
        XCTAssertFalse(try XCTUnwrap(restored.undoManager).canUndo)
        XCTAssertTrue(fixture.runner.requests.isEmpty)
    }

    @MainActor
    func testChangingTargetDoesNotStealFocus() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let backup = try fixture.persistence.backup()
        let original = fixture.value
        XCTAssertTrue(window.makeFirstResponder(nil))
        let other = try XCTUnwrap(window.firstResponder)
        fixture.desk.newTopic(for: .codex)
        try await waitFor { self.editor(in: window.contentView)?.string == "" }
        XCTAssertTrue(window.firstResponder === other)
        fixture.model.restore(from: backup)
        try await waitFor { self.editor(in: window.contentView)?.string == original }
        XCTAssertTrue(window.firstResponder === other)
    }

    @MainActor
    func testUndoAfterSendingDoesNotReferToTheClearedDraft() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let view = try XCTUnwrap(editor(in: window.contentView))
        let undo = try XCTUnwrap(view.undoManager)
        view.selectAll(nil)
        view.insertText("hello world", replacementRange: view.selectedRange())
        XCTAssertTrue(undo.canUndo)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(try sendShortcut(in: window))
        try await waitFor { view.string.isEmpty && !fixture.desk.isBusy(.codex) }
        XCTAssertEqual(fixture.runner.requests.count, 1)
        // Do not invoke a stale AppKit range on a broken build. It aborts XCTest.
        guard !undo.canUndo && !undo.canRedo else { return XCTFail("Sent draft still has undo history") }
        undo.undo()
        XCTAssertEqual(view.string, "")
        XCTAssertEqual(fixture.value, "")
        view.insertText("fresh", replacementRange: view.selectedRange())
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(view.string, "")
        XCTAssertEqual(fixture.value, "")
        XCTAssertFalse(undo.canUndo)
        XCTAssertTrue(undo.canRedo)
        undo.redo()
        XCTAssertEqual(fixture.value, "fresh")
        XCTAssertEqual(fixture.runner.requests.count, 1)
    }

    @MainActor
    func testTopicSwitchDiscardsRedoAndPreservesWindowUndo() async throws {
        final class Marker: NSObject { var restored = false }
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let view = try XCTUnwrap(editor(in: window.contentView))
        let undo = try XCTUnwrap(view.undoManager)
        let shared = try XCTUnwrap(window.undoManager)
        XCTAssertFalse(undo === shared)
        let marker = Marker()
        shared.registerUndo(withTarget: marker) { $0.restored = true }
        view.selectAll(nil)
        view.insertText("first topic", replacementRange: view.selectedRange())
        guard undo !== shared, undo.canUndo else { return XCTFail("Expected independent typing history") }
        undo.undo()
        XCTAssertTrue(undo.canRedo)
        XCTAssertFalse(marker.restored)
        fixture.desk.newTopic(for: .codex)
        try await waitFor { self.editor(in: window.contentView)?.string == "" }
        let current = try XCTUnwrap(editor(in: window.contentView)?.undoManager)
        XCTAssertFalse(undo.canRedo)
        XCTAssertFalse(current.canUndo)
        XCTAssertFalse(current.canRedo)
        XCTAssertTrue(shared.canUndo)
        shared.undo()
        XCTAssertTrue(marker.restored)
        XCTAssertEqual(fixture.value, "")
        XCTAssertTrue(fixture.runner.requests.isEmpty)
    }

    @MainActor
    func testUndoAndRedoStayWithinTheCurrentDraft() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let view = try XCTUnwrap(editor(in: window.contentView))
        let undo = try XCTUnwrap(view.undoManager)
        let original = fixture.value
        view.selectAll(nil)
        view.insertText("editing", replacementRange: view.selectedRange())
        fixture.desk.chatDrafts[.claude] = "other member"
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(fixture.value, original)
        XCTAssertEqual(view.string, original)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(undo.canRedo)
        undo.redo()
        XCTAssertEqual(fixture.value, "editing")
        XCTAssertEqual(fixture.desk.chatDrafts[.claude], "other member")
        XCTAssertTrue(fixture.runner.requests.isEmpty)
    }

    @MainActor
    func testAttachmentOnlySendStartsCleanHistoryWhenTextWasAlreadyEmpty() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let item = fixture.root.appendingPathComponent("only.txt")
        try Data("attachment".utf8).write(to: item)
        fixture.desk.addAttachments([item], to: .codex)
        let view = try XCTUnwrap(editor(in: window.contentView))
        let undo = try XCTUnwrap(view.undoManager)
        view.selectAll(nil)
        view.insertText("", replacementRange: view.selectedRange())
        XCTAssertEqual(fixture.value, "")
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(undo.canUndo)
        XCTAssertTrue(try sendShortcut(in: window))
        try await waitFor { !fixture.runner.requests.isEmpty && !fixture.desk.isBusy(.codex) }
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(fixture.desk.messages(for: .codex).last { $0.role == .user }?.attachments.count, 1)
        XCTAssertFalse(undo.canUndo)
        XCTAssertFalse(undo.canRedo)
        XCTAssertEqual(view.string, "")
    }

    @MainActor
    func testRefusedSendPreservesTheDraftAndItsUndoHistory() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let view = try XCTUnwrap(editor(in: window.contentView))
        let undo = try XCTUnwrap(view.undoManager)
        let original = fixture.value
        let oversized = String(repeating: "茶", count: 30_001)
        view.selectAll(nil)
        view.insertText(oversized, replacementRange: view.selectedRange())
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(try sendShortcut(in: window))
        XCTAssertTrue(fixture.runner.requests.isEmpty)
        XCTAssertEqual(fixture.value, oversized)
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertTrue(fixture.value == original, "Undo did not reach the draft after a refused send")
        XCTAssertTrue(view.string == original, "Undo did not restore the visible text")
        XCTAssertTrue(undo.canRedo)
    }

    @MainActor
    func testEditMenuActionsUseOnlyTheFocusedDraftHistory() async throws {
        let fixture = try Fixture()
        let window = try await mount(fixture)
        defer { window.close() }
        let view = try XCTUnwrap(editor(in: window.contentView))
        let undo = NSSelectorFromString("undo:")
        let redo = NSSelectorFromString("redo:")
        let undoItem = NSMenuItem(title: "Undo", action: undo, keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "Redo", action: redo, keyEquivalent: "Z")
        let original = fixture.value
        XCTAssertFalse(view.validateMenuItem(undoItem))
        view.selectAll(nil)
        view.insertText("new input", replacementRange: view.selectedRange())
        XCTAssertTrue(view.validateMenuItem(undoItem))
        XCTAssertTrue(view.tryToPerform(undo, with: undoItem))
        XCTAssertEqual(fixture.value, original)
        XCTAssertFalse(view.validateMenuItem(undoItem))
        XCTAssertTrue(view.validateMenuItem(redoItem))
        XCTAssertTrue(view.tryToPerform(redo, with: redoItem))
        XCTAssertEqual(fixture.value, "new input")
        XCTAssertFalse(view.validateMenuItem(redoItem))
        XCTAssertTrue(fixture.runner.requests.isEmpty)
    }
}
