import AIROOMCore
import AIROOMWording
import AppKit
import XCTest
@testable import AIROOMNative

@MainActor
final class ProjectDeletionConfirmationTests: XCTestCase {
    func testLongNoticesStaySelectableAndAnEmptyNoticeAddsNoWarning() throws {
        for language in [InterfaceLanguage.zhTW, .english] {
            let english = language == .english
            let ordinary = ProjectDeletionConfirmation.alert(title: "A", notice: "", language: language)
            XCTAssertNil(ordinary.accessoryView)
            XCTAssertEqual(ordinary.messageText, english ? "Delete the record of “A”?" : "刪除「A」的紀錄？")
            XCTAssertTrue(ordinary.informativeText.contains(english ? "The original folder stays untouched" : "原始資料夾不受影響"))
            let notice = (1...60).map { "/\(String(repeating: "資料夾", count: 40))/round-recovery/\($0)" }.joined(separator: "\n")
            let prompt = ProjectDeletionConfirmation.alert(title: "B", notice: notice, language: language)
            prompt.layout()
            prompt.window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertNil(prompt.window.defaultButtonCell)
            XCTAssertTrue(prompt.window.initialFirstResponder === prompt.buttons[0])
            XCTAssertEqual(prompt.buttons.map(\.title), english ? ["Cancel", "Delete"] : ["取消", "刪除"])
            XCTAssertEqual(prompt.buttons[0].keyEquivalent, "\u{1b}")
            XCTAssertTrue(prompt.buttons[1].hasDestructiveAction)
            let scroll = try XCTUnwrap(prompt.accessoryView as? NSScrollView)
            let text = try XCTUnwrap(scroll.documentView as? NSTextView)
            XCTAssertTrue(scroll.hasVerticalScroller)
            XCTAssertTrue(text.isSelectable)
            XCTAssertFalse(text.isEditable)
            XCTAssertEqual(text.string, notice)
            text.scrollRangeToVisible(NSRange(location: (notice as NSString).length - 1, length: 1))
            XCTAssertGreaterThan(scroll.contentView.bounds.minY, 0)
        }
    }

    func testCancelAndChangedProjectCannotDeleteAndConfirmationLeavesTheBackup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("round-recovery/\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original", isDirectory: true)
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
        let project = ProjectFlow(title: "A", folder: original.path, members: [.claude, .codex])
        let persistence = try LocalStateStore(root: root, protector: TestStateProtector())
        try persistence.save(SavedState(projectFlows: [project]))
        let index = Data("""
        {"project":"\(project.id)","round":"\(UUID())","files":[{"path":"private.txt","saved":"before-0"}]}
        """.utf8)
        try index.write(to: folder.appendingPathComponent("files.json"))
        let file = folder.appendingPathComponent("before-0")
        let data = Data("draft 🍵".utf8)
        try data.write(to: file)
        let fixture = WorkbenchFixture(store: persistence, runner: FakeCLIRunner([:]))
        let deadline = ContinuousClock.now + .seconds(10)
        while !fixture.model.lifecycle.host.isLoaded {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
        let store = fixture.model.projectFlow
        let flow = try XCTUnwrap(store.flows.first)
        var prompts = 0
        ProjectDeletionConfirmation.request(flow, in: store) { alert in
            prompts += 1
            let text = (alert.accessoryView as? NSScrollView)?.documentView as? NSTextView
            XCTAssertTrue(text?.string.contains("\(folder.path)\n\(data.count + index.count) ") == true, text?.string ?? "")
            return .alertFirstButtonReturn
        }
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(try persistence.load().projectFlows.map(\.id), [project.id])
        XCTAssertEqual(try Data(contentsOf: file), data)
        ProjectDeletionConfirmation.request(flow, in: store) { _ in
            prompts += 1
            fixture.state.archive.projectFlows[0].title = "B"
            return .alertSecondButtonReturn
        }
        XCTAssertEqual(store.flows.first?.title, "B")
        ProjectDeletionConfirmation.request(flow, in: store) { _ in
            XCTFail("A stale menu must not replace the current prompt.")
            return .alertFirstButtonReturn
        }
        let changed = try XCTUnwrap(store.flows.first)
        let marker = Data(repeating: 7, count: 32)
        try marker.write(to: folder.appendingPathComponent("complete"))
        ProjectDeletionConfirmation.request(changed, in: store) { alert in
            prompts += 1
            XCTAssertTrue(alert.messageText.contains("B"))
            let text = (alert.accessoryView as? NSScrollView)?.documentView as? NSTextView
            XCTAssertTrue(text?.string.contains("\(folder.path)\n\(data.count + index.count + marker.count) ") == true)
            return .alertSecondButtonReturn
        }
        XCTAssertEqual(prompts, 3)
        XCTAssertTrue(try persistence.load().projectFlows.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), data)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("files.json")), index)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("complete")), marker)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: original.path).isEmpty)
    }

    func testSizesBeyondTheTotalRangeKeepTheirIndividualByteCounts() {
        let words = ProjectDeletionPresentation(language: .english)
        let result = ProjectRetainedBackups(backups: [
            .init(location: URL(fileURLWithPath: "/one"), bytes: .max, complete: true),
            .init(location: URL(fileURLWithPath: "/two"), bytes: 1, complete: true)
        ], hasUnknown: false)
        let text = words.notice(result)
        XCTAssertTrue(text.contains("Total file size is unknown."))
        XCTAssertTrue(text.contains("/one\n\(Int64.max) bytes"))
        XCTAssertTrue(text.hasSuffix("/two\n1 byte"))
    }
}
