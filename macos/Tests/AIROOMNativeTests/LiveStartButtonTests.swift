import AppKit
import SwiftUI
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

/// 「開始直播」看得到的狀態要和 Core 的守門一致。直播間和主持人都已經存在時，
/// 停寫不會讓主持人消失，所以按鈕本身要看存檔狀態。
@MainActor
final class LiveStartButtonTests: XCTestCase {
    /// 從畫面的輔助使用樹讀按鈕，不在產品程式裡加測試用的東西。
    private func startButtonEnabled(_ model: WorkbenchModel) async throws -> Bool {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1_000, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.alphaValue = 0
        let host = NSHostingView(rootView: LiveRoomView(store: model.live).workbenchEnvironment(model))
        window.contentView = host
        window.orderBack(nil)
        // SwiftUI builds its accessibility tree only once somebody asks for it.
        let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        NSApp.accessibilitySetValue(true, forAttribute: attribute)
        defer { NSApp.accessibilitySetValue(false, forAttribute: attribute) }
        defer { window.close() }
        let end = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < end {
            host.layoutSubtreeIfNeeded()
            if let enabled = Self.find("開始直播", in: host) { return enabled }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("The start button is not on the page")
        throw CancellationError()
    }

    /// SwiftUI's nodes answer the accessibility selectors without declaring the protocol.
    private static func find(_ label: String, in element: Any) -> Bool? {
        let node = element as AnyObject
        if node.accessibilityLabel?() == label, let enabled = node.isAccessibilityEnabled?() { return enabled }
        for child in (node.accessibilityChildren?() ?? nil) ?? [] {
            if let match = find(label, in: child) { return match }
        }
        return nil
    }

    func testStartFollowsStorageWhenTheRoomAndItsHostsAlreadyExist() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("live-start-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let disk = try LocalStateStore(root: root, protector: TestStateProtector())
        let hosts: [MemberID] = [.claude, .codex]
        try disk.save(SavedState(settings: NativeSettings(language: .zhTW),
                                 rooms: [TeamRoom(title: "Live", participants: hosts, isLiveRoom: true)],
                                 liveShow: LiveShowSettings(topic: "Topic"), liveStage: LiveStageSettings(agentBodies: false)))
        let backup = try disk.backup()
        let runner = FakeCLIRunner([:])
        let model = WorkbenchModel(store: disk, startsBackgroundWork: false, runner: runner)
        for _ in 0..<500 where !model.lifecycle.host.isLoaded { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.archiveStore.storage, .saved)
        let whenSaved = try await startButtonEnabled(model)
        XCTAssertTrue(whenSaved)

        let primary = root.appendingPathComponent("state.aesgcm")
        try Data("UNREADABLE".utf8).write(to: primary)
        model.restore(from: backup)
        try await assertWaiting(model, hosts: hosts, primary: primary)
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        XCTAssertEqual(model.live.liveRoom?.participants, hosts)
        XCTAssertEqual(model.live.configuration.topic, "Topic")
        let whenMemoryOnly = try await startButtonEnabled(model)
        XCTAssertFalse(whenMemoryOnly)
        model.live.startLiveShow()
        XCTAssertFalse(model.live.liveActive)
        XCTAssertTrue(runner.requests.isEmpty)

        model.restore(from: backup)
        try await assertWaiting(model, hosts: hosts, primary: primary)
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .saved)
        let whenRestored = try await startButtonEnabled(model)
        XCTAssertTrue(whenRestored)
    }

    // Mount the live page alone so an outer confirmation overlay cannot mask an enabled button.
    private func assertWaiting(_ model: WorkbenchModel, hosts: [MemberID], primary: URL,
                               file: StaticString = #filePath, line: UInt = #line) async throws {
        XCTAssertEqual(model.archiveStore.storage, .unavailable, file: file, line: line)
        let copy = try XCTUnwrap(model.lifecycle.host.unverifiedCopy, file: file, line: line)
        XCTAssertEqual(model.live.liveRoom?.participants, hosts, file: file, line: line)
        XCTAssertEqual(model.live.configuration.topic, "Topic", file: file, line: line)
        let enabled = try await startButtonEnabled(model)
        XCTAssertFalse(enabled, "Start enabled while waiting for overwrite", file: file, line: line)
        XCTAssertEqual(model.lifecycle.host.unverifiedCopy, copy, file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: primary), Data("UNREADABLE".utf8), file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: copy), Data("UNREADABLE".utf8), file: file, line: line)
    }
}
