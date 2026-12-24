import Foundation
import XCTest
@testable import AIROOMCore

@MainActor
final class WorkstationSettingsTests: XCTestCase {
    func testSubmittingAnUneditedLegacyNameDoesNotSave() throws {
        let oldName = String(repeating: "茶", count: 45)
        let state = InMemoryState()
        let data = try JSONEncoder().encode(["userName": oldName])
        state.archive.settings = try JSONDecoder().decode(NativeSettings.self, from: data)
        let preferences = WorkstationSettings(state: state)
        preferences.setUserName(oldName)
        XCTAssertEqual(state.archive.settings.userName, oldName)
        XCTAssertEqual(state.saves, 0)
        preferences.setUserName("新" + oldName)
        XCTAssertEqual(state.archive.settings.userName, "新" + String(oldName.prefix(39)))
        XCTAssertEqual(state.saves, 1)
    }

    func testAllPreferencesRecheckEditingAfterTheControlsWereCreated() throws {
        let state = InMemoryState()
        let preferences = WorkstationSettings(state: state)
        state.archive.members[0].memoryProposals = [MemoryEntry(text: "Tea", source: .proposed)]
        let item = try XCTUnwrap(Workstation.Attention(state: state.archive, cli: [:], ruling: [:]).visible.first)
        let file = WithheldFile(path: "test.txt", reason: .secretContent, digest: "fixture-digest")
        state.storageAvailable = false
        let before = state.archive
        preferences.setUserName("Blocked")
        preferences.setLanguage(.english)
        preferences.setWorkspacePath("/fixture")
        preferences.setCheckForUpdates(false)
        preferences.setExecutablePath("/fixture/test", for: .claude)
        preferences.setReleased(file, in: "/fixture", released: true)
        Workstation.Attention.ignore(item, in: state, cli: [:], ruling: [:])
        XCTAssertEqual(state.archive, before)
        XCTAssertEqual(state.saves, 0)

        state.storageAvailable = true
        Workstation.Attention.ignore(item, in: state, cli: [:], ruling: [:])
        XCTAssertEqual(state.saves, 1)
        let hidden = state.archive.attentionDismissals
        XCTAssertFalse(hidden.isEmpty)
        state.storageAvailable = false
        Workstation.Attention.showIgnored(in: state)
        XCTAssertEqual(state.archive.attentionDismissals, hidden)
        XCTAssertEqual(state.saves, 1)
        state.memoryOnly = true
        Workstation.Attention.showIgnored(in: state)
        XCTAssertTrue(state.archive.attentionDismissals.isEmpty)
        XCTAssertEqual(state.archive.members, before.members)
    }

    func testFileReleaseKeepsContentRulesAndPersistsOnlyAcceptedChanges() {
        let state = InMemoryState()
        let preferences = WorkstationSettings(state: state)
        let blocked = WithheldFile(path: "never", reason: .sensitivePath, digest: "blocked")
        let missing = WithheldFile(path: "missing", reason: .secretContent)
        let file = WithheldFile(path: "sample", reason: .secretContent, digest: "one")
        preferences.setReleased(blocked, in: "/fixture", released: true)
        preferences.setReleased(missing, in: "/fixture", released: true)
        XCTAssertEqual(state.saves, 0)
        preferences.setReleased(file, in: "/fixture", released: true)
        XCTAssertTrue(state.archive.settings.isReleased(file))
        XCTAssertEqual(state.saves, 1)
        preferences.setReleased(file, in: "/fixture", released: false)
        XCTAssertFalse(state.archive.settings.isReleased(file))
        XCTAssertEqual(state.saves, 2)
    }

    func testSaveFailureUsesTheExistingStatusAndRetainsTheOldFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("preferences-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let original = try LocalStateStore(root: root, protector: BackupTestProtector())
        try original.save(SavedState(settings: NativeSettings(userName: "Original")))
        let failing = try LocalStateStore(root: root, protector: BackupTestProtector()) { _ in
            throw CocoaError(.fileWriteNoPermission)
        }
        var reports: [(any Error, InterfaceLanguage)] = []
        let state = ArchiveState(persistence: failing, runner: CatalogRunner(), report: { reports.append(($0, $1)) })
        state.acceptLoadedState(try original.load())
        WorkstationSettings(state: state).setUserName("In memory")
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(reports.first?.1, state.archive.settings.language)
        XCTAssertEqual(state.archive.settings.userName, "In memory")
        XCTAssertEqual(try original.load().settings.userName, "Original")
    }
}
