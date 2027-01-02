import AppKit
import SwiftUI
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

/// Mount real SwiftUI roots in CI without screenshots, external accounts or the user's archive.
@MainActor
final class WorkbenchEnvironmentTests: XCTestCase {
    private func loaded(protector: TestStateProtector = TestStateProtector()) async throws -> WorkbenchModel {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("workbench-ui-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let disk = try LocalStateStore(root: root, protector: protector)
        try disk.save(SavedState(settings: NativeSettings(language: .zhTW), conversations: [Conversation(agent: .claude)]))
        let model = WorkbenchModel(store: disk, startsBackgroundWork: false, runner: FakeCLIRunner([:]))
        try await waitUntil { model.lifecycle.host.isLoaded }
        XCTAssertEqual(model.archiveStore.storage, .saved)
        return model
    }

    private func waitUntil(file: StaticString = #filePath, line: UInt = #line,
                           _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("SwiftUI did not reach the expected state", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func mount<V: View>(_ root: V, model: WorkbenchModel) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1090, height: 720),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: root.workbenchEnvironment(model))
        window.orderBack(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    func testWindowMenuSettingsAndMembersMountWithProductionEnvironment() async throws {
        let model = try await loaded()

        func check<Page: View>(_ page: Page) async throws {
            var appeared = false
            let window = mount(page.onAppear { appeared = true }, model: model)
            defer { window.close() }
            try await waitUntil { appeared }
            XCTAssertTrue(window.contentView?.window === window)
        }

        try await check(ContentView())
        try await check(VStack { StudioMenuBar() })
        try await check(SettingsView())
        try await check(MembersView())
        try await check(StudioAttentionView(onOpen: { _ in }))
    }

    func testNoticeLivesInWorkbenchAndCanBeDismissedWithoutASheet() async throws {
        try await checkNoticeDismissal(key: "\r", code: 36, message: "Backup complete")
    }

    func testEscapeClosesALongLaunchNoticeWithoutAnActiveEditor() async throws {
        try await checkNoticeDismissal(key: "\u{1b}", code: 53, message: String(repeating: "Cannot load.\n", count: 150))
    }

    func testReplacementNoticeRespondsToReturnAndEscape() async throws {
        for (key, code) in [("\r", UInt16(36)), ("\u{1b}", UInt16(53))] {
            let model = try await loaded()
            let window = mount(NoticeEditor().modifier(WorkbenchPrompts(language: .zhTW)), model: model)
            defer { window.close() }
            let editor = try XCTUnwrap(textView(in: window.contentView))
            XCTAssertTrue(window.makeFirstResponder(editor))
            model.status.message = "First failure"
            try await waitUntil { !editor.isEditable }
            model.status.message = "Second failure"
            try await Task.sleep(for: .milliseconds(120))
            model.status.dismissNotice("First failure")
            XCTAssertEqual(model.status.message, "Second failure")
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                       timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                       characters: key, charactersIgnoringModifiers: key,
                                                       isARepeat: false, keyCode: code))
            XCTAssertTrue(window.performKeyEquivalent(with: event))
            try await waitUntil { model.status.message == nil && editor.isEditable && window.firstResponder === editor }
            XCTAssertEqual(editor.string, "draft414")
        }
    }
    func testNoticeReleasesFocusedDraftAndFirstReturnDismissesIt() async throws {
        let model = try await loaded()
        let window = mount(NoticeEditor().modifier(WorkbenchPrompts(language: .zhTW)), model: model)
        defer { window.close() }
        let editor = try XCTUnwrap(textView(in: window.contentView))
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertTrue(window.firstResponder === editor)
        model.status.message = "Write failed"
        try await waitUntil { !editor.isEditable }
        XCTAssertFalse(window.firstResponder === editor)
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                characters: "\r", charactersIgnoringModifiers: "\r",
                                                isARepeat: false, keyCode: 36))
        XCTAssertTrue(window.performKeyEquivalent(with: key))
        try await waitUntil { model.status.message == nil && editor.isEditable && window.firstResponder === editor }
        XCTAssertEqual(editor.string, "draft414")
    }

    // Use a sibling control so SwiftUI disabling the content cannot mask a
    // stale focus callback attempting to reactivate an editable control.
    private func addSibling(_ control: NSView, to window: NSWindow) throws {
        let hosted = try XCTUnwrap(window.contentView)
        let container = NSView(frame: hosted.frame)
        window.contentView = container
        container.addSubview(hosted)
        container.addSubview(control)
    }

    func testClosingNoticeDoesNotTakeFocusFromAnotherControl() async throws {
        let model = try await loaded()
        let window = mount(NoticeEditor().modifier(WorkbenchPrompts(language: .zhTW)), model: model)
        defer { window.close() }
        let editor = try XCTUnwrap(textView(in: window.contentView))
        let other = NSTextView(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
        try addSibling(other, to: window)
        XCTAssertTrue(window.makeFirstResponder(editor))
        model.status.message = "Write failed"
        try await waitUntil { !editor.isEditable }
        XCTAssertTrue(window.makeFirstResponder(other))
        model.status.dismissNotice("Write failed")
        try await waitUntil { editor.isEditable }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(window.firstResponder === other)
    }

    func testClosingNoticeRestoresSelectionInsideDisabledWorkbench() async throws {
        try await checkWorkbenchField(selection: NSRange(location: 1, length: 2))
    }

    func testClosingNoticeRestoresCaretAtEndOfWorkbenchField() async throws {
        try await checkWorkbenchField(selection: NSRange(location: 4, length: 0))
    }

    private func checkWorkbenchField(selection: NSRange) async throws {
        let model = try await loaded()
        let text = "甲🍵乙"
        let window = mount(TextField("Topic", text: .constant(text))
            .modifier(WorkbenchPrompts(language: .zhTW)), model: model)
        defer { window.close() }
        let field = try XCTUnwrap(editableField(in: window.contentView, text: text))
        XCTAssertTrue(window.makeFirstResponder(field))
        let initial = try XCTUnwrap(field.currentEditor() as? NSTextView)
        initial.setSelectedRange(selection)
        XCTAssertEqual(initial.selectedRange(), selection)
        model.status.message = "Write failed"
        try await waitUntil { !field.isEnabled && field.currentEditor() == nil }
        model.status.dismissNotice("Write failed")
        try await waitUntil { model.status.message != nil || (field.isEnabled && field.currentEditor() != nil) }
        let restored = try XCTUnwrap(field.currentEditor() as? NSTextView)
        XCTAssertTrue(window.firstResponder === restored)
        XCTAssertEqual(restored.string, text)
        XCTAssertEqual(restored.selectedRange(), selection)
    }

    func testReturningFocusDoesNotResaveTheLiveTopic() async throws {
        let model = try await loaded()
        model.live.ensureLiveRoom()
        model.live.updateLiveConfig { $0.topic = "abcde" }
        try await checkPersistedField(LiveRoomView(store: model.live), model: model) {
            model.live.configuration.topic
        }
    }

    func testReturningFocusDoesNotResaveTheMemberFields() async throws {
        for key in [\MemberCard.name, \.userTitle, \.motto] {
            let model = try await loaded()
            var member = try XCTUnwrap(model.archiveStore.card(.claude))
            member[keyPath: key] = "abcde"
            model.updateMember(member)
            try await checkPersistedField(MembersView(), model: model) {
                model.archiveStore.card(.claude)?[keyPath: key]
            }
        }
    }

    func testEditedTextKeepsChangesInUnicodeRepresentation() {
        var text = "é"
        var writes = 0
        let binding = Binding.editedText(get: { text }, set: { text = $0; writes += 1 })
        binding.wrappedValue = "é"
        XCTAssertEqual(writes, 0)
        binding.wrappedValue = "e\u{301}"
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(Array(text.utf8), [0x65, 0xcc, 0x81])
        binding.wrappedValue = "e\u{301}"
        XCTAssertEqual(writes, 1)
    }

    func testReturningFocusDoesNotResaveTheMemberRoutine() async throws {
        let model = try await loaded()
        let period = try XCTUnwrap(RoutinePeriod.allCases.first).rawValue
        model.memberLife.updateLife(.claude) { $0.routine[period] = "abcde" }
        try await checkPersistedField(LifeEditor(store: model.memberLife, agent: .claude), model: model) {
            model.memberLife.card(.claude)?.routine[period]
        }
    }

    func testReturningFocusDoesNotResaveTheMemberRelation() async throws {
        let model = try await loaded()
        model.memberLife.updateLife(.claude) {
            $0.relations = [MemberRelation(agent: .codex, text: "abcde")]
        }
        try await checkPersistedField(LifeEditor(store: model.memberLife, agent: .claude), model: model) {
            model.memberLife.card(.claude)?.relations.first { $0.agent == .codex }?.text
        }
    }

    func testReturningFocusDoesNotResaveTheMouthParameter() async throws {
        let model = try await loaded()
        model.live.updateStageCharacter(.claude) {
            $0.drivesAvatar = true
            $0.mouthParameter = "abcde"
        }
        try await checkPersistedField(LiveStageView(store: model.live), model: model) {
            model.live.stageSettings.character(.claude).mouthParameter
        }
    }

    func testFocusingTheMouthParameterDoesNotWriteOrReportFailure() async throws {
        let model = try await loaded()
        model.live.updateStageCharacter(.claude) { $0.drivesAvatar = true }
        let window = mount(LiveStageView(store: model.live)
            .modifier(WorkbenchPrompts(language: .zhTW)), model: model)
        defer { window.close() }
        try await waitUntil { self.editableField(in: window.contentView, text: "MouthOpen") != nil }
        let field = try XCTUnwrap(editableField(in: window.contentView, text: "MouthOpen"))
        let file = try XCTUnwrap(model.archiveStore.persistence?.root).appendingPathComponent("state.aesgcm")
        let original = try Data(contentsOf: file)
        XCTAssertTrue(window.makeFirstResponder(field))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(window.makeFirstResponder(nil))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(try Data(contentsOf: file), original)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)

        XCTAssertTrue(window.makeFirstResponder(field))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(model.archiveStore.state.lastSaveFailed)
        XCTAssertNil(model.status.message)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(editor.string, "MouthOpen")
    }

    func testFocusWithoutAnEditDoesNotSaveTheOBSPort() async throws {
        let model = try await loaded()
        model.live.updateLiveStage { $0.obs.port = 4455 }
        try await checkPort(model, port: 4455) { model.live.stageSettings.obs.port }
    }

    func testFocusWithoutAnEditDoesNotSaveTheVTSPort() async throws {
        let model = try await loaded()
        model.live.updateStageCharacter(.claude) {
            $0.drivesAvatar = true
            $0.vtsPort = 8123
        }
        try await checkPort(model, port: 8123) { model.live.stageSettings.character(.claude).vtsPort }
    }

    private func checkPort(_ model: WorkbenchModel, port: Int, value: () -> Int) async throws {
        let window = mount(LiveStageView(store: model.live)
            .modifier(WorkbenchPrompts(language: .zhTW)), model: model)
        defer { window.close() }
        try await waitUntil { self.editableField(in: window.contentView, text: String(port)) != nil }
        let field = try XCTUnwrap(editableField(in: window.contentView, text: String(port)))
        XCTAssertTrue(window.makeFirstResponder(field))
        let file = try XCTUnwrap(model.archiveStore.persistence?.root).appendingPathComponent("state.aesgcm")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        model.status.message = "Notice"
        try await waitUntil { !field.isEnabled && field.currentEditor() == nil }
        XCTAssertEqual(model.status.message, "Notice")
        model.status.dismissNotice("Notice")
        try await waitUntil { model.status.message != nil || (field.isEnabled && field.currentEditor() != nil) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(model.status.message)
        XCTAssertFalse(model.archiveStore.state.lastSaveFailed)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("4556", replacementRange: NSRange(location: 0, length: 4))
        try await waitUntil { value() == 4556 && model.status.message != nil }
    }

    private func checkPersistedField<Page: View>(_ page: Page, model: WorkbenchModel,
                                                 value: () -> String?) async throws {
        let window = mount(page.modifier(WorkbenchPrompts(language: .zhTW)), model: model)
        defer { window.close() }
        try await waitUntil { self.editableField(in: window.contentView, text: "abcde") != nil }
        let field = try XCTUnwrap(editableField(in: window.contentView, text: "abcde"))
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        let file = try XCTUnwrap(model.archiveStore.persistence?.root).appendingPathComponent("state.aesgcm")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)

        // Keep the store unwritable. An echoed value on focus or selection
        // must not reopen the notice, but a second real edit must report again.
        for (letter, result, caret) in [("x", "abxcde", 3), ("y", "abxycde", 4)] {
            let current = try XCTUnwrap(field.currentEditor() as? NSTextView)
            current.insertText(letter, replacementRange: current.selectedRange())
            try await waitUntil { model.status.message != nil && !field.isEnabled && field.currentEditor() == nil }
            XCTAssertEqual(value(), result)
            model.status.dismissNotice(try XCTUnwrap(model.status.message))
            try await waitUntil { model.status.message != nil || (field.isEnabled && field.currentEditor() != nil) }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertNil(model.status.message)
            let restored = try XCTUnwrap(field.currentEditor() as? NSTextView)
            XCTAssertTrue(window.firstResponder === restored)
            XCTAssertEqual(restored.selectedRange(), NSRange(location: caret, length: 0))
        }
    }

    private func editableField(in view: NSView?, text: String) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable, field.stringValue == text { return field }
        for child in view?.subviews ?? [] {
            if let field = editableField(in: child, text: text) { return field }
        }
        return nil
    }

    func testClosingNoticeReturnsTheFieldEditorSelection() async throws {
        let model = try await loaded()
        let window = mount(Color.clear.modifier(WorkbenchPrompts(language: .zhTW)), model: model)
        defer { window.close() }
        let field = NSTextField(string: "甲🍵乙")
        field.frame = NSRect(x: 10, y: 10, width: 200, height: 28)
        try addSibling(field, to: window)
        XCTAssertTrue(window.makeFirstResponder(field))
        let initial = try XCTUnwrap(field.currentEditor() as? NSTextView)
        XCTAssertTrue(initial.isFieldEditor)
        let selection = (field.stringValue as NSString).range(of: "🍵")
        initial.setSelectedRange(selection)
        model.status.message = "Selection"
        try await waitUntil { field.currentEditor() == nil }
        model.status.dismissNotice("Selection")
        try await waitUntil { field.currentEditor() != nil }
        let restored = try XCTUnwrap(field.currentEditor() as? NSTextView)
        XCTAssertTrue(window.firstResponder === restored)
        XCTAssertEqual(restored.selectedRange(), selection)
        XCTAssertEqual(restored.string, "甲🍵乙")
    }

    func testRestoreReplacingNoticeDoesNotReturnFocusToTheEditor() async throws {
        let model = try await loaded()
        let store = try XCTUnwrap(model.archiveStore.persistence)
        let backup = try store.backup()
        try Data("unreadable fixture".utf8).write(to: store.root.appendingPathComponent("state.aesgcm"))
        let window = mount(Color.clear.modifier(WorkbenchPrompts(language: .zhTW)), model: model)
        defer { window.close() }
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 160, height: 30))
        try addSibling(editor, to: window)
        XCTAssertTrue(window.makeFirstResponder(editor))
        model.status.message = "Before restore"
        try await waitUntil { window.firstResponder !== editor }
        model.restore(from: backup)
        let copy = try XCTUnwrap(model.lifecycle.host.unverifiedCopy)
        model.status.message = nil
        XCTAssertEqual(model.status.prompt(unverifiedCopy: copy), .restore(copy))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(editor.isEditable)
        XCTAssertFalse(window.firstResponder === editor)
        XCTAssertEqual(try Data(contentsOf: copy), Data("unreadable fixture".utf8))
    }

    func testLaterNoticeDoesNotReuseAnEarlierCompositionTarget() async throws {
        let model = try await loaded()
        let window = mount(NoticeEditor().modifier(WorkbenchPrompts(language: .zhTW)), model: model)
        defer { window.close() }
        let editor = try XCTUnwrap(textView(in: window.contentView))
        let status = model.status
        status.composition.update(editor, marked: true)
        status.message = "During composition"
        XCTAssertTrue(status.deferredEditor === editor)
        status.composition.update(editor, marked: false)
        try await waitUntil { !editor.isEditable }
        status.dismissNotice("During composition")
        try await waitUntil { window.firstResponder === editor && editor.isEditable }
        XCTAssertNil(status.deferredEditor)
        XCTAssertTrue(window.makeFirstResponder(nil))
        status.message = "Unrelated"
        try await waitUntil { !editor.isEditable }
        XCTAssertNil(status.deferredEditor)
        status.dismissNotice("Unrelated")
        try await waitUntil { editor.isEditable }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(window.firstResponder === editor)
    }

    func testNoticeDoesNotForceAnInputMethodToCommit() async throws {
        let model = try await loaded()
        let chat = ChatView(agent: .claude, store: model.desk, memberLife: model.memberLife)
        let window = mount(chat.modifier(WorkbenchPrompts(language: .zhTW)), model: model)
        defer { window.close() }
        let editor = try XCTUnwrap(textView(in: window.contentView))
        XCTAssertTrue(window.makeFirstResponder(editor))
        editor.setMarkedText("ㄅ", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        let before = editor.string
        try await waitUntil { model.desk.chatDrafts[.claude] == before }
        model.status.message = "Notice"
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(editor.isEditable)
        XCTAssertTrue(editor.hasMarkedText())
        editor.insertText("北", replacementRange: editor.markedRange())
        try await waitUntil { !editor.isEditable }
        let expected = "北" + before.dropFirst()
        XCTAssertEqual(editor.string, expected)
        model.status.dismissNotice("Notice")
        try await waitUntil { editor.isEditable && window.firstResponder === editor }
        XCTAssertEqual(editor.string, expected)
    }

    func testNoticeWaitsForTheFinalEditOfTheUnmarkEvent() async throws {
        let status = WorkbenchStatus()
        let field = NSTextView()
        let other = NSTextView()
        status.composition.update(field, marked: true)
        status.message = "First failure"
        status.composition.update(field, marked: false)
        XCTAssertNil(status.prompt(unverifiedCopy: nil))
        let file = URL(fileURLWithPath: "/synthetic/restore")
        XCTAssertEqual(status.prompt(unverifiedCopy: file), .restore(file))
        status.composition.update(other, marked: true)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(status.prompt(unverifiedCopy: nil))
        status.composition.update(other, marked: false)
        status.message = "Second failure"
        XCTAssertNil(status.prompt(unverifiedCopy: nil))
        try await waitUntil { status.prompt(unverifiedCopy: nil) == .notice("Second failure") }
    }

    func testDeferredNoticeRecoversTheComposingEditorIfAppKitReleasedItFirst() async throws {
        let model = try await loaded()
        let window = mount(NoticeEditor().modifier(WorkbenchPrompts(language: .zhTW)), model: model)
        defer { window.close() }
        let editor = try XCTUnwrap(textView(in: window.contentView))
        XCTAssertTrue(window.makeFirstResponder(editor))
        editor.setMarkedText("ㄅ", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        model.status.message = "Write failed while composing"
        XCTAssertNil(model.status.prompt(unverifiedCopy: nil))
        editor.insertText("北", replacementRange: editor.markedRange())
        // The field can resign between the IME commit and the overlay mounting.
        XCTAssertTrue(window.makeFirstResponder(nil))
        try await waitUntil { !editor.isEditable }
        model.status.message = "Second failure"
        try await Task.sleep(for: .milliseconds(80))
        model.status.dismissNotice("Second failure")
        try await waitUntil { window.firstResponder === editor && editor.isEditable }
        let before = editor.string
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{7f}",
            charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51))
        window.sendEvent(key)
        XCTAssertEqual(editor.string.count, before.count - 1)
    }

    private func textView(in view: NSView?) -> NSTextView? {
        if let text = view as? NSTextView, !text.isFieldEditor { return text }
        for child in view?.subviews ?? [] {
            if let text = textView(in: child) { return text }
        }
        return nil
    }

    func testNoticeBlocksTheWorkbenchUntilDismissed() async throws {
        let model = try await loaded()
        var enabled: Bool?
        let window = mount(EnabledReader { enabled = $0 }.modifier(WorkbenchPrompts(language: .zhTW)), model: model)
        defer { window.close() }
        try await waitUntil { enabled == true }
        model.status.message = "Notice"
        try await waitUntil { enabled == false }
        model.status.dismissNotice("Notice")
        try await waitUntil { enabled == true }
    }

    func testDelegateFlushesDraftBeforeReturningTerminateNow() async throws {
        let model = try await loaded()
        let store = try XCTUnwrap(model.archiveStore.persistence)
        let delegate = AppDelegate()
        delegate.workbench = model
        let host = model.lifecycle.host
        host.setDraft("last keystroke", for: .claude)
        host.draftChanged(.claude)
        XCTAssertNotEqual(try store.load().conversations.first?.draft, "last keystroke")
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateNow)
        XCTAssertEqual(try store.load().conversations.first?.draft, "last keystroke")
    }

    private func holdArchive(_ root: URL) throws -> DispatchSemaphore {
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        DispatchQueue(label: "AIROOM busy app archive").async {
            do {
                try MaterialTransaction(root: root).locked {
                    entered.signal()
                    _ = release.wait(timeout: .now() + 3)
                }
            } catch { XCTFail("Lock failed: \(error)") }
        }
        guard entered.wait(timeout: .now() + 5) == .success else { throw CancellationError() }
        return release
    }

    func testDelegateDefersQuitUntilTheBackupAndLastDraftReachDisk() async throws {
        let protector = TestStateProtector()
        let model = try await loaded(protector: protector)
        let host = model.lifecycle.host
        let store = try XCTUnwrap(model.archiveStore.persistence)
        let delegate = AppDelegate()
        delegate.workbench = model
        let release = try holdArchive(store.root)
        defer { release.signal() }
        var refreshed = false, answers = [Bool]()
        host.setDraft("at backup", for: .claude)
        host.draftChanged(.claude)
        model.backup { refreshed = true }
        host.setDraft("at quit", for: .claude)
        host.draftChanged(.claude)
        let reply = delegate.attemptToQuit(activate: { XCTFail("No failure to present") }, confirm: { _, _ in
            XCTFail("Waiting for the lock must not prompt for data loss.")
            return false
        }, reply: { answers.append($0) })
        XCTAssertEqual(reply, .terminateLater)
        XCTAssertTrue(model.lifecycle.confirmingQuit)
        host.setDraft("while waiting", for: .claude)
        host.draftChanged(.claude)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(answers.isEmpty)
        XCTAssertFalse(refreshed)
        release.signal()
        try await waitUntil { !answers.isEmpty }
        XCTAssertEqual(answers, [true])
        XCTAssertTrue(refreshed)
        XCTAssertFalse(model.lifecycle.confirmingQuit)
        XCTAssertNil(host.quitReason)
        XCTAssertEqual(try store.load().conversations.first?.draft, "while waiting")
        let reader = try LocalStateStore(root: store.root.appendingPathComponent("reader"), protector: protector)
        let copy = try reader.restore(from: XCTUnwrap(store.backups().first?.url))
        XCTAssertEqual(copy.conversations.first?.draft, "at backup")
    }

    func testCancellingQuitDoesNotReportAnotherFailureOnActivation() async throws {
        let model = try await loaded()
        let root = try XCTUnwrap(model.archiveStore.persistence?.root)
        let file = root.appendingPathComponent("state.aesgcm")
        let delegate = AppDelegate()
        delegate.workbench = model
        let now = Date()
        model.windowOpened(now: now)
        let original = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        XCTAssertThrowsError(try model.archiveStore.saveArchive())
        for previous: String? in [nil, "previous notice"] {
            model.status.message = previous
            let reply = delegate.attemptToQuit(activate: {
                model.windowOpened(now: now)
            }, confirm: { reason, _ in
                XCTAssertEqual(reason, .saveFailed)
                return false
            })
            XCTAssertEqual(reply, .terminateCancel)
            XCTAssertEqual(model.status.message, previous)
            XCTAssertEqual(model.lifecycle.host.quitReason, .saveFailed)
        }
        try FileManager.default.removeItem(at: file)
        try original.write(to: file)
        model.status.message = nil
        let tomorrow = now.addingTimeInterval(86400)
        model.windowOpened(now: tomorrow)
        XCTAssertNil(model.lifecycle.host.quitReason)
        let stored = try XCTUnwrap(model.archiveStore.persistence).load()
        XCTAssertEqual(stored.dailyOpening.lastDay, LocalAutomation.dayKey(tomorrow))
    }

    func testQuitActivationDoesNotConsumeTheNextDayOrReplaceANotice() async throws {
        let model = try await loaded()
        let disk = try XCTUnwrap(model.archiveStore.persistence)
        let file = disk.root.appendingPathComponent("state.aesgcm")
        let delegate = AppDelegate()
        delegate.workbench = model
        let now = Date()
        let next = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: now))
        model.windowOpened(now: now)
        let original = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        XCTAssertThrowsError(try model.archiveStore.saveArchive())
        for prior: String? in ["previous notice", nil] {
            model.status.message = prior
            let reply = delegate.attemptToQuit(activate: {
                model.windowOpened(now: next)
            }, confirm: { reason, _ in
                XCTAssertEqual(reason, .saveFailed)
                model.windowOpened(now: next)
                return false
            })
            XCTAssertEqual(reply, .terminateCancel)
            XCTAssertEqual(model.status.message, prior)
            XCTAssertEqual(model.lifecycle.host.quitReason, .saveFailed)
            XCTAssertEqual(model.archiveStore.archive.dailyOpening.lastDay, LocalAutomation.dayKey(now))
        }
        try FileManager.default.removeItem(at: file)
        try original.write(to: file)
        model.windowOpened(now: next)
        XCTAssertEqual(try disk.load().dailyOpening.lastDay, LocalAutomation.dayKey(next))
        XCTAssertNil(model.lifecycle.host.quitReason)
    }

    func testQuitRechecksTheSaveMadeDuringActivation() async throws {
        let model = try await loaded()
        let archive = model.archiveStore
        let store = try XCTUnwrap(archive.persistence)
        let file = store.root.appendingPathComponent("state.aesgcm")
        let delegate = AppDelegate()
        delegate.workbench = model
        let host = model.lifecycle.host
        host.setDraft("during activation", for: .claude)
        host.draftChanged(.claude)
        let previous = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        var activations = 0
        let reply = delegate.attemptToQuit(activate: {
            activations += 1
            XCTAssertEqual(host.quitReason, .saveFailed)
            do {
                try FileManager.default.removeItem(at: file)
                try previous.write(to: file)
                try archive.saveArchive()
            } catch { XCTFail("Cannot restore test archive: \(error)") }
        }, confirm: { _, _ in
            XCTFail("A successful activation save must not prompt")
            return false
        })
        XCTAssertEqual(activations, 1)
        XCTAssertEqual(reply, .terminateNow)
        XCTAssertNil(host.quitReason)
        XCTAssertEqual(try store.load().conversations.first?.draft, "during activation")
    }

    func testSaveFailureChangesTheStorageIndicatorUntilTheWriteSucceeds() async throws {
        let model = try await loaded()
        let archive = model.archiveStore
        let dir = try XCTUnwrap(archive.persistence?.root)
        let file = dir.appendingPathComponent("state.aesgcm")
        let original = try Data(contentsOf: file)
        // Use a directory in place of this fixture file. Does not depend on permissions.
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        XCTAssertThrowsError(try archive.saveArchive())
        let indicator = ContentView.storageLock(for: archive, scheme: .dark)
        XCTAssertEqual(indicator.symbol, "exclamationmark.triangle.fill")
        XCTAssertEqual(indicator.label, "有未儲存的修改")
        try FileManager.default.removeItem(at: file)
        try original.write(to: file)
        try archive.saveArchive()
        XCTAssertEqual(ContentView.storageLock(for: archive, scheme: .light).symbol, "lock.shield")
    }

    func testSaveFailureQuitAlertNamesTheRiskAndDefaultsToCancel() {
        let zh = QuitConfirmation.alert(.saveFailed, language: .zhTW)
        XCTAssertEqual(zh.informativeText, "上次儲存失敗，現在結束會遺失尚未儲存的修改。")
        XCTAssertEqual(zh.buttons.map(\.title), ["取消", "結束"])
        XCTAssertEqual(zh.buttons.first?.keyEquivalent, "\u{1b}")
        XCTAssertEqual(zh.buttons.last?.hasDestructiveAction, true)
        let en = QuitConfirmation.alert(.saveFailed, language: .english)
        XCTAssertEqual(en.informativeText, "The last save failed. If you quit now, your unsaved changes will be lost.")
        XCTAssertEqual(en.buttons.map(\.title), ["Cancel", "Quit"])
    }

    func testUpdateCommandCannotRunBehindNoticeOrRestoreQuestion() async throws {
        let model = try await loaded()
        func check(_ expected: Bool) async throws {
            let commands = WorkbenchCommands(workbench: model, archiveStore: model.archiveStore,
                                             activity: model.activity, updates: model.updates,
                                             lifecycle: model.lifecycle, notices: model.status)
            func checkButton<V: View>(_ view: V, _ name: String) async throws {
                var enabled: Bool?
                let window = mount(view.buttonStyle(EnabledButton { enabled = $0 }), model: model)
                defer { window.close() }
                try await waitUntil { enabled != nil }
                XCTAssertEqual(enabled, expected, name)
            }
            try await checkButton(commands.updateCommand, "update")
            try await checkButton(commands.settingsCommand, "settings")
            try await checkButton(commands.newTopicCommand, "new topic")
        }
        try await check(true)
        model.status.message = "Notice"
        try await check(false)
        let editor = NSTextView()
        model.status.composition.update(editor, marked: true)
        try await check(true)
        model.status.composition.update(editor, marked: false)
        try await waitUntil { !model.status.composition.isActive }
        try await check(false)
        model.status.dismissNotice("Notice")
        try await check(true)
        let store = try XCTUnwrap(model.archiveStore.persistence)
        let backup = try store.backup()
        try Data("damaged test fixture".utf8).write(to: store.root.appendingPathComponent("state.aesgcm"))
        model.restore(from: backup)
        XCTAssertNotNil(model.lifecycle.host.unverifiedCopy)
        model.status.message = nil
        try await check(false)
        model.cancelUnverifiedRestore()
        model.status.message = nil
        try await check(true)
    }

    private func checkNoticeDismissal(key: String, code: UInt16, message: String) async throws {
        let model = try await loaded()
        var appeared = false
        model.status.message = message
        let window = mount(ContentView().onAppear { appeared = true }, model: model)
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.close()
        }
        try await waitUntil { appeared }
        XCTAssertEqual(model.status.message, message)
        XCTAssertNil(window.attachedSheet)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                  timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                  characters: key, charactersIgnoringModifiers: key,
                                                  isARepeat: false, keyCode: code))
        XCTAssertTrue(window.performKeyEquivalent(with: event))
        try await waitUntil { model.status.message == nil }
        XCTAssertEqual(model.archiveStore.storage, .saved)
    }

    func testRestoreTakesPriorityAndAnOlderDismissalCannotClearANewerNotice() {
        let status = WorkbenchStatus()
        let copy = URL(fileURLWithPath: "/synthetic/before-restore")
        XCTAssertNil(status.prompt(unverifiedCopy: nil))
        status.message = "First"
        XCTAssertEqual(status.prompt(unverifiedCopy: nil), .notice("First"))
        status.message = "Second"
        XCTAssertEqual(status.prompt(unverifiedCopy: copy), .restore(copy))
        status.dismissNotice("First")
        XCTAssertEqual(status.prompt(unverifiedCopy: nil), .notice("Second"))
        status.dismissNotice("Second")
        XCTAssertNil(status.prompt(unverifiedCopy: nil))
        XCTAssertEqual(status.prompt(unverifiedCopy: copy), .restore(copy))
    }

    func testMemberSheetsInheritTheSameArchiveAndFollowLanguageChanges() async throws {
        let model = try await loaded()

        func check<Sheet: View>(_ content: Sheet) async throws {
            model.preferences.setLanguage(.zhTW)
            let probe = SheetProbe()
            let window = mount(SheetHost(probe: probe, content: content), model: model)
            defer {
                if let sheet = window.attachedSheet { window.endSheet(sheet) }
                window.close()
            }
            try await waitUntil { probe.ready }
            probe.presented = true
            try await waitUntil { window.attachedSheet != nil && probe.language == .zhTW }
            XCTAssertTrue(probe.archive === model.archiveStore)
            model.preferences.setLanguage(.english)
            try await waitUntil { probe.language == .english }
            XCTAssertNotNil(window.attachedSheet)
            probe.presented = false
            try await waitUntil { window.attachedSheet == nil }
        }

        try await check(StudioMemberSheet(agent: .claude, onDesk: {}, onManage: {}))
        try await check(AddMemberSheet { _ in })
        let image = try XCTUnwrap(NSImage(systemSymbolName: "person.fill", accessibilityDescription: nil))
        let face = MemberTemplate.initialFace
        let source = AvatarSource(image: image, anchor: face, defaultAnchor: face, zoomRange: 1...8, isUploadedAvatar: true)
        try await check(AvatarCropEditor(agent: .claude, source: source) { _ in })
    }
}

