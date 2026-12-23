import AppKit
import SwiftUI
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

@MainActor
final class CompositionShortcutTests: XCTestCase {
    private let draft = "第一版"
    private let confirmed = "確認的稿子３"
    private let runner = FakeCLIRunner([
        .claude: .init(result: .success(CLIRunResult(text: "fixture reply")), waitsForRelease: true),
        .codex: .init(result: .success(CLIRunResult(text: "reply")))
    ])

    private func wait(_ test: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while !test() {
            guard ContinuousClock.now < end else {
                XCTFail("Timed out waiting for an editor or a send")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func fixture() async throws -> WorkbenchModel {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("shortcut-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let disk = try LocalStateStore(root: root, protector: TestStateProtector())
        var meeting = LoungeState(style: .meeting)
        meeting.handRaise = false
        let room = TeamRoom(title: "Meeting", participants: [.codex], lounge: meeting)
        let live = TeamRoom(title: "Show", participants: [.claude], isLiveRoom: true)
        try disk.save(SavedState(rooms: [room, live], liveShow: LiveShowSettings(topic: "Tea", maxTurns: 2),
                                  liveStage: LiveStageSettings(agentBodies: false)))
        let model = WorkbenchModel(store: disk, startsBackgroundWork: false, runner: runner,
            quotaReader: FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        try await wait { model.lifecycle.host.isLoaded }
        return model
    }

    private func mount<V: View>(_ view: V, model: WorkbenchModel) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1100, height: 850),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.workbenchEnvironment(model))
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private func all<T: NSView>(_ type: T.Type, in parent: NSView?) -> [T] {
        guard let parent else { return [] }
        if let match = parent as? T { return [match] }
        return parent.subviews.flatMap { all(type, in: $0) }
    }

    private func focusDraft(_ window: NSWindow) async throws -> NSTextView {
        func field() -> NSTextView? {
            window.contentView?.layoutSubtreeIfNeeded()
            return all(NSTextView.self, in: window.contentView).first { $0.isEditable && !$0.isFieldEditor }
        }
        try await wait { field() != nil }
        let editor = try XCTUnwrap(field())
        XCTAssertTrue(window.makeFirstResponder(editor))
        return editor
    }

    private func focusHost(_ window: NSWindow) async throws -> NSTextView {
        func host() -> NSTextField? {
            window.contentView?.layoutSubtreeIfNeeded()
            return all(NSTextField.self, in: window.contentView).first { $0.stringValue == draft && $0.isEditable }
        }
        try await wait { host() != nil }
        let field = try XCTUnwrap(host())
        field.selectText(nil)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        XCTAssertTrue(window.firstResponder === editor)
        return editor
    }

    private func key(_ window: NSWindow, _ type: NSEvent.EventType, _ code: UInt16,
                     flags: NSEvent.ModifierFlags = .command, repeated: Bool = false) throws -> NSEvent {
        let text = type == .flagsChanged ? "" : (code == 76 ? "\u{3}" : "\r")
        return try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
            isARepeat: repeated, keyCode: code))
    }

    private func mark(_ editor: NSTextView) {
        editor.selectAll(nil)
        editor.setMarkedText("注音ㄋㄧ", selectedRange: NSRange(location: 4, length: 0),
                             replacementRange: editor.selectedRange())
        XCTAssertTrue(editor.hasMarkedText())
    }

    private func input(in node: NSView?) -> (any CommandReturnInput)? {
        if let target = node as? any CommandReturnInput { return target }
        return node?.subviews.lazy.compactMap(input).first
    }

    private func route(_ event: NSEvent, in window: NSWindow) {
        // XCTest has no key window. Dispatch through the mounted input's actual
        // local filter, then through SwiftUI's window shortcut if it passed.
        guard let target = input(in: window.contentView), let routed = target.shortcut.filter(event) else { return }
        if routed.type == .keyDown { _ = window.performKeyEquivalent(with: routed) }
    }

    // Reproduce the order that a pre-key screenshot cannot distinguish:
    // the IME commits after Command, then SwiftUI redraws before Return.
    private func commandThenCommit(_ editor: NSTextView, in window: NSWindow) async throws {
        mark(editor)
        route(try key(window, .flagsChanged, 55), in: window)
        editor.insertText(confirmed, replacementRange: editor.markedRange())
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(editor.hasMarkedText())
        XCTAssertEqual(editor.string, confirmed)
        route(try key(window, .keyDown, 36), in: window)
        try await Task.sleep(for: .milliseconds(100))
    }

    private func sendAgain(_ window: NSWindow) throws {
        route(try key(window, .keyUp, 36), in: window)
        route(try key(window, .flagsChanged, 55, flags: []), in: window)
        route(try key(window, .flagsChanged, 55), in: window)
        route(try key(window, .keyDown, 36), in: window)
        route(try key(window, .flagsChanged, 55, flags: []), in: window)
    }

    func testDeskReservesTheFirstShortcutAcrossAnIMECommit() async throws {
        let model = try await fixture()
        model.desk.chatDrafts[.codex] = draft
        let window = mount(ChatView(agent: .codex, store: model.desk, memberLife: model.memberLife), model: model)
        defer { window.close() }
        let editor = try await focusDraft(window)
        try await commandThenCommit(editor, in: window)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(model.desk.chatDrafts[.codex], confirmed)
        try sendAgain(window)
        try await wait { !self.runner.requests.isEmpty }
        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertTrue(runner.requests[0].prompt.contains(confirmed))
    }

    func testLoungeReservesTheFirstShortcutAcrossAnIMECommit() async throws {
        let model = try await fixture()
        model.lounge.roomDraft = draft
        let window = mount(RoomView(store: model.lounge), model: model)
        defer { window.close() }
        let editor = try await focusDraft(window)
        try await commandThenCommit(editor, in: window)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(model.lounge.roomDraft, confirmed)
        try sendAgain(window)
        try await wait { !self.runner.requests.isEmpty }
        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertTrue(runner.requests[0].prompt.contains(confirmed))
    }

    func testViewerNameTabEchoKeepsTheDefaultUntilTheOwnerTypes() async throws {
        let model = try await fixture()
        model.preferences.setLanguage(.english)
        let live = model.live
        live.liveHostDraft = draft
        live.liveAudienceDraft = "first comment"
        live.startLiveShow()
        defer { live.stopLiveShow() }
        try await wait { !self.runner.requests.isEmpty }
        let window = mount(LiveRoomView(store: live), model: model)
        defer { window.close() }
        _ = try await focusHost(window)

        func inputField(_ value: String) -> NSTextField? {
            window.contentView?.layoutSubtreeIfNeeded()
            return all(NSTextField.self, in: window.contentView).first { $0.isEditable && $0.stringValue == value }
        }
        let name = try XCTUnwrap(inputField("Viewer"))
        let message = try XCTUnwrap(inputField("first comment"))
        // Follow the window's real Tab chain without sending events to other windows.
        let host = try XCTUnwrap(inputField(draft))
        window.recalculateKeyViewLoop()
        window.selectKeyView(following: host)
        try await wait { name.currentEditor() != nil }
        XCTAssertTrue(window.firstResponder === name.currentEditor())
        // Give SwiftUI time to propagate a focus echo while the editor is active.
        try await Task.sleep(for: .milliseconds(100))
        window.selectKeyView(following: name)
        try await wait { message.currentEditor() != nil }
        XCTAssertNil(name.currentEditor())
        live.enqueueLiveAudienceMessage()
        let store = try XCTUnwrap(model.archiveStore.persistence)
        let saved = try XCTUnwrap(try store.load().rooms.first(where: \.isLiveRoom))
        let first = try XCTUnwrap(saved.entries.first { $0.speaker == .user })
        XCTAssertEqual(first.displayName, "觀眾 · 觀眾")
        XCTAssertEqual(first.liveSpeaker(language: .english), "Viewer")
        XCTAssertEqual(first.body, "first comment")
        model.preferences.setLanguage(.zhTW)
        XCTAssertEqual(live.liveAudienceName, "觀眾")
        model.preferences.setLanguage(.english)

        name.selectText(nil)
        let editor = try XCTUnwrap(name.currentEditor() as? NSTextView)
        editor.insertText("New name", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try await wait { live.liveAudienceName == "New name" }
        window.selectKeyView(following: name)
        model.preferences.setLanguage(.zhTW)
        XCTAssertEqual(live.liveAudienceName, "New name")
        live.liveAudienceDraft = "second comment"
        live.enqueueLiveAudienceMessage()
        let reopened = try XCTUnwrap(try store.load().rooms.first(where: \.isLiveRoom))
        XCTAssertEqual(reopened.entries.filter { $0.speaker == .user }.map(\.displayName), ["觀眾 · 觀眾", "觀眾 · New name"])
    }

    func testLiveHostReservesTheFirstShortcutAcrossAnIMECommit() async throws {
        let model = try await fixture()
        let live = model.live
        live.liveHostDraft = draft
        live.startLiveShow()
        defer { live.stopLiveShow() }
        try await wait { !self.runner.requests.isEmpty }
        let window = mount(LiveRoomView(store: live), model: model)
        defer { window.close() }
        let editor = try await focusHost(window)
        try await commandThenCommit(editor, in: window)
        XCTAssertEqual(live.liveHostDraft, confirmed)
        XCTAssertEqual(live.liveRoom?.entries.filter { $0.speaker == .user }.count, 0)
        try sendAgain(window)
        try await wait { live.liveHostDraft.isEmpty }
        XCTAssertEqual(live.liveRoom?.entries.filter { $0.speaker == .user }.map(\.body), [confirmed])
    }

    func testStillMarkedTextIsConfirmedOnceAndRepeatsCannotSend() async throws {
        let model = try await fixture()
        let window = mount(RoomView(store: model.lounge), model: model)
        defer { window.close() }
        let editor = try await focusDraft(window)
        mark(editor)
        let shortcut = try XCTUnwrap(input(in: window.contentView)).shortcut
        XCTAssertNil(try shortcut.filter(key(window, .keyDown, 36)))
        XCTAssertFalse(editor.hasMarkedText())
        XCTAssertEqual(editor.string, "注音ㄋㄧ")
        XCTAssertEqual(model.lounge.roomDraft, "注音ㄋㄧ")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(try shortcut.filter(key(window, .keyDown, 36, repeated: true)))
        XCTAssertTrue(runner.requests.isEmpty)
        // The next distinct Return also works while the same Command is held.
        route(try key(window, .keyDown, 36), in: window)
        try await wait { !self.runner.requests.isEmpty }
        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertTrue(runner.requests[0].prompt.contains("注音ㄋㄧ"))
    }

    // Send the keypad's actual character, not the main keyboard's carriage return.
    private func keypad(_ window: NSWindow, repeated: Bool = false) throws -> NSEvent {
        try key(window, .keyDown, 76, flags: [.command, .numericPad], repeated: repeated)
    }

    private func confirmWithKeypad(_ editor: NSTextView, in window: NSWindow, command: UInt16) async throws {
        mark(editor)
        route(try key(window, .flagsChanged, command), in: window)
        editor.insertText(confirmed, replacementRange: editor.markedRange())
        try await Task.sleep(for: .milliseconds(100))
        route(try keypad(window), in: window)
        route(try keypad(window, repeated: true), in: window)
        route(try key(window, .keyUp, 76, flags: [.command, .numericPad]), in: window)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(editor.string, confirmed)
        XCTAssertFalse(editor.hasMarkedText())
    }

    func testDeskKeypadSendsExactlyOneConfirmedDraft() async throws {
        let model = try await fixture()
        let window = mount(ChatView(agent: .codex, store: model.desk, memberLife: model.memberLife), model: model)
        defer { window.close() }
        let editor = try await focusDraft(window)
        try await confirmWithKeypad(editor, in: window, command: 55)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(model.desk.chatDrafts[.codex], confirmed)
        route(try keypad(window), in: window)
        try await wait { !self.runner.requests.isEmpty }
        XCTAssertEqual(runner.requests.map(\.agent), [.codex])
        XCTAssertTrue(try XCTUnwrap(runner.requests.first).prompt.contains(confirmed))
        XCTAssertEqual(model.desk.messages(for: .codex).filter { $0.role == .user }.map(\.body), [confirmed])
    }

    func testLoungeKeypadSendsExactlyOneConfirmedDraft() async throws {
        let model = try await fixture()
        let window = mount(RoomView(store: model.lounge), model: model)
        defer { window.close() }
        let editor = try await focusDraft(window)
        try await confirmWithKeypad(editor, in: window, command: 54)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(model.lounge.roomDraft, confirmed)
        route(try keypad(window), in: window)
        try await wait { !self.runner.requests.isEmpty }
        XCTAssertEqual(runner.requests.map(\.agent), [.codex])
        XCTAssertTrue(try XCTUnwrap(runner.requests.first).prompt.contains(confirmed))
        XCTAssertEqual(model.lounge.roomEntries().filter { $0.speaker == .user }.map(\.body), [confirmed])
    }

    func testLiveHostKeypadSendsExactlyOneConfirmedInterjection() async throws {
        let model = try await fixture()
        let live = model.live
        live.liveHostDraft = draft
        live.startLiveShow()
        defer { live.stopLiveShow() }
        try await wait { !self.runner.requests.isEmpty }
        let window = mount(LiveRoomView(store: live), model: model)
        defer { window.close() }
        let editor = try await focusHost(window)
        try await confirmWithKeypad(editor, in: window, command: 54)
        XCTAssertEqual(live.liveHostDraft, confirmed)
        XCTAssertEqual(live.liveRoom?.entries.filter { $0.speaker == .user }.count, 0)
        route(try keypad(window), in: window)
        try await wait { live.liveHostDraft.isEmpty }
        XCTAssertEqual(live.liveRoom?.entries.filter { $0.speaker == .user }.map(\.body), [confirmed])
    }

    func testKeypadOnAnAlreadyConfirmedDraftDoesNotNeedAnExtraPress() async throws {
        let model = try await fixture()
        model.desk.chatDrafts[.codex] = confirmed
        let window = mount(ChatView(agent: .codex, store: model.desk, memberLife: model.memberLife), model: model)
        defer { window.close() }
        let editor = try await focusDraft(window)
        XCTAssertEqual(editor.string, confirmed)
        route(try key(window, .flagsChanged, 54), in: window)
        route(try keypad(window), in: window)
        try await wait { !self.runner.requests.isEmpty }
        XCTAssertEqual(runner.requests.map(\.agent), [.codex])
        XCTAssertEqual(model.desk.messages(for: .codex).filter { $0.role == .user }.map(\.body), [confirmed])
    }

    func testKeypadConversionIsLimitedToAnEditableSendFieldAndCommandAlone() async throws {
        let model = try await fixture()
        let window = mount(RoomView(store: model.lounge), model: model)
        defer { window.close() }
        let editor = try await focusDraft(window)
        let shortcut = try XCTUnwrap(input(in: window.contentView)).shortcut
        let enter = try keypad(window)
        XCTAssertEqual(enter.charactersIgnoringModifiers, "\u{3}")
        let send = try XCTUnwrap(shortcut.filter(enter))
        XCTAssertEqual(send.keyCode, 36)
        XCTAssertEqual(send.characters, "\r")
        XCTAssertEqual(send.charactersIgnoringModifiers, "\r")
        XCTAssertEqual(send.modifierFlags.intersection(.deviceIndependentFlagsMask), .command)
        XCTAssertEqual(send.windowNumber, window.windowNumber)
        XCTAssertNil(try shortcut.filter(keypad(window, repeated: true)))
        for additional: NSEvent.ModifierFlags in [[], .shift, .option, .control] {
            let flags: NSEvent.ModifierFlags = additional.isEmpty ? [.numericPad] : [.numericPad, .command, additional]
            let other = try key(window, .keyDown, 76, flags: flags)
            XCTAssertTrue(shortcut.filter(other) === other)
        }
        editor.isEditable = false
        XCTAssertTrue(shortcut.filter(enter) === enter)
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testRightCommandAndKeypadEnterRespectCompositionAndUnrelatedKeysReset() async throws {
        let model = try await fixture()
        let window = mount(RoomView(store: model.lounge), model: model)
        defer { window.close() }
        let editor = try await focusDraft(window)
        let shortcut = try XCTUnwrap(input(in: window.contentView)).shortcut
        func begin() throws {
            mark(editor)
            XCTAssertNotNil(try shortcut.filter(key(window, .flagsChanged, 54)))
            editor.insertText(confirmed, replacementRange: editor.markedRange())
        }
        try begin()
        let enter = try key(window, .keyDown, 76, flags: [.command, .numericPad])
        XCTAssertNil(shortcut.filter(enter))
        XCTAssertNotNil(shortcut.filter(enter))
        for other in [try key(window, .flagsChanged, 54, flags: []),
                      try key(window, .keyDown, 8),
                      try key(window, .keyDown, 36, flags: [.command, .shift]),
                      try key(window, .keyDown, 36, flags: [])] {
            try begin()
            XCTAssertTrue(shortcut.filter(other) === other)
            XCTAssertNotNil(shortcut.filter(enter))
        }
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testReservationDoesNotFollowFocusWindowsOrDraftReplacement() async throws {
        let model = try await fixture()
        let window = mount(RoomView(store: model.lounge), model: model)
        defer { window.close() }
        let other = mount(Text("other"), model: model)
        defer { other.close() }
        let editor = try await focusDraft(window)
        let shortcut = try XCTUnwrap(input(in: window.contentView)).shortcut
        func begin() throws {
            mark(editor)
            route(try key(window, .flagsChanged, 55), in: window)
            editor.insertText(confirmed, replacementRange: editor.markedRange())
        }
        let enter = try key(window, .keyDown, 36)
        try begin()
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertNotNil(shortcut.filter(enter))
        try begin()
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertNotNil(shortcut.filter(enter))
        try begin()
        XCTAssertNotNil(try shortcut.filter(key(other, .keyDown, 36)))
        try begin()
        model.lounge.roomDraft = "新草稿"
        try await wait { editor.string == "新草稿" }
        XCTAssertNotNil(shortcut.filter(enter))
    }

    func testCommandAfterCommitSendsImmediatelyAndClickCancelsReservation() async throws {
        let model = try await fixture()
        let window = mount(RoomView(store: model.lounge), model: model)
        defer { window.close() }
        let editor = try await focusDraft(window)
        mark(editor)
        route(try key(window, .flagsChanged, 55), in: window)
        editor.insertText(confirmed, replacementRange: editor.markedRange())
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let shortcut = try XCTUnwrap(input(in: window.contentView)).shortcut
        XCTAssertTrue(shortcut.filter(down) === down)
        XCTAssertNotNil(try shortcut.filter(key(window, .keyDown, 36)))
        try await Task.sleep(for: .milliseconds(100))
        route(try key(window, .flagsChanged, 55), in: window)
        route(try key(window, .keyDown, 36), in: window)
        try await wait { !self.runner.requests.isEmpty }
        XCTAssertEqual(runner.requests.count, 1)
    }

    func testHostPlainReturnAndAudienceEditorRemainIndependent() async throws {
        let model = try await fixture()
        let live = model.live
        live.liveHostDraft = draft
        live.liveAudienceDraft = "觀眾內容"
        live.startLiveShow()
        defer { live.stopLiveShow() }
        try await wait { !self.runner.requests.isEmpty }
        let window = mount(LiveRoomView(store: live), model: model)
        defer { window.close() }
        let editor = try await focusHost(window)
        let field = try XCTUnwrap(input(in: window.contentView) as? LiveHostField.Field)
        let newline = #selector(NSResponder.insertNewline(_:))
        mark(editor)
        XCTAssertTrue(field.control(field, textView: editor, doCommandBy: newline))
        XCTAssertTrue(live.liveRoom?.entries.filter { $0.speaker == .user }.isEmpty == true)
        editor.insertText(confirmed, replacementRange: editor.markedRange())
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(field.control(field, textView: editor, doCommandBy: newline))
        try await wait { live.liveHostDraft.isEmpty && editor.string.isEmpty }
        XCTAssertEqual(live.liveRoom?.entries.filter { $0.speaker == .user }.map(\.body), [confirmed])
        live.liveHostDraft = "另一段主持人的稿子"
        try await wait { field.stringValue == "另一段主持人的稿子" }
        let viewer = try XCTUnwrap(all(NSTextField.self, in: window.contentView).first { $0.stringValue == "觀眾內容" })
        viewer.selectText(nil)
        let shared = try XCTUnwrap(viewer.currentEditor() as? NSTextView)
        mark(shared)
        let event = try key(window, .keyDown, 36)
        XCTAssertTrue(field.shortcut.filter(event) === event)
        XCTAssertTrue(shared.hasMarkedText())
        try await Task.sleep(for: .milliseconds(100))
        _ = window.performKeyEquivalent(with: event)
        let pad = try keypad(window)
        XCTAssertTrue(field.shortcut.filter(pad) === pad)
        _ = window.performKeyEquivalent(with: pad)
        XCTAssertEqual(live.liveHostDraft, "另一段主持人的稿子")
        XCTAssertEqual(live.liveRoom?.entries.filter { $0.speaker == .user }.map(\.body), [confirmed])
    }

    func testHostStillMarkedDoesNotInterjectAndTheFollowingShortcutSendsOnlyOnce() async throws {
        let model = try await fixture()
        let live = model.live
        live.liveHostDraft = draft
        live.startLiveShow()
        defer { live.stopLiveShow() }
        try await wait { !self.runner.requests.isEmpty }
        let window = mount(LiveRoomView(store: live), model: model)
        defer { window.close() }
        let editor = try await focusHost(window)
        mark(editor)
        try await Task.sleep(for: .milliseconds(100))
        _ = window.performKeyEquivalent(with: try key(window, .keyDown, 36))
        XCTAssertEqual(live.liveRoom?.entries.filter { $0.speaker == .user }.count, 0)
        route(try key(window, .flagsChanged, 55), in: window)
        route(try key(window, .keyDown, 36), in: window)
        XCTAssertFalse(editor.hasMarkedText())
        XCTAssertEqual(live.liveHostDraft, "注音ㄋㄧ")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(live.liveRoom?.entries.filter { $0.speaker == .user }.count, 0)
        try sendAgain(window)
        try await wait { live.liveHostDraft.isEmpty && editor.string.isEmpty }
        XCTAssertEqual(live.liveRoom?.entries.filter { $0.speaker == .user }.map(\.body), ["注音ㄋㄧ"])
    }

    func testOldControlTeardownCannotDisarmTheCurrentHost() throws {
        _ = NSApplication.shared
        let shortcut = CompositionShortcut()
        let old = LiveHostField.Field(shortcut: shortcut)
        let next = LiveHostField.Field(shortcut: shortcut)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = next
        defer { window.close() }
        shortcut.attach(to: old)
        shortcut.attach(to: next)
        next.selectText(nil)
        let editor = try XCTUnwrap(next.editingView)
        mark(editor)
        LiveHostField.dismantleNSView(old, coordinator: ())
        XCTAssertTrue(shortcut.hasMarkedText)
        LiveHostField.dismantleNSView(next, coordinator: ())
        XCTAssertFalse(shortcut.hasMarkedText)
        XCTAssertNotNil(try shortcut.filter(key(window, .keyDown, 36)))
    }

    func testOtherDraftEditorsKeepTheirExistingReturnBehavior() async throws {
        let model = try await fixture()
        let view = DraftEditor(target: "notes", text: "notes") { _, _ in }
        let window = mount(view, model: model)
        defer { window.close() }
        let editor = try await focusDraft(window)
        mark(editor)
        let shortcut = try XCTUnwrap(input(in: window.contentView)).shortcut
        XCTAssertNotNil(try shortcut.filter(key(window, .keyDown, 36)))
        let enter = try keypad(window)
        XCTAssertTrue(shortcut.filter(enter) === enter)
        XCTAssertTrue(editor.hasMarkedText())
    }

    // On the installed Mac the IME sometimes removed the mark a few milliseconds
    // before Command's flagsChanged. The preceding typing keyUp was still marked.
    private func precommit(_ editor: NSTextView, window: NSWindow) async throws {
        mark(editor)
        let typingKey = try key(window, .keyUp, 20, flags: [])
        route(typingKey, in: window)
        editor.insertText(confirmed, replacementRange: editor.markedRange())
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(editor.hasMarkedText())
        XCTAssertEqual(editor.string, confirmed)
    }

    private func verifyFirstAndSecond(_ editor: NSTextView, window: NSWindow, draft: () -> String?,
                                      posts: () -> [String]) async throws {
        try await precommit(editor, window: window)
        route(try key(window, .flagsChanged, 55), in: window)
        route(try key(window, .keyDown, 36), in: window)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(posts().isEmpty)
        XCTAssertEqual(draft(), confirmed)
        try sendAgain(window)
        try await wait { !posts().isEmpty }
        XCTAssertEqual(posts(), [confirmed])
    }

    func testDeskPreservesTheLastMarkedKeyUpUntilCommandArrives() async throws {
        let model = try await fixture()
        let window = mount(ChatView(agent: .codex, store: model.desk, memberLife: model.memberLife), model: model)
        defer { window.close() }
        let editor = try await focusDraft(window)
        try await verifyFirstAndSecond(editor, window: window, draft: { model.desk.chatDrafts[.codex] }) {
            model.desk.messages(for: .codex).filter { $0.role == .user }.map(\.body)
        }
    }

    func testLoungePreservesTheLastMarkedKeyUpUntilCommandArrives() async throws {
        let model = try await fixture()
        let window = mount(RoomView(store: model.lounge), model: model)
        defer { window.close() }
        let editor = try await focusDraft(window)
        try await verifyFirstAndSecond(editor, window: window, draft: { model.lounge.roomDraft }) {
            model.lounge.roomEntries().filter { $0.speaker == .user }.map(\.body)
        }
    }

    func testHostPreservesTheLastMarkedKeyUpUntilCommandArrives() async throws {
        let model = try await fixture()
        let live = model.live
        live.liveHostDraft = draft
        live.startLiveShow()
        defer { live.stopLiveShow() }
        try await wait { !self.runner.requests.isEmpty }
        let window = mount(LiveRoomView(store: live), model: model)
        defer { window.close() }
        let editor = try await focusHost(window)
        try await verifyFirstAndSecond(editor, window: window, draft: { live.liveHostDraft }) {
            live.liveRoom?.entries.filter { $0.speaker == .user }.map(\.body) ?? []
        }
    }

    func testIndependentConfirmationBetweenMarkedKeyUpAndCommandStillSends() async throws {
        let model = try await fixture()
        let window = mount(RoomView(store: model.lounge), model: model)
        defer { window.close() }
        let editor = try await focusDraft(window)
        mark(editor)
        route(try key(window, .keyUp, 20, flags: []), in: window)
        route(try key(window, .keyDown, 36, flags: []), in: window)
        editor.insertText(confirmed, replacementRange: editor.markedRange())
        route(try key(window, .keyUp, 36, flags: []), in: window)
        try await Task.sleep(for: .milliseconds(100))
        route(try key(window, .flagsChanged, 55), in: window)
        route(try key(window, .keyDown, 36), in: window)
        try await wait { !self.runner.requests.isEmpty }
        XCTAssertEqual(runner.requests.count, 1)
    }

    // Emulate an input method that finalizes its pending text when its
    // conversion session ends. No product code should deduplicate user text.
    private final class FinishingContext: NSTextInputContext {
        var finish: (() -> Void)?
        override func discardMarkedText() {
            let action = finish
            finish = nil
            action?()
        }
    }

    private final class FinishingEditor: NSTextView, CommandReturnInput {
        let shortcut = CompositionShortcut()
        var editingView: NSTextView? { self }
        var conversion: FinishingContext?
        override var inputContext: NSTextInputContext? { conversion ?? super.inputContext }
        var published = ""
        private(set) var publicationCount = 0
        func publishInput() {
            publicationCount += 1
            published = string
        }
    }

    // Stop synthetic clicks at the window, after AppKit's local monitors and
    // before NSTextView can track a drag or open a contextual menu.
    private final class ShortcutWindow: NSWindow {
        private(set) var clicks: [NSEvent.EventType] = []

        override func sendEvent(_ event: NSEvent) {
            switch event.type {
            case .leftMouseDown, .rightMouseDown: clicks.append(event.type)
            default: super.sendEvent(event)
            }
        }
    }

    private func withFinishingEditor(_ test: (ShortcutWindow, FinishingEditor, FinishingContext) throws -> Void) throws {
        _ = NSApplication.shared
        let window = ShortcutWindow(contentRect: .init(x: 0, y: 0, width: 400, height: 120),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let editor = FinishingEditor(frame: try XCTUnwrap(window.contentView).bounds)
        window.contentView = editor
        XCTAssertTrue(window.makeFirstResponder(editor))
        editor.shortcut.attach(to: editor)
        defer {
            editor.conversion = nil
            editor.shortcut.detach()
            window.close()
        }
        editor.string = "稿子３結尾"
        editor.setMarkedText("３", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: 3, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(editor.string, "稿子３３結尾")
        let conversion = FinishingContext(client: editor)
        editor.conversion = conversion
        try test(window, editor, conversion)
    }

    // XCTest has no key window. AppKit still forwards unconsumed shortcuts to
    // the main menu. A second local monitor would run in an unspecified order.
    private final class ShortcutMenu: NSMenu {
        var targetWindowNumber = 0
        private(set) var deliveryCount = 0

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.windowNumber == targetWindowNumber, event.type == .keyDown,
                  event.keyCode == 36, event.modifierFlags.contains(.command) else { return false }
            deliveryCount += 1
            return true
        }
    }

    private func withShortcutMenu(_ test: (ShortcutWindow, FinishingEditor, ShortcutMenu) throws -> Void) throws {
        try withFinishingEditor { window, editor, _ in
            let app = NSApplication.shared
            let original = app.mainMenu
            let menu = ShortcutMenu(title: "Shortcut test")
            menu.targetWindowNumber = window.windowNumber
            app.mainMenu = menu
            defer { app.mainMenu = original }
            try test(window, editor, menu)
        }
    }

    func testLocalMonitorInterceptsOnlyTheComposingShortcutAndDetaches() throws {
        try withShortcutMenu { window, editor, menu in
            let app = NSApplication.shared
            app.sendEvent(try key(window, .flagsChanged, 55))
            editor.insertText("你", replacementRange: editor.markedRange())
            let confirmed = "稿子３你結尾"
            XCTAssertFalse(editor.hasMarkedText())
            XCTAssertEqual(editor.publicationCount, 0)
            app.sendEvent(try key(window, .keyDown, 36))
            XCTAssertEqual(menu.deliveryCount, 0)
            XCTAssertEqual(editor.string, confirmed)
            XCTAssertEqual(editor.published, confirmed)
            XCTAssertEqual(editor.publicationCount, 1)

            app.sendEvent(try key(window, .keyUp, 36))
            app.sendEvent(try key(window, .flagsChanged, 55, flags: []))
            app.sendEvent(try key(window, .flagsChanged, 55))
            app.sendEvent(try key(window, .keyDown, 36))
            XCTAssertEqual(menu.deliveryCount, 1)
            XCTAssertEqual(editor.string, confirmed)
            XCTAssertEqual(editor.publicationCount, 1)

            editor.shortcut.detach()
            mark(editor)
            app.sendEvent(try key(window, .keyDown, 36))
            XCTAssertTrue(editor.hasMarkedText())
            XCTAssertEqual(menu.deliveryCount, 2)
            XCTAssertEqual(editor.string, "注音ㄋㄧ")
            XCTAssertEqual(editor.publicationCount, 1)
        }
    }

    func testKeypadThroughLocalMonitorOnlyDeliversAfterConfirmation() throws {
        try withShortcutMenu { window, editor, menu in
            let app = NSApplication.shared
            app.sendEvent(try key(window, .flagsChanged, 54))
            app.sendEvent(try keypad(window))
            XCTAssertFalse(editor.hasMarkedText())
            XCTAssertEqual(editor.publicationCount, 1)
            XCTAssertEqual(menu.deliveryCount, 0)
            app.sendEvent(try keypad(window, repeated: true))
            XCTAssertEqual(menu.deliveryCount, 0)
            app.sendEvent(try key(window, .keyUp, 76, flags: [.command, .numericPad]))
            app.sendEvent(try keypad(window))
            XCTAssertEqual(menu.deliveryCount, 1)
        }
    }

    func testLocalMonitorRemembersMarkedKeyUpWhenTheIMECommitsBeforeCommand() throws {
        try withShortcutMenu { window, editor, menu in
            let app = NSApplication.shared
            app.sendEvent(try key(window, .keyUp, 20, flags: []))
            editor.insertText("你", replacementRange: editor.markedRange())
            let confirmed = "稿子３你結尾"
            XCTAssertFalse(editor.hasMarkedText())
            app.sendEvent(try key(window, .flagsChanged, 55))
            app.sendEvent(try key(window, .keyDown, 36))
            XCTAssertEqual(menu.deliveryCount, 0)
            XCTAssertEqual(editor.string, confirmed)
            XCTAssertEqual(editor.published, confirmed)
            XCTAssertEqual(editor.publicationCount, 1)
        }
    }

    private func verifyClickReleasesShortcut(_ button: NSEvent.EventType) throws {
        try withShortcutMenu { window, editor, menu in
            let app = NSApplication.shared
            app.sendEvent(try key(window, .keyUp, 20, flags: []))
            editor.insertText("你", replacementRange: editor.markedRange())
            XCTAssertFalse(editor.hasMarkedText())

            // Same sequence as the early-commit test, with one intervening click.
            let point = editor.convert(NSPoint(x: editor.bounds.midX, y: editor.bounds.midY), to: nil)
            let down = try XCTUnwrap(NSEvent.mouseEvent(with: button, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            app.sendEvent(down)
            XCTAssertEqual(window.clicks, [button])
            XCTAssertTrue(window.firstResponder === editor)
            XCTAssertFalse(window.isVisible)
            XCTAssertEqual(menu.deliveryCount, 0)
            XCTAssertEqual(editor.publicationCount, 0)

            app.sendEvent(try key(window, .flagsChanged, 55))
            app.sendEvent(try key(window, .keyDown, 36))
            XCTAssertEqual(menu.deliveryCount, 1)
            XCTAssertEqual(editor.string, "稿子３你結尾")
            XCTAssertEqual(editor.publicationCount, 0)
        }
    }

    func testLocalMonitorReleasesShortcutOnLeftMouseDown() throws {
        try verifyClickReleasesShortcut(.leftMouseDown)
    }

    func testLocalMonitorReleasesShortcutOnRightMouseDown() throws {
        try verifyClickReleasesShortcut(.rightMouseDown)
    }

    func testAnEarlyCommitEndsThePendingConversionBeforeTheNextKey() throws {
        try withFinishingEditor { window, editor, conversion in
            let shortcut = editor.shortcut
            _ = shortcut.filter(try key(window, .keyUp, 20, flags: []))
            editor.insertText("３", replacementRange: editor.markedRange())
            XCTAssertFalse(editor.hasMarkedText())
            var pending = true
            conversion.finish = { pending = false }
            _ = shortcut.filter(try key(window, .flagsChanged, 55))
            XCTAssertNil(shortcut.filter(try key(window, .keyDown, 36)))
            XCTAssertFalse(pending)
            XCTAssertEqual(editor.published, "稿子３３結尾")
            _ = shortcut.filter(try key(window, .flagsChanged, 55, flags: []))
            conversion.finish = { XCTFail("An independent shortcut must leave the input context alone") }
            XCTAssertNotNil(shortcut.filter(try key(window, .keyDown, 36)))
        }
    }

    func testFinalInputMethodCommitReplacesOnlyTheMarkedRange() throws {
        try withFinishingEditor { window, editor, conversion in
            var completions = 0
            conversion.finish = {
                completions += 1
                editor.insertText("３", replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            XCTAssertNil(editor.shortcut.filter(try key(window, .keyDown, 36)))
            XCTAssertEqual(completions, 1)
            XCTAssertFalse(editor.hasMarkedText())
            XCTAssertEqual(editor.string, "稿子３３結尾")
            XCTAssertEqual(editor.published, "稿子３３結尾")
            XCTAssertNotNil(editor.shortcut.filter(try key(window, .keyDown, 36)))
        }
    }
}
