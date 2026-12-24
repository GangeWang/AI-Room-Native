import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative
import AIROOMWording

@MainActor
final class BackupCenterTests: XCTestCase {
    private final class Host: RestoreHost {
        let state: ArchiveState
        let drafts: ChatDraftBook
        var canRestore = true
        var steps: [String] = []
        init(_ state: ArchiveState, _ drafts: ChatDraftBook) { self.state = state; self.drafts = drafts }
        func reloadCommands() {
            XCTAssertEqual(state.storage, .saved)
            XCTAssertEqual(state.archive.settings.userName, "restored")
            XCTAssertNil(drafts.pendingBackupDrafts())
            steps.append("command")
        }
        func reloadAfterRestore() { steps.append("workspace") }
        func startBackgroundWorkIfAllowed() { steps.append("background") }
    }

    func testRestoreWaitsForPermissionAndClearsDirtyDraftsBeforeReloading() throws {
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        let state = ArchiveState(persistence: store, runner: FakeCLIRunner([:]))
        state.archive.settings.userName = "restored"
        try store.save(state.archive)
        let backup = try store.backup()
        state.archive.settings.userName = "current"
        state.storageAvailable = true
        try store.save(state.archive)
        let drafts = ChatDraftBook(state: state) { _ in ("pending", []) }
        drafts.changed(.claude)
        let center = BackupCenter(state: state, drafts: drafts) { _ in }
        let host = Host(state, drafts)
        host.canRestore = false
        center.replace(from: .backup(backup), using: host)
        XCTAssertEqual(try store.load().settings.userName, "current")
        XCTAssertNotNil(drafts.pendingBackupDrafts())
        XCTAssertTrue(host.steps.isEmpty)
        host.canRestore = true
        center.replace(from: .backup(backup), using: host)
        XCTAssertEqual(host.steps, ["command", "workspace", "background"])
        XCTAssertEqual(try store.load().settings.userName, "restored")
    }

    private final class Access: ScopedFileAccess, @unchecked Sendable {
        private let lock = NSLock()
        private var visits = [URL]()
        var opened: [URL] {
            lock.lock(); defer { lock.unlock() }
            return visits
        }
        func withAccess<T>(to url: URL, _ body: () throws -> T) rethrows -> T {
            lock.lock()
            visits.append(url)
            lock.unlock()
            return try body()
        }
    }

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("backup-center-\(UUID())")
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testBothReadsUseScopedAccessEvenOnFailureAndNeverWriteInMemoryOnlyMode() throws {
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        let state = ArchiveState(persistence: store, runner: FakeCLIRunner([:]))
        let access = Access()
        var messages = [String]()
        let drafts = ChatDraftBook(state: state) { _ in ("", []) }
        let center = BackupCenter(state: state, drafts: drafts, fileAccess: access) {
            messages.append(BackupPresentation(language: state.archive.settings.language).text($0))
        }
        try store.save(state.archive)
        state.storageAvailable = true
        center.backup()
        let file = try XCTUnwrap(center.backupFiles().first?.url)
        _ = try center.previewBackup(file).get()
        state.storageAvailable = false
        state.memoryOnly = true
        let output = root.appendingPathComponent("export")
        XCTAssertFalse(center.exportPortable(to: output, password: "password"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        center.deleteBackup(file)
        center.backup()
        XCTAssertEqual(center.backupFiles().map(\.url), [file])
        XCTAssertThrowsError(try center.openPortable(output, password: "password").get())
        XCTAssertEqual(access.opened, [file, output])
        XCTAssertEqual(messages.count, 2)
    }
}
