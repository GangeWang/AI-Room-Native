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

    func testRepairNoticeDistinguishesAnUnknownStatusFromAPendingRepair() throws {
        for language in [InterfaceLanguage.zhTW, .english] {
            let words = BackupPresentation(language: language)
            XCTAssertNil(words.attachmentRepairNotice(AttachmentRepairs()))
            let unknown = try XCTUnwrap(words.attachmentRepairNotice(nil))
            let pending = try XCTUnwrap(words.attachmentRepairNotice(AttachmentRepairs(transferred: true)))
            XCTAssertTrue(unknown.contains(language == .english ? "Could not check" : "無法確認"))
            XCTAssertTrue(pending.contains(language == .english ? "temporarily unavailable" : "暫時無法開啟"))
            XCTAssertTrue(pending.contains(language == .english ? "Data & Backup" : "資料與備份"))
            XCTAssertTrue(pending.contains(language == .english ? "complete password-protected export" : "完整密碼匯出檔"))
            XCTAssertTrue(pending.contains(language == .english ? "Keep the original data" : "保留原資料"))
            XCTAssertTrue(pending.contains(language == .english ? "Local backups do not include attachments" : "本機備份不含附件"))
            XCTAssertNotEqual(unknown, pending)
        }
    }

    func testBusyAndTimedOutWritesExplainTheNextStepInBothLanguages() {
        for language in [InterfaceLanguage.zhTW, .english] {
            let words = BackupPresentation(language: language)
            let busy = words.saveFailure(ArchiveWriteError.busy)
            XCTAssertTrue(busy.contains(language == .english ? "Keep your edits" : "保留目前的修改"), busy)
            let interrupted = words.saveFailure(ArchiveWriteError.interrupted)
            XCTAssertTrue(interrupted.contains(language == .english ? "check the files" : "確認檔案"), interrupted)
            let timeout = ArchiveWriteError.timedOut
            for text in [words.saveFailure(timeout), words.text(.backupFailed(timeout)), words.text(.exportFailed(timeout))] {
                XCTAssertTrue(text.contains(language == .english ? "attachment folder" : "附件資料夾"), text)
                XCTAssertTrue(text.contains(language == .english ? "Keep AI Room open" : "保持 AI Room 開啟"), text)
                XCTAssertTrue(text.contains(language == .english ? "try again" : "再試"), text)
            }
        }
    }

    func testLocalRollbackFailureReportsHowToRecoverAndClearsAfterRecovery() async throws {
        let device = TestStateProtector()
        let active = try LocalStateStore(root: root, protector: device)
        let id = UUID(), replacement = Data([42])
        let file = root.appendingPathComponent("attachments/\(id).aesgcm")
        let current = SavedState(settings: NativeSettings(language: .english, userName: "Current"))
        try active.save(current)
        try active.storeAttachment(Data([8]), id: id)
        let damaged = Data("damaged attachment".utf8), foreign = Data("external change".utf8)
        try damaged.write(to: file)
        let interrupted = try LocalStateStore(root: root, protector: device, publish: { from, to in
            if from.deletingLastPathComponent().lastPathComponent.hasPrefix(".material-") {
                // Keep the unrecognized replacement. Rolling back must not
                // remove it even when it prevents the old file from returning.
                try FileManager.default.removeItem(at: file)
                try foreign.write(to: file, options: .withoutOverwriting)
                throw CocoaError(.fileWriteNoPermission)
            }
            try FileManager.default.moveItem(at: from, to: to)
        }, setFilePermissions: { _ in })
        let (archive, status, center) = make(interrupted)
        archive.acceptLoadedState(current)
        let incoming = PortableExport(state: SavedState(), attachments: [id.uuidString: replacement])
        center.replace(from: .portable(incoming), using: Host())
        XCTAssertEqual(try Data(contentsOf: file), foreign)
        XCTAssertEqual(archive.archive.settings.userName, "Current")
        XCTAssertEqual(archive.storage, .saved)
        let notice = try XCTUnwrap(archive.attachmentRepairNotice)
        XCTAssertTrue(notice.contains("write permissions"))
        XCTAssertTrue(notice.contains("free space"))
        let detail = try XCTUnwrap(status.message)
        XCTAssertTrue(detail.contains("write permissions"))
        XCTAssertTrue(detail.contains("Move only the listed files"))
        XCTAssertTrue(detail.hasSuffix("\n" + file.path))
        XCTAssertFalse(detail.contains("external change"))
        XCTAssertFalse(detail.contains(".material-"))
        XCTAssertFalse(notice.contains("reimport"))
        XCTAssertFalse(notice.contains(id.uuidString))
        XCTAssertFalse(notice.contains(root.path))
        XCTAssertEqual(interrupted.previewAttachment(id: id), .unavailable)
        let (reopened, _, _) = make(active)
        let loaded = await withCheckedContinuation { continuation in
            reopened.state.loadInBackground { result in continuation.resume(returning: result) }
        }
        XCTAssertThrowsError(try loaded.get()) { error in
            XCTAssertTrue(error is AttachmentRollbackError)
            for language in [InterfaceLanguage.zhTW, .english] {
                let text = ArchiveLoadMessage(language: language).text(error)
                XCTAssertTrue(text.hasSuffix("\n" + file.path))
                XCTAssertTrue(text.contains(language == .english ? "Restoring a local backup is blocked" : "無法從本機備份還原"))
                XCTAssertFalse(text.contains(".material-"))
                XCTAssertFalse(text.contains("external change"))
            }
        }
        XCTAssertTrue(try XCTUnwrap(reopened.attachmentRepairNotice).contains("寫入權限"))
        XCTAssertFalse(reopened.storageAvailable)
        XCTAssertEqual(try Data(contentsOf: file), foreign)
        let safe = root.appendingPathComponent("saved-external")
        try FileManager.default.moveItem(at: file, to: safe)
        let successful = await withCheckedContinuation { continuation in
            reopened.state.loadInBackground { result in continuation.resume(returning: result) }
        }
        XCTAssertEqual(try successful.get().settings.userName, "Current")
        XCTAssertNil(reopened.attachmentRepairNotice)
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        XCTAssertEqual(try Data(contentsOf: safe), foreign)
    }

    func testLocalAndCopiedRepairsGiveBothInstructionsInEitherLanguage() throws {
        for language in [InterfaceLanguage.zhTW, .english] {
            let words = BackupPresentation(language: language)
            let both = try XCTUnwrap(words.attachmentRepairNotice(AttachmentRepairs(transferred: true, local: true)))
            XCTAssertTrue(both.contains(language == .english ? "write permissions" : "寫入權限"))
            XCTAssertTrue(both.contains(language == .english ? "complete password-protected export" : "完整密碼匯出檔"))
            let notPublished = words.failure(MaterialTransaction.Unpublished())
            XCTAssertTrue(notPublished.contains(language == .english ? "free space" : "可用空間"))
            XCTAssertNotEqual(notPublished, words.attachmentRepairNotice(nil))
        }
    }

    func testArchiveNoticePersistsThroughBackupAndDisappearsAfterReimportAndReopen() async throws {
        let device = TestStateProtector()
        let copy = root.appendingPathComponent("copy")
        let store = try LocalStateStore(root: copy, protector: device)
        let state = SavedState(settings: NativeSettings(language: .english, userName: "Usable"))
        let id = UUID(), replacement = Data("private picture".utf8)
        try store.save(state)
        try store.storeAttachment(replacement, id: id)
        let source = root.appendingPathComponent("source")
        let old = try LocalStateStore(root: source, protector: device)
        try old.save(state)
        try old.storeAttachment(replacement, id: id)
        try Data("damaged".utf8).write(to: source.appendingPathComponent("attachments/\(id).aesgcm"))
        // Copy the actual unfinished repair before publication. Interrupt
        // the source so it rolls back without touching the copied receipt.
        let attempt = try LocalStateStore(root: source, protector: device, publish: { from, to in
            let stage = from.deletingLastPathComponent()
            if stage.lastPathComponent.hasPrefix(".material-") {
                try FileManager.default.copyItem(at: stage, to: copy.appendingPathComponent(stage.lastPathComponent))
                throw CancellationError()
            }
            try FileManager.default.moveItem(at: from, to: to)
        }, setFilePermissions: { _ in })
        let complete = PortableExport(state: state, attachments: [id.uuidString: replacement])
        XCTAssertThrowsError(try attempt.importPortable(complete)) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        func start() async throws -> WorkbenchModel {
            let model = WorkbenchModel(store: store, startsBackgroundWork: false, runner: FakeCLIRunner([:]))
            let deadline = ContinuousClock.now + .seconds(5)
            while !model.lifecycle.host.isLoaded {
                guard ContinuousClock.now < deadline else { throw CancellationError() }
                try await Task.sleep(for: .milliseconds(5))
            }
            return model
        }
        let model = try await start()
        let archive = model.archiveStore
        XCTAssertEqual(archive.storage, .saved)
        XCTAssertEqual(archive.archive.settings.userName, "Usable")
        let warning = try XCTUnwrap(archive.attachmentRepairNotice)
        XCTAssertTrue(warning.contains("temporarily unavailable"))
        XCTAssertFalse(warning.contains(id.uuidString))
        XCTAssertFalse(warning.contains("private picture"))
        model.backup()
        XCTAssertTrue(try XCTUnwrap(model.status.message).contains("Backup saved"))
        XCTAssertEqual(archive.attachmentRepairNotice, warning)
        model.preferences.setLanguage(.zhTW)
        XCTAssertTrue(try XCTUnwrap(archive.attachmentRepairNotice).contains("完整密碼匯出檔"))
        model.importPortable(complete)
        XCTAssertNil(archive.attachmentRepairNotice)
        XCTAssertEqual(try store.loadAttachment(id: id), replacement)
        let reopened = try await start()
        XCTAssertNil(reopened.archiveStore.attachmentRepairNotice)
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
