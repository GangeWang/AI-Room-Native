import XCTest
import AIROOMCore
@testable import AIROOMNative

@MainActor
final class ProjectStorageNoticeTests: XCTestCase {
    func testSavedProjectsHaveNoStorageWarning() {
        for language in InterfaceLanguage.allCases {
            XCTAssertNil(ProjectStorageNotice(storage: .saved, language: language).message)
        }
    }

    func testBothProjectPagesExplainUnavailableAndMemoryOnlyStates() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("notice-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = try LocalStateStore(root: root, protector: TestStateProtector())
        try disk.save(SavedState())
        let backup = try disk.backup()
        let model = WorkbenchModel(store: disk, startsBackgroundWork: false, runner: FakeCLIRunner([:]))
        let deadline = ContinuousClock.now + .seconds(5)
        while !model.lifecycle.host.isLoaded, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(model.lifecycle.host.isLoaded)
        func verify(_ storage: StorageStatus, zh: String, en: String) throws {
            for status in [model.projectFlow.storage, model.legacyProjects.storage] {
                XCTAssertEqual(status, storage)
                let chinese = try XCTUnwrap(ProjectStorageNotice(storage: status, language: .zhTW).message)
                let english = try XCTUnwrap(ProjectStorageNotice(storage: status, language: .english).message)
                XCTAssertTrue(chinese.contains(zh) && chinese.contains("檔案差異") && chinese.contains("寫回"))
                XCTAssertTrue(english.contains(en) && english.contains("file changes") && english.contains("write"))
            }
            XCTAssertFalse(model.projectFlow.canRunProjects)
            XCTAssertFalse(model.legacyProjects.canRunProjects)
        }
        try Data("unreadable".utf8).write(to: root.appendingPathComponent("state.aesgcm"))
        model.restore(from: backup)
        try verify(.unavailable, zh: "無法使用", en: "unavailable")
        XCTAssertFalse(model.legacyProjects.canEdit)
        model.cancelUnverifiedRestore()
        try verify(.memoryOnly, zh: "記憶體", en: "memory only")
        XCTAssertTrue(model.legacyProjects.canEdit)
        model.restore(from: backup)
        model.confirmUnverifiedRestore()
        XCTAssertTrue(model.projectFlow.canRunProjects)
        XCTAssertTrue(model.legacyProjects.canRunProjects)
        XCTAssertEqual(model.projectFlow.storage, .saved)
        XCTAssertEqual(model.legacyProjects.storage, .saved)
    }
}
