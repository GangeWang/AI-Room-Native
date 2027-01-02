import AppKit
import SwiftUI
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

/// NSWindow belongs exclusively to XCTest. Never request an application activation or a key window.
private final class Quiet541Window: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class WorkbenchLock541: XCTestCase {
    struct Failure: Error, CustomStringConvertible { let description: String }
    private func require(_ value: Bool, _ reason: String) throws {
        if !value {
            print("UI541 failure \(reason)")
            throw Failure(description: reason)
        }
    }
    private func wait(_ label: String, _ predicate: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(6)
        while !predicate() {
            try require(ContinuousClock.now < end, "wait expired \(label)")
            try await Task.sleep(for: .milliseconds(8))
        }
    }
    private func views<T: NSView>(_ type: T.Type, _ root: NSView) -> [T] {
        if let match = root as? T { return [match] }
        return root.subviews.flatMap { views(type, $0) }
    }
    private func button(_ label: String, in item: Any) -> AnyObject? {
        let element = item as AnyObject
        if element.accessibilityRole?() == .button, element.isAccessibilityEnabled?() == true,
           element.accessibilityLabel?() == label { return element }
        for child in (element.accessibilityChildren?() ?? nil) ?? [] {
            if let result = button(label, in: child) { return result }
        }
        return nil
    }
    private func edit(_ field: NSTextView, _ value: String, in window: NSWindow) throws {
        try require(field.isEditable && field.window === window && window.makeFirstResponder(field), "editor unavailable")
        try require(window.firstResponder === field, "local first responder not set")
        field.insertText(value, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
        try require(field.string == value, "text not accepted")
    }

    func testEditNavigateStopAndQuit() async {
        do { try await exercise() }
        catch { XCTFail("UI541 \(error)") }
    }

    private func exercise() async throws {
        let env = ProcessInfo.processInfo.environment
        let fm = FileManager.default
        let base = URL(fileURLWithPath: try XCTUnwrap(env["PROBE541_ROOT"]), isDirectory: true)
        let token = try XCTUnwrap(env["PROBE541_TOKEN"])
        let marker = try Data(contentsOf: base.appendingPathComponent("marker"))
        try require(UUID(uuidString: token) != nil && marker == Data(token.utf8) && base.lastPathComponent == token,
                    "invalid disposable fixture")
        let data = base.appendingPathComponent("data", isDirectory: true)
        try fm.createDirectory(at: data, withIntermediateDirectories: false)
        let protector = TestStateProtector()
        let disk = try LocalStateStore(root: data, protector: protector)
        let alpha = Conversation(agent: .claude, draft: "合成要求 541")
        let beta = Conversation(agent: .codex, draft: "測試乙稿")
        var initial = SavedState(settings: NativeSettings(language: .zhTW), conversations: [alpha, beta])
        for i in initial.members.indices {
            initial.members[i].name = initial.members[i].agent == .claude ? "Desk541A" : "Desk541B"
            initial.members[i].cardHidden = ![MemberID.claude, .codex].contains(initial.members[i].agent)
        }
        try disk.save(initial)
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "never released")), waitsForRelease: true)])
        defer { for request in runner.requests { runner.release(request.id) } }
        _ = NSApplication.shared
        let fixture = WorkbenchFixture(store: disk, runner: runner,
            quotaReader: FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        let model = fixture.model
        let lifecycle = model.lifecycle.host
        try await wait("load") { lifecycle.isLoaded }
        try require(model.archiveStore.storage == .saved, "fixture unavailable")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "Probe541-" + token))
        let host = NSHostingView(rootView: ContentView().workbenchEnvironment(model).defaultAppStorage(defaults))
        let window = Quiet541Window(contentRect: NSRect(x: 0, y: 0, width: 1270, height: 925),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.alphaValue = 0
        window.contentView = host
        let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previous = NSApp.accessibilityAttributeValue(attribute) as? Bool ?? false
        NSApp.accessibilitySetValue(true, forAttribute: attribute)
        window.orderBack(nil)
        defer { NSApp.accessibilitySetValue(previous, forAttribute: attribute); window.close() }

        func localOnly() throws {
            try require(!NSApp.isActive && !window.isKeyWindow && !window.isMainWindow && window.alphaValue == 0, "unexpected focus")
            try require(host.window === window, "detached content")
        }
        func editor(_ value: String) -> NSTextView? {
            host.layoutSubtreeIfNeeded()
            return views(NSTextView.self, host).first { $0.isEditable && !$0.isFieldEditor && $0.string == value }
        }
        func menu() -> NSTableView? {
            host.layoutSubtreeIfNeeded()
            return views(NSTableView.self, host).first { $0.numberOfRows >= 10 }
        }
        try await wait("sidebar") { menu() != nil }
        let sidebar = try XCTUnwrap(menu())
        let visible = model.archiveStore.visibleAgents
        try require(Set(visible) == [.claude, .codex], "unexpected roster")
        func open(_ member: MemberID, draft: String) async throws -> NSTextView {
            // Home is the first row, followed by Team and its visible members.
            let row = try XCTUnwrap(visible.firstIndex(of: member)) + 2
            try localOnly()
            _ = window.makeFirstResponder(sidebar)
            sidebar.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            print("UI541 sidebarSelected \(row) rows \(sidebar.numberOfRows)")
            try await wait("sidebar to \(row)") { sidebar.selectedRow == row && editor(draft) != nil }
            return try XCTUnwrap(editor(draft))
        }
        func press(_ label: String) async throws {
            try await wait("control \(label)") { button(label, in: host) != nil }
            let control = try XCTUnwrap(button(label, in: host))
            _ = try XCTUnwrap(control.accessibilityPerformPress?())
        }
        let fieldA = try await open(.claude, draft: alpha.draft)
        try await press("傳送")
        try await wait("held synthetic request") {
            runner.requests.count == 1 && model.desk.isBusy(.claude) && fieldA.string.isEmpty && button("停止", in: host) != nil
        }
        let request = try XCTUnwrap(runner.requests.first)
        try require(request.agent == .claude && request.prompt.contains(alpha.draft), "wrong fixture request")
        let archive = data.appendingPathComponent("state.aesgcm")
        let prior = try Data(contentsOf: archive)
        try require(!lifecycle.writesPending, "early queue")
        try Data([1]).write(to: base.appendingPathComponent("ready"), options: .withoutOverwriting)
        func exists(_ name: String) -> Bool { fm.fileExists(atPath: base.appendingPathComponent(name).path) }
        try await wait("owner") { exists("held") }
        let clock = ContinuousClock.now
        var marks = [String: Double]()
        func ms() -> Double {
            let d = (ContinuousClock.now - clock).components
            return Double(d.seconds)*1000 + Double(d.attoseconds)/1e15
        }
        func held(_ event: String) throws {
            try localOnly()
            let stamp = ms()
            try require(!exists("releasing") && stamp < 2_000, "operation missed lock \(event)")
            marks[event] = stamp
            print("UI541 \(event) \(Int(stamp)) ms")
        }
        let draftA = "鎖內甲稿 ☕\n先存甲"
        let draftB = "鎖內乙稿"
        let last = "離開前最後編輯 🍊\n仍在等候"
        try edit(fieldA, draftA, in: window)
        try await wait("first edit binding") { model.desk.chatDrafts[.claude] == draftA }
        try held("input")
        try await wait("real draft autosave") { lifecycle.writesPending }
        try held("autosave")
        try await press("停止")
        try await wait("cancellation") { runner.cancellations == [request.id] && !model.desk.isBusy(.claude) }
        try held("stop")
        try require(model.status.message?.hasPrefix("已要求停止 Desk541A") == true, "missing stop notice")
        try await press("確定")
        try await wait("stop notice dismissed") { model.status.message == nil && fieldA.isEditable && sidebar.isEnabled }
        try held("acknowledge")
        let fieldB = try await open(.codex, draft: beta.draft)
        try require(fieldB !== fieldA, "composer did not change")
        try held("navigate")
        try edit(fieldB, draftB, in: window)
        try await wait("second edit binding") { model.desk.chatDrafts[.codex] == draftB }
        try held("secondInput")
        let delegate = AppDelegate()
        delegate.workbench = model
        var replies = [Bool](), activated = false, prompted = false
        var atReply: Data?
        let response = delegate.attemptToQuit(activate: { activated = true }, confirm: { _, _ in
            prompted = true
            return false
        }, reply: { value in
            atReply = try? Data(contentsOf: archive)
            marks["reply"] = ms()
            replies.append(value)
        })
        try require(response == .terminateLater && model.lifecycle.confirmingQuit && lifecycle.writesPending, "quit not deferred")
        try held("quit")
        while ms() < 1_620 { try await Task.sleep(for: .milliseconds(8)) }
        try edit(fieldB, last, in: window)
        try await wait("final edit binding") { model.desk.chatDrafts[.codex] == last }
        try held("lastInput")
        try require(replies.isEmpty && lifecycle.writesPending && model.lifecycle.confirmingQuit, "early reply")
        try require(try Data(contentsOf: archive) == prior, "archive advanced under the lock")
        try await wait("quit callback") { !replies.isEmpty }
        try require(exists("releasing") && replies == [true] && !prompted && !activated, "unexpected exit interaction")
        try require(!lifecycle.writesPending && lifecycle.quitReason == nil && !model.lifecycle.confirmingQuit, "writes outstanding")
        let finished = try Data(contentsOf: archive)
        try require(atReply == finished && finished != prior, "last write not visible in reply")
        let reopened = try LocalStateStore(root: data, protector: protector).load()
        let restoredA = try XCTUnwrap(reopened.conversations.first { $0.id == alpha.id })
        let restoredB = try XCTUnwrap(reopened.conversations.first { $0.id == beta.id })
        try require(restoredA.draft == draftA && restoredB.draft == last, "reopened drafts differ")
        try require(restoredA.messages.last?.delivery == .failed && restoredB.messages.isEmpty, "stopped request status")
        try require(runner.requests.count == 1 && runner.cancellations == [request.id], "unexpected CLI activity")
        try localOnly()
        let encoded = try JSONEncoder().encode(marks)
        try encoded.write(to: base.appendingPathComponent("marks.json"), options: .withoutOverwriting)
        print("UI541 done callback \(Int(ms())) ms, one request cancelled, two drafts reopened")
    }
}
