import AppKit
import SwiftUI
import XCTest
import AIROOMCore
@testable import AIROOMNative

/// Mount real SwiftUI roots in CI without screenshots, external accounts or the user's archive.
@MainActor
final class WorkbenchEnvironmentTests: XCTestCase {
    private func loaded() async throws -> WorkbenchModel {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("workbench-ui-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let disk = try LocalStateStore(root: root, protector: TestStateProtector())
        try disk.save(SavedState(settings: NativeSettings(language: .zhTW)))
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
