import AppKit
import Combine
import SwiftUI
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

/// Run only in a disposable test package on a logged-in Mac. No global input events.
@MainActor
final class StoreRefreshCheck: XCTestCase {
    private func settle(_ window: NSWindow) async throws {
        try await Task.sleep(for: .milliseconds(550))
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }

    private func capture(_ window: NSWindow, name: String, folder: URL) throws -> Data {
        let view = try XCTUnwrap(window.contentView)
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: folder.appendingPathComponent(name + ".png"))
        return data
    }

    func testStoreChangesReachMountedPages() async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["AIROOM_VIEW_QA"]))
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("store-refresh-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        let disk = try LocalStateStore(root: root, protector: TestStateProtector())
        let room = TeamRoom(title: "QA Lounge", participants: [.claude, .codex], lounge: LoungeState(style: .meeting))
        let chat = Conversation(agent: .claude, messages: [ChatMessage(role: .assistant, body: "QA-4B")])
        try disk.save(SavedState(settings: NativeSettings(language: .zhTW, userName: "QA"),
                                 conversations: [chat], rooms: [room]))
        let runner = FakeCLIRunner([:])
        let model = WorkbenchModel(store: disk, startsBackgroundWork: false, runner: runner)
        for _ in 0..<300 where !model.lifecycle.host.isLoaded { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.archiveStore.storage, .saved)
        var navigation = 0
        let token = model.objectWillChange.sink { navigation += 1 }
        defer { token.cancel() }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1090, height: 720),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.center()
        defer { window.orderOut(nil); window.close() }
        func check<V: View>(_ page: String, _ view: V) async throws {
            model.preferences.setLanguage(.zhTW)
            let host = NSHostingView(rootView: view.workbenchEnvironment(model)
                .frame(width: 1090, height: 720)
                .background(Color(nsColor: .windowBackgroundColor)))
            host.sizingOptions = []
            window.title = "AI Room QA · 4B · " + page
            window.contentView = host
            window.setContentSize(NSSize(width: 1090, height: 720))
            window.center()
            window.orderFrontRegardless()
            try await settle(window)
            let before = try capture(window, name: page + "-zh", folder: folder)
            model.preferences.setLanguage(.english)
            try await settle(window)
            let after = try capture(window, name: page + "-en", folder: folder)
            XCTAssertEqual(host.bounds.size, NSSize(width: 1090, height: 720))
            XCTAssertTrue(window.contentView === host)
            XCTAssertEqual(model.archiveStore.archive.settings.language, .english)
            XCTAssertTrue(before != after, page)
            XCTAssertEqual(navigation, 0)
            print("4B_QA \(page) \(before.count) \(after.count) mounted=\(host.window === window)")
        }

        try await check("01-desk", ChatView(agent: .claude, store: model.desk, memberLife: model.memberLife))
        try await check("02-lounge", RoomView(store: model.lounge))
        try await check("03-roundtable", RoundtableView(store: model.roundtable))
        try await check("04-schedule", AutomationView(store: model.automation))
        try await check("05-projects", ProjectRoomView(store: model.projectFlow, legacyProjects: model.legacyProjects))
        try await check("06-command", CommandRoomView(store: model.commandRoom))
        try await check("07-live", LiveRoomView(store: model.live))
        try await check("08-settings", SettingsView())
        try await check("09-members", MembersView())
        try await check("10-quota", StudioQuotaView(store: model.quotas))
        try await check("11-attention", StudioAttentionView(onOpen: { _ in }))
        try await check("12-updates", UpdateSettingsPanel())
        try await check("13-menu", VStack { StudioMenuBar() })
        let idle = try capture(window, name: "13-menu-idle", folder: folder)
        model.activity.state.busyAgents.insert(.claude)
        try await settle(window)
        let working = try capture(window, name: "13-menu-working", folder: folder)
        XCTAssertTrue(idle != working)
        model.activity.state.busyAgents.remove(.claude)

        try await check("14-root", ContentView())
        model.activity.state.busyAgents.insert(.claude)
        try await settle(window)
        _ = try capture(window, name: "14-root-working", folder: folder)
        model.activity.state.busyAgents.remove(.claude)
        try await settle(window)
        XCTAssertEqual(navigation, 0)
        model.settingsRequest += 1
        try await settle(window)
        _ = try capture(window, name: "15-settings-command", folder: folder)
        XCTAssertEqual(navigation, 1)
        XCTAssertTrue(runner.requests.isEmpty)
    }
}
