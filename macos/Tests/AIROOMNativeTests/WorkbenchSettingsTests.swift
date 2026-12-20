import Foundation
import XCTest
import AIROOMCore
@testable import AIROOMNative

@MainActor
final class WorkbenchSettingsTests: XCTestCase {
    private let damage = Data("unreadable settings fixture".utf8)

    private func session(broken: Bool = false, legacyName: String? = nil) async throws -> (WorkbenchModel, LocalStateStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("settings-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        var saved = SavedState()
        if let legacyName {
            let data = try JSONEncoder().encode(["userName": legacyName])
            saved.settings = try JSONDecoder().decode(NativeSettings.self, from: data)
        } else {
            saved.settings.userName = "Tea"
        }
        saved.members[0].memoryProposals = [MemoryEntry(text: "A pending proposal", source: .proposed)]
        try store.save(saved)
        let source = try store.backup()
        if broken { try damage.write(to: root.appendingPathComponent("state.aesgcm")) }
        let model = WorkbenchModel(store: store, startsBackgroundWork: false, runner: FakeCLIRunner([:]))
        let deadline = ContinuousClock.now + .seconds(5)
        while !model.lifecycle.host.isLoaded {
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
            model.preferences.setUserName(input)
            XCTAssertEqual(model.archiveStore.archive.settings.userName, expected)
            XCTAssertEqual(try store.load().settings.userName, expected)
        }
    }

    func testNameFieldEchoDoesNotRewriteAnOlderArchiveUntilTheNameChanges() async throws {
        let oldName = String(repeating: "茶", count: 45)
        let (model, store, _) = try await session(legacyName: oldName)
        let file = store.root.appendingPathComponent("state.aesgcm")
        let before = try Data(contentsOf: file)
        let field = SettingsView.userNameBinding(for: model)
        XCTAssertEqual(field.wrappedValue, oldName)
        field.wrappedValue = oldName
        XCTAssertEqual(model.archiveStore.archive.settings.userName, oldName)
        XCTAssertEqual(try store.load().settings.userName, oldName)
        XCTAssertEqual(try Data(contentsOf: file), before)

        let edited = String(repeating: "👩🏽‍💻", count: 41)
        field.wrappedValue = edited
        XCTAssertEqual(field.wrappedValue, String(edited.prefix(40)))
        XCTAssertEqual(try store.load().settings.userName, String(edited.prefix(40)))
        let after = try Data(contentsOf: file)
        field.wrappedValue = String(edited.prefix(40))
        XCTAssertEqual(try Data(contentsOf: file), after)
    }

    func testUnrelatedEditsPreserveLongNamesFromOlderArchives() throws {
        let oldName = String(repeating: "茶", count: 41)
        let original = try JSONEncoder().encode(["userName": oldName])
        var settings = try JSONDecoder().decode(NativeSettings.self, from: original)
        settings.userName = oldName
        settings.language = .english
        let encoded = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(NativeSettings.self, from: encoded).userName, oldName)
    }

    func testLoadFailureRejectsSettingsEvenWithoutARestoreQuestion() async throws {
        let (model, store, _) = try await session(broken: true)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        XCTAssertNil(model.lifecycle.host.unverifiedCopy)
        let before = model.archiveStore.archive.settings
        model.preferences.setWorkspacePath("/fixture")
        XCTAssertEqual(model.archiveStore.archive.settings, before)
        XCTAssertEqual(try Data(contentsOf: store.root.appendingPathComponent("state.aesgcm")), damage)
    }

    func testPendingRestoreFreezesSettingsAndRemindersUntilCancelled() async throws {
        let (model, store, source) = try await session()
        func attention() -> Workstation.Attention {
            AttentionSource.read(model.archiveStore, model.cliAccounts, model.projectFlow)
        }
        let item = try XCTUnwrap(attention().visible.first)
        model.ignoreAttention(item)
        XCTAssertEqual(attention().ignoredCount, 1)
        XCTAssertFalse(try store.load().attentionDismissals.isEmpty)
        let primary = store.root.appendingPathComponent("state.aesgcm")
        try damage.write(to: primary)
        model.restore(from: source)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        let copy = try XCTUnwrap(model.lifecycle.host.unverifiedCopy)
        let before = model.archiveStore.archive
        model.preferences.setUserName("Pending")
        model.showIgnoredAttention()
        XCTAssertEqual(attention().ignoredCount, 1)
        XCTAssertEqual(model.archiveStore.archive.settings, before.settings)
        XCTAssertEqual(model.archiveStore.archive.attentionDismissals, before.attentionDismissals)
        XCTAssertEqual(try Data(contentsOf: primary), damage)
        XCTAssertEqual(try Data(contentsOf: copy), damage)

        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        XCTAssertEqual(model.archiveStore.archive.settings.userName, "Tea")
        XCTAssertEqual(attention().ignoredCount, 1)
        model.preferences.setUserName("Session only")
        model.showIgnoredAttention()
        XCTAssertEqual(model.archiveStore.archive.settings.userName, "Session only")
        XCTAssertTrue(attention().visible.contains(item))
        XCTAssertEqual(attention().ignoredCount, 0)
        XCTAssertEqual(try Data(contentsOf: primary), damage)
        XCTAssertEqual(try Data(contentsOf: copy), damage)

        model.restore(from: source)
        model.ignoreAttention(item)
        XCTAssertTrue(attention().visible.contains(item))
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .saved)
        XCTAssertEqual(try store.load().settings.userName, "Tea")
        let restored = try Data(contentsOf: primary)
        model.confirmUnverifiedRestore()
        XCTAssertEqual(try Data(contentsOf: primary), restored)
    }
}