private struct NoticeEditor: View {
    @State private var draft = "draft414"
    var body: some View {
        DraftEditor(target: 1, text: draft, protectsCommandReturn: true) { value, _ in draft = value }
    }
}

private struct EnabledReader: View {
    @Environment(\.isEnabled) private var enabled
    let report: (Bool) -> Void
    var body: some View {
        Color.clear.onChange(of: enabled, initial: true) { _, new in report(new) }
    }
}

private struct EnabledButton: ButtonStyle {
    let report: (Bool) -> Void
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(EnabledReader(report: report))
    }
}

@MainActor
private final class SheetProbe: ObservableObject {
    @Published var presented = false
    var ready = false
    weak var archive: ArchiveStore?
    var language: InterfaceLanguage?
}

private struct SheetHost<Content: View>: View {
    @ObservedObject var probe: SheetProbe
    let content: Content

    var body: some View {
        Color.clear
            .onAppear { probe.ready = true }
            .sheet(isPresented: $probe.presented) {
                // Deliberately rely on inheritance. Never supply environment objects inside the sheet.
                content.background(SheetArchiveReader(probe: probe))
            }
    }
}

private struct SheetArchiveReader: View {
    @EnvironmentObject private var archive: ArchiveStore
    let probe: SheetProbe

    var body: some View {
        Color.clear
            .onChange(of: archive.archive.settings.language, initial: true) { _, language in
                probe.archive = archive
                probe.language = language
            }
    }
}
