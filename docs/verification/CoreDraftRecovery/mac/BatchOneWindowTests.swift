import AppKit
import SwiftUI
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative
import AIROOMWording
@MainActor
final class BatchOneWindowTests: XCTestCase {
    func testIsolatedChatView() async throws {
        _ = NSApplication.shared
        for language in [InterfaceLanguage.zhTW, .english] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let store = try LocalStateStore(root: folder, protector: TestStateProtector())
            let snippet = "QA • incomplete / 半段回覆，請保留"
            let half = ChatMessage(role: .assistant, body: snippet, delivery: .inProgress)
            let original = ArchiveText.deskRunning.text(in: .zhTW)
            var topic = Conversation(agent: .codex, messages: [
                ChatMessage(role: .user, body: "QA 01"),
                ChatMessage(role: .assistant, body: original, delivery: .completed),
                ChatMessage(role: .user, body: "QA 02"),
                ChatMessage(role: .assistant, body: original, delivery: .inProgress),
                ChatMessage(role: .user, body: "QA 03"), half
            ], draft: "QA 草稿 / draft 💾")
            topic.sessionID = "old"
            topic.sessionThrough = half.id
            var state = SavedState(conversations: [topic])
            state.settings.language = language
            try store.save(state)
            let runner = FakeCLIRunner([.codex: .init(result: .success(CLIRunResult(text:"unexpected")))])
            let model = WorkbenchModel(store: store, startsBackgroundWork: false, runner: runner,
                                       quotaReader: FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
            for _ in 0..<500 where !model.lifecycle.host.isLoaded { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(model.lifecycle.host.isLoaded)
            let current = try XCTUnwrap(model.lifecycle.host.activeTopic(for: .codex))
            XCTAssertEqual(current.messages.map(\.delivery), [nil,.completed,nil,.interrupted,nil,.interrupted])
            XCTAssertEqual(current.messages.last?.body, snippet)
            XCTAssertFalse(current.canContinueSession)
            let view = ChatView(agent: .codex, store: model.desk, memberLife: model.memberLife)
            let content = NSHostingView(rootView: view.workbenchEnvironment(model))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 860),styleMask: [.titled],backing: .buffered,defer:false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = content
            for _ in 0..<12 {
                content.layoutSubtreeIfNeeded()
                content.displayIfNeeded()
                try await Task.sleep(for:.milliseconds(35))
            }
            let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: rep)
            let data = try XCTUnwrap(rep.representation(using:.png,properties:[:]))
            let target = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["QA_WINDOW_OUT"]))
            try data.write(to: target.appendingPathComponent(language == .english ? "en.png" : "zh.png"))
            XCTAssertTrue(runner.requests.isEmpty)
        }
    }
}
