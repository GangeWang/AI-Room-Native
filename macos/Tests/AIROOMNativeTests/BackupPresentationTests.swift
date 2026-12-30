import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative
import AIROOMWording

@MainActor
final class BackupPresentationTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("backup-reports-\(UUID())")
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private final class Host: RestoreHost {
        var canRestore = true
        func reloadCommands() {}
        func reloadAfterRestore() {}
        func startBackgroundWorkIfAllowed() {}
    }

    private func make(_ store: LocalStateStore) -> (ArchiveStore, WorkbenchStatus, BackupCenter) {
        let status = WorkbenchStatus()
        let runner = FakeCLIRunner([:])
        let archive = ArchiveStore(persistence: store, runner: runner, status: status)
        let (_, backups) = DeskStore.make(archiveStore: archive, activity: AgentActivity(), status: status,
                                          runner: runner, workspace: root)
        return (archive, status, backups)
    }

    func testRepairedAttachmentNoticeKeepsTheOriginalLanguageAndFullLocation() throws {
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        let (archive, status, backups) = make(store)
        let previous = SavedState(settings: NativeSettings(language: .english, userName: "Previous"))
        try store.save(previous)
        archive.acceptLoadedState(previous)
        let id = UUID(), old = Data("damaged fixture".utf8)
        try store.storeAttachment(Data([1]), id: id)
        try old.write(to: root.appendingPathComponent("attachments/\(id).aesgcm"))
        var incoming = SavedState(settings: NativeSettings(language: .zhTW, userName: "Restored"))
        incoming.schedules = [ScheduledActivity(name: "Tea", action: .reminder, text: "Note", hour: 12, minute: 0)]
        let source = PortableExport(state: incoming, attachments: [id.uuidString: Data([2])])
        backups.replace(from: .portable(source), using: Host())
        // A listing can expand /var into /private/var. Use the store's path spelling for display.
        let name = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: root.path)
            .first { $0.hasPrefix("attachment-recovery-") })
        let folder = store.root.appendingPathComponent(name, isDirectory: true)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("\(id).aesgcm")), old)
        let words = try XCTUnwrap(status.message)
        XCTAssertTrue(words.contains("Import complete"))
        XCTAssertTrue(words.contains("排程與成員閒聊已暫停"))
        XCTAssertTrue(words.hasSuffix("The original encrypted attachments are in\n" + folder.path))
        backups.replace(from: .portable(source), using: Host())
        XCTAssertFalse(try XCTUnwrap(status.message).contains("attachment-recovery-"))
    }

    func testBackupAndImportUseOldLanguageForCompletionAndRestoredLanguageForPause() throws {
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        let (archive, status, backups) = make(store)
        let host = Host()
        var chinese = SavedState(settings: NativeSettings(language: .zhTW, userName: "Restored"))
        chinese.schedules = [ScheduledActivity(name: "Tea", action: .reminder, text: "Pause", hour: 12, minute: 0)]
        try store.save(chinese)
        let file = try store.backup()
        var english = chinese
        english.settings.language = .english
        english.settings.userName = "Previous"
        try store.save(english)
        archive.acceptLoadedState(english)

        backups.replace(from: .backup(file), using: host)
        XCTAssertEqual(status.message, "Restore complete. Check the CLI sign-ins on this Mac.排程與成員閒聊已暫停，需要時到「排程與直播」重新打開。")
        XCTAssertEqual(archive.archive.settings.language, .zhTW)
        XCTAssertEqual(try store.load().schedules.map(\.enabled), [false])

        backups.replace(from: .portable(PortableExport(state: english, attachments: [:])), using: host)
        XCTAssertEqual(status.message, "匯入完成，原本的資料已先備份。請在這台 Mac 重新登入各 CLI。 Schedules and member chat are paused; turn them back on in Schedules & Live when needed.")
        XCTAssertEqual(archive.archive.settings.language, .english)
        XCTAssertEqual(try store.load().schedules.map(\.enabled), [false])
    }

    func testUnverifiedCopyUsesPathThenFilenameAndKeepsTheConfirmedCopy() throws {
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        let (archive, status, backups) = make(store)
        let host = Host()
        var saved = SavedState(settings: NativeSettings(language: .english))
        saved.autoChat.enabled = false
        saved.dailyOpening.enabled = false
        saved.schedules = []
        archive.acceptLoadedState(saved)
        try store.save(saved)
        let source = try store.backup()
        let file = root.appendingPathComponent("state.aesgcm")
        let damaged = Data("synthetic damaged data".utf8)
        try damaged.write(to: file)

        backups.replace(from: .backup(source), using: host)
        let first = try XCTUnwrap(backups.unverifiedCopy)
        XCTAssertEqual(status.message, "Could not read the current save. An unverified copy was kept at \(first.path)")
        XCTAssertEqual(BackupPresentation(language: .zhTW).text(.needsConfirmation(copy: first)),
                       "目前的存檔無法讀取，已保留未驗證的副本：\(first.path)")
        XCTAssertEqual(archive.storage, .unavailable)
        backups.cancel()
        XCTAssertEqual(status.message, "Cancelled. Changes from now on stay in this session and are not saved; the original data is kept in the backup \(first.lastPathComponent).")
        XCTAssertEqual(archive.storage, .memoryOnly)
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        backups.replace(from: .backup(source), using: host)
        let second = try XCTUnwrap(backups.unverifiedCopy)
        XCTAssertNotEqual(first, second)
        host.canRestore = false
        backups.confirm(using: host)
        XCTAssertEqual(backups.unverifiedCopy, second)
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        host.canRestore = true
        backups.confirm(using: host)
        XCTAssertEqual(status.message, "Data replaced. The raw copy is still in the backup list.")
        XCTAssertEqual(archive.storage, .saved)
        XCTAssertNil(backups.unverifiedCopy)
        XCTAssertEqual(try Data(contentsOf: second), damaged)
    }

    func testFailedConfirmationKeepsTheLanguageFromBeforeMemoryOnlyNotification() throws {
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        let (archive, status, backups) = make(store)
        let host = Host()
        let initial = SavedState(settings: NativeSettings(language: .english))
        archive.acceptLoadedState(initial)
        try store.save(initial)
        let source = try store.backup()
        let file = root.appendingPathComponent("state.aesgcm")
        let damaged = Data("unreadable test state".utf8)
        try damaged.write(to: file)
        backups.replace(from: .backup(source), using: host)
        XCTAssertNotNil(backups.unverifiedCopy)
        try FileManager.default.removeItem(at: source)
        var observer: WillChangeSubscription?
        defer { observer?.cancel() }
        observer = archive.state.observeWillChange { [weak archive] in
            observer?.cancel()
            archive?.state.archive.settings.language = .zhTW
        }
        backups.confirm(using: host)
        XCTAssertEqual(archive.storage, .memoryOnly)
        XCTAssertEqual(archive.archive.settings.language, .zhTW)
        XCTAssertTrue(status.message?.hasPrefix("Could not replace current data · ") == true)
        XCTAssertEqual(try Data(contentsOf: file), damaged)
    }

    func testArchiveSaveAndRestoreFailuresKeepTheirDetailsAndTheStoredValue() throws {
        let protector = TestStateProtector()
        let disk = try LocalStateStore(root: root, protector: protector)
        let initial = SavedState(settings: NativeSettings(language: .english, userName: "Original"))
        try disk.save(initial)
        let blocked = try LocalStateStore(root: root, protector: protector) { _ in
            throw NSError(domain: "Fixture", code: 17, userInfo: [NSLocalizedDescriptionKey: "write denied"])
        }
        let (archive, status, backups) = make(blocked)
        archive.acceptLoadedState(initial)
        archive.state.archive.settings.userName = "Draft"
        archive.persist()
        XCTAssertEqual(status.message, "Could not save local conversations: write denied")
        XCTAssertEqual(try disk.load().settings.userName, "Original")
        backups.replace(from: .backup(root.appendingPathComponent("missing.aesgcm")), using: Host())
        let message = try XCTUnwrap(status.message)
        let prefix = "Could not replace current data · "
        XCTAssertTrue(message.hasPrefix(prefix))
        XCTAssertGreaterThan(message.count, prefix.count)
        XCTAssertEqual(try disk.load().settings.userName, "Original")
    }
}
