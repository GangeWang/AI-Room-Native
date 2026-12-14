import Foundation
import XCTest
import AIROOMCore
@testable import AIROOMNative

@MainActor
final class WorkbenchSettingsTests: XCTestCase {
    private let damage = Data("unreadable settings fixture".utf8)

    private func session(broken: Bool = false) async throws -> (WorkbenchModel, LocalStateStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("settings-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        var saved = SavedState()
        saved.settings.userName = "Tea"
        saved.members[0].memoryProposals = [MemoryEntry(text: "A pending proposal", source: .proposed)]
        try store.save(saved)
        let source = try store.backup()
        if broken { try damage.write(to: root.appendingPathComponent("state.aesgcm")) }
        let model = WorkbenchModel(store: store, startsBackgroundWork: false, runner: FakeCLIRunner([:]))
        let deadline = ContinuousClock.now + .seconds(5)
        while !model.stateLoaded {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(5))
        }
        return (model, store, source)
    }

    func testNewNamesUseTheSameCharacterLimitInMemoryAndOnDisk() async throws {
        let (model, store, _) = try await session()
        for length in [39, 40, 41] {
            let input = String(repeating: "👩🏽‍💻", count: length)
            let expected = String(input.prefix(40))
            XCTAssertEqual(NativeSettings(userName: input).userName, expected)
            var direct = NativeSettings()
            direct.userName = input
            XCTAssertEqual(direct.userName, expected)
            model.updateSettings { $0.userName = input }
            XCTAssertEqual(model.archive.settings.userName, expected)
            XCTAssertEqual(try store.load().settings.userName, expected)
        }
    }

    func testUnrelatedEditsPreserveLongNamesFromOlderArchives() throws {
        let oldName = String(repeating: "茶", count: 41)
        let original = try JSONEncoder().encode(["userName": oldName])
        var settings = try JSONDecoder().decode(NativeSettings.self, from: original)
        settings.language = .english
        let encoded = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(NativeSettings.self, from: encoded).userName, oldName)
    }

    func testLoadFailureRejectsSettingsEvenWithoutARestoreQuestion() async throws {
        let (model, store, _) = try await session(broken: true)
        XCTAssertEqual(model.storage, .unavailable)
        XCTAssertNil(model.unverifiedSafetyCopy)
        let before = model.archive.settings
        model.updateSettings { $0.workspacePath = "/fixture" }
        XCTAssertEqual(model.archive.settings, before)
        XCTAssertEqual(try Data(contentsOf: store.root.appendingPathComponent("state.aesgcm")), damage)
    }

    func testPendingRestoreFreezesSettingsAndRemindersUntilCancelled() async throws {
        let (model, store, source) = try await session()
        let item = try XCTUnwrap(model.attentionItems.first)
        model.ignoreAttention(item)
        XCTAssertEqual(model.ignoredAttentionCount, 1)
        XCTAssertFalse(try store.load().attentionDismissals.isEmpty)
        let primary = store.root.appendingPathComponent("state.aesgcm")
        try damage.write(to: primary)
        model.restore(from: source)
        XCTAssertEqual(model.storage, .unavailable)
        let copy = try XCTUnwrap(model.unverifiedSafetyCopy)
        let before = model.archive
        model.updateSettings { $0.userName = "Pending" }
        model.showIgnoredAttention()
        XCTAssertEqual(model.ignoredAttentionCount, 1)
        XCTAssertEqual(model.archive.settings, before.settings)
        XCTAssertEqual(model.archive.attentionDismissals, before.attentionDismissals)
        XCTAssertEqual(try Data(contentsOf: primary), damage)
        XCTAssertEqual(try Data(contentsOf: copy), damage)

        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.storage, .memoryOnly)
        XCTAssertEqual(model.archive.settings.userName, "Tea")
        XCTAssertEqual(model.ignoredAttentionCount, 1)
        model.updateSettings { $0.userName = "Session only" }
        model.showIgnoredAttention()
        XCTAssertEqual(model.archive.settings.userName, "Session only")
        XCTAssertTrue(model.attentionItems.contains(item))
        XCTAssertEqual(model.ignoredAttentionCount, 0)
        XCTAssertEqual(try Data(contentsOf: primary), damage)
        XCTAssertEqual(try Data(contentsOf: copy), damage)

        model.restore(from: source)
        model.ignoreAttention(item)
        XCTAssertTrue(model.attentionItems.contains(item))
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.storage, .saved)
        XCTAssertEqual(try store.load().settings.userName, "Tea")
        let restored = try Data(contentsOf: primary)
        model.confirmUnverifiedRestore()
        XCTAssertEqual(try Data(contentsOf: primary), restored)
    }
}
