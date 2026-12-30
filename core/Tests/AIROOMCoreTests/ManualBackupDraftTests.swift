import Foundation
import XCTest
@testable import AIROOMCore

@MainActor
final class ManualBackupDraftTests: XCTestCase {
    private final class Receiver: RestoreHost {
        var canRestore = true
        func reloadCommands() {}
        func reloadAfterRestore() {}
        func startBackgroundWorkIfAllowed() {}
    }

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("draft-copy-\(UUID())")
    private let password = "fixture-only"
    private var output: URL { root.appendingPathComponent("move.airoomexport") }
    private var reports = [BackupReport]()

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func store(_ name: String = "source") throws -> LocalStateStore {
        try LocalStateStore(root: root.appendingPathComponent(name), protector: BackupTestProtector(), exportCrypto: fixtureExportCrypto)
    }

    private var blocked: URL { root.appendingPathComponent("reject-writes") }

    private func limitedStore(_ disk: LocalStateStore) throws -> LocalStateStore {
        let marker = blocked
        try Data().write(to: marker)
        return try LocalStateStore(root: disk.root, protector: BackupTestProtector(), exportCrypto: fixtureExportCrypto,
                                   setFilePermissions: { _ in
            if FileManager.default.fileExists(atPath: marker.path) { throw CocoaError(.fileWriteOutOfSpace) }
        })
    }

    private func host(_ disk: LocalStateStore, _ state: SavedState) -> ArchiveState {
        let host = ArchiveState(persistence: disk, runner: FakeCLIRunner([:]))
        host.acceptLoadedState(state)
        return host
    }

    private func center(_ host: ArchiveState, _ drafts: ChatDraftBook) -> BackupCenter {
        BackupCenter(state: host, drafts: drafts) { [weak self] in self?.reports.append($0) }
    }

    private func backup(_ center: BackupCenter) throws -> SavedState {
        center.backup()
        guard case .backedUp(let file) = reports.last else { throw CocoaError(.fileReadUnknown) }
        return try store("copy").restore(from: file)
    }

    private func exported(_ center: BackupCenter) throws -> PortableExport {
        XCTAssertTrue(center.exportPortable(to: output, password: password))
        guard case .exported(let file) = reports.last else { throw CocoaError(.fileReadUnknown) }
        return try store("recipient").openPortable(file, password: password)
    }

    func testCopiesMergeOnlyEditedTopicsKeepAttachmentBytesAndLeaveAutosaveAlone() throws {
        let disk = try store()
        let bytes = Data("最新附件".utf8)
        let item = ChatAttachment(fileName: "資料.txt", kind: .text, mediaType: "text/plain", byteCount: bytes.count)
        let old = ChatAttachment(fileName: "remove.txt", kind: .text, mediaType: "text/plain", byteCount: 1)
        try disk.storeAttachment(bytes, id: item.id)
        try disk.storeAttachment(Data([0x61]), id: old.id)
        let history = Conversation(agent: .claude, archived: true, draft: "archived")
        let first = Conversation(agent: .claude, draft: "was empty")
        let second = Conversation(agent: .codex, draft: "remove", draftAttachments: [old])
        let untouched = Conversation(agent: MemberID(rawValue: "guest"), draft: "other")
        let prior = SavedState(conversations: [history, first, second, untouched])
        try disk.save(prior)
        let host = host(disk, prior)
        let clock = DraftTestClock()
        var latest = "最終 🌱"
        let drafts = ChatDraftBook(state: host, scheduler: clock) { agent in
            switch agent {
            case .claude: (latest, [item])
            case .codex: ("", [])
            default: ("not edited", [])
            }
        }
        let center = center(host, drafts)
        drafts.changed(.claude)
        drafts.changed(.codex)
        // A newer disk title and a different order must survive a pending edit.
        var onDisk = prior
        onDisk.conversations.reverse()
        onDisk.conversations[2].title = "changed on disk"
        try disk.save(onDisk)
        let snapshot = root.appendingPathComponent("source/state.aesgcm")
        let priorBytes = try Data(contentsOf: snapshot)
        var expected = onDisk.conversations
        expected[2].draft = latest
        expected[2].draftAttachments = [item]
        expected[1].draft = ""
        expected[1].draftAttachments = []
        XCTAssertEqual(try backup(center).conversations, expected)
        let export = try exported(center)
        XCTAssertEqual(export.state.conversations, expected)
        XCTAssertEqual(export.attachments[item.id.uuidString], bytes)
        XCTAssertEqual(try Data(contentsOf: snapshot), priorBytes)
        XCTAssertEqual(host.archive.conversations, prior.conversations)
        XCTAssertTrue(clock.hasPendingSave)
        latest = "繼續編輯"
        clock.fire()
        XCTAssertEqual(try disk.load().conversations[1].draft, latest)
        XCTAssertEqual(try disk.load().conversations[2].draftAttachments, [])
    }

    func testFirstSaveUsesTheOpenDraftEvenBeforeAnyFileExists() throws {
        let disk = try store()
        let state = SavedState(conversations: [Conversation(agent: .claude, draft: "start")])
        let host = host(disk, state)
        let clock = DraftTestClock()
        let book = ChatDraftBook(state: host, scheduler: clock) { _ in ("first edit", []) }
        book.changed(.claude)
        let center = center(host, book)
        var expected = state.conversations
        expected[0].draft = "first edit"
        XCTAssertEqual(try backup(center).conversations, expected)
        XCTAssertEqual(try exported(center).state.conversations, expected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: disk.root.appendingPathComponent("state.aesgcm").path))
        XCTAssertTrue(clock.hasPendingSave)
    }

    func testManualCopyMigratesLegacyStorageBeforeOverlayingTheDraft() throws {
        let disk = try store()
        let previous = SavedState(conversations: [Conversation(agent: .codex, draft: "old")])
        let legacy = disk.root.appendingPathComponent("state.json")
        try JSONEncoder().encode(previous).write(to: legacy)
        let live = host(disk, previous)
        let scheduler = DraftTestClock()
        let drafts = ChatDraftBook(state: live, scheduler: scheduler) { _ in ("pending", []) }
        drafts.changed(.codex)
        let c = center(live, drafts)
        XCTAssertEqual(try backup(c).conversations.first?.draft, "pending")
        // Verify migration before export or load could perform it on their own.
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: disk.root.appendingPathComponent("state.aesgcm").path))
        XCTAssertEqual(try exported(c).state.conversations.first?.draft, "pending")
        XCTAssertEqual(try disk.load().conversations.first?.draft, "old")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertTrue(scheduler.hasPendingSave)
    }

    func testADeletedDiskTopicIsKeptArchivedWithoutReplacingTheNewActiveTopic() throws {
        let disk = try store()
        let current = Conversation(agent: .claude, draft: "on disk")
        try disk.save(SavedState(conversations: [current]))
        var removed = Conversation(agent: .claude, draft: "old")
        let state = host(disk, SavedState(conversations: [removed]))
        let book = ChatDraftBook(state: state, scheduler: DraftTestClock()) { _ in ("recover me", []) }
        book.changed(.claude)
        let center = center(state, book)
        removed.draft = "recover me"
        removed.archived = true
        XCTAssertEqual(try backup(center).conversations, [current, removed])
        XCTAssertEqual(try exported(center).state.conversations, [current, removed])
    }

    func testUnusableSourceCannotBeReplacedByDraftsOrConsumeTheScheduledSave() throws {
        let disk = try store()
        let prior = SavedState(conversations: [Conversation(agent: .claude, draft: "old")])
        try disk.save(prior)
        let state = host(disk, prior)
        let clock = DraftTestClock()
        let drafts = ChatDraftBook(state: state, scheduler: clock) { _ in ("edit", []) }
        drafts.changed(.claude)
        let center = center(state, drafts)
        let file = disk.root.appendingPathComponent("state.aesgcm")
        let original = try Data(contentsOf: file)
        let bad = Data([0xFF])
        try bad.write(to: file)
        try bad.write(to: output)
        center.backup()
        guard case .backupFailed = reports.last else { return XCTFail("Success would conceal unreadable current data.") }
        XCTAssertTrue(disk.backups().isEmpty)
        XCTAssertFalse(center.exportPortable(to: output, password: password))
        guard case .exportFailed = reports.last else { return XCTFail("An unreadable source must be reported.") }
        XCTAssertEqual(try Data(contentsOf: file), bad)
        XCTAssertEqual(try Data(contentsOf: output), bad)
        XCTAssertTrue(clock.hasPendingSave)
        try original.write(to: file)
        XCTAssertEqual(try backup(center).conversations.first?.draft, "edit")
        XCTAssertEqual(try exported(center).state.conversations.first?.draft, "edit")
    }

    func testRejectedLocalSaveStillExportsTheLiveStateAndLaterClearWithAttachments() throws {
        let disk = try store()
        let a = Conversation(agent: .claude, draft: "before")
        let b = Conversation(agent: .codex, draft: "erase me")
        let prior = SavedState(conversations: [a, b])
        try disk.save(prior)
        let item = ChatAttachment(fileName: "carry.txt", kind: .text, mediaType: "text/plain", byteCount: 3)
        try disk.storeAttachment(Data("abc".utf8), id: item.id)
        let sourceFile = disk.root.appendingPathComponent("state.aesgcm")
        let original = try Data(contentsOf: sourceFile)
        let failing = try limitedStore(disk)
        let state = host(failing, prior)
        state.archive.conversations[0].title = "unsaved title"
        let clock = DraftTestClock()
        let book = ChatDraftBook(state: state, scheduler: clock) {
            $0 == .claude ? ("first unsaved", [item]) : ("", [])
        }
        let c = center(state, book)
        book.changed(.claude)
        clock.fire()
        XCTAssertTrue(state.lastSaveFailed)
        book.changed(.codex)
        c.backup()
        guard case .backupFailed = reports.last else { return XCTFail("No stale local backup") }
        XCTAssertTrue(disk.backups().isEmpty)
        let payload = try exported(c)
        XCTAssertEqual(payload.state.conversations.map(\.draft), ["first unsaved", ""])
        XCTAssertEqual(payload.state.conversations[0].title, "unsaved title")
        XCTAssertEqual(payload.state.conversations[0].draftAttachments, [item])
        XCTAssertEqual(payload.attachments[item.id.uuidString], Data("abc".utf8))
        XCTAssertEqual(try Data(contentsOf: sourceFile), original)
        XCTAssertTrue(state.lastSaveFailed)
        XCTAssertTrue(clock.hasPendingSave)
        try FileManager.default.removeItem(at: blocked)
        XCTAssertEqual(try backup(c).conversations, payload.state.conversations)
        XCTAssertEqual(try Data(contentsOf: sourceFile), original)
        XCTAssertTrue(state.lastSaveFailed, "A backup is not a successful retry of the live save.")
        XCTAssertTrue(clock.hasPendingSave)
        clock.fire()
        XCTAssertFalse(state.lastSaveFailed)
        XCTAssertEqual(try backup(c).conversations, payload.state.conversations)
        XCTAssertEqual(try disk.load().conversations, payload.state.conversations)
    }

    func testFailedTimerSaveCannotSilentlyCopyTheOlderDiskRevision() throws {
        let source = try store()
        let prior = SavedState(conversations: [Conversation(agent: .claude, draft: "old")])
        try source.save(prior)
        let failing = try LocalStateStore(root: source.root, protector: BackupTestProtector(), exportCrypto: fixtureExportCrypto,
                                          setFilePermissions: { _ in throw CocoaError(.fileWriteNoPermission) })
        let state = host(failing, prior)
        let clock = DraftTestClock()
        let drafts = ChatDraftBook(state: state, scheduler: clock) { _ in ("unsaved", []) }
        drafts.changed(.claude)
        clock.fire()
        XCTAssertTrue(state.lastSaveFailed)
        XCTAssertEqual(state.archive.conversations.first?.draft, "unsaved")
        XCTAssertNil(drafts.pendingBackupDrafts())
        let center = center(state, drafts)
        center.backup()
        guard case .backupFailed = reports.last else { return XCTFail("A stale backup was reported as current.") }
        XCTAssertTrue(source.backups().isEmpty)
        let saved = try exported(center)
        XCTAssertEqual(saved.state.conversations.first?.draft, "unsaved")
        XCTAssertEqual(try source.load().conversations.first?.draft, "old")
        XCTAssertTrue(state.lastSaveFailed)
    }

    func testMemoryOnlyAndSuspendedDraftsStayOutOfManualCopies() throws {
        let disk = try store()
        let prior = SavedState(conversations: [Conversation(agent: .claude, draft: "saved")])
        try disk.save(prior)
        let state = host(disk, prior)
        let book = ChatDraftBook(state: state, scheduler: DraftTestClock()) { _ in ("pending", []) }
        book.changed(.claude)
        book.suspend(preserving: book.pendingBackupDrafts())
        state.storageAvailable = false
        let center = center(state, book)
        for memoryOnly in [false, true] {
            state.memoryOnly = memoryOnly
            center.backup()
            XCTAssertTrue(disk.backups().isEmpty)
            XCTAssertFalse(center.exportPortable(to: output, password: password))
            guard case .exportUnavailable = reports.last else { return XCTFail("Export must be blocked.") }
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        }
        XCTAssertEqual(try disk.load().conversations, prior.conversations)
    }

    func testEditingTextAroundAnAlreadyMissingAttachmentKeepsAllThreeSnapshotsReadable() throws {
        let disk = try store()
        let old = ChatAttachment(fileName: "gone.txt", kind: .text, mediaType: "text/plain", byteCount: 12)
        let prior = SavedState(conversations: [Conversation(agent: .claude, draft: "old", draftAttachments: [old])])
        try disk.save(prior)
        let state = host(disk, prior)
        let scheduler = DraftTestClock()
        let book = ChatDraftBook(state: state, scheduler: scheduler) { _ in ("edited", [old]) }
        let c = center(state, book)
        func check(_ text: String) throws {
            let local = try backup(c)
            let copy = try exported(c)
            for result in [local, copy.state] {
                XCTAssertEqual(result.conversations.first?.draft, text)
                XCTAssertEqual(result.conversations.first?.draftAttachments, [old])
            }
            XCTAssertNil(copy.attachments[old.id.uuidString])
        }
        try check("old")
        book.changed(.claude)
        try check("edited")
        XCTAssertTrue(scheduler.hasPendingSave)
        XCTAssertEqual(try disk.load().conversations.first?.draft, "old")
        scheduler.fire()
        try check("edited")
    }

    func testArchivedMissingAttachmentCannotBlockARescueCopyAfterSaveFailure() throws {
        let disk = try store()
        let gone = ChatAttachment(fileName: "archived.txt", kind: .text, mediaType: "text/plain", byteCount: 1)
        let item = ChatAttachment(fileName: "live.txt", kind: .text, mediaType: "text/plain", byteCount: 1)
        let bytes = Data([65])
        let prior = SavedState(conversations: [Conversation(agent: .claude, draft: "before"),
            Conversation(agent: .claude, archived: true, draft: "archived", draftAttachments: [gone])])
        try disk.save(prior)
        try disk.storeAttachment(bytes, id: item.id)
        let state = host(try limitedStore(disk), prior)
        let clock = DraftTestClock()
        let book = ChatDraftBook(state: state, scheduler: clock) { _ in ("last edit", [item]) }
        let c = center(state, book)
        book.changed(.claude)
        clock.fire()
        XCTAssertTrue(state.lastSaveFailed)
        let copy = try exported(c)
        XCTAssertEqual(copy.state.conversations.map(\.draft), ["last edit", "archived"])
        XCTAssertEqual(copy.state.conversations[1], prior.conversations[1])
        XCTAssertEqual(copy.attachments[item.id.uuidString], bytes)
        XCTAssertNil(copy.attachments[gone.id.uuidString])
        try FileManager.default.removeItem(at: blocked)
        XCTAssertEqual(try backup(c).conversations, copy.state.conversations)
        XCTAssertTrue(state.lastSaveFailed)
        XCTAssertEqual(try disk.load().conversations, prior.conversations)
    }

    func testAnotherTopicCannotExemptANewMissingDraftAttachment() throws {
        let disk = try store()
        let item = ChatAttachment(fileName: "other.txt", kind: .text, mediaType: "text/plain", byteCount: 2)
        let prior = SavedState(conversations: [Conversation(agent: .claude),
            Conversation(agent: .codex, draftAttachments: [item])])
        try disk.save(prior)
        let state = host(disk, prior)
        let book = ChatDraftBook(state: state, scheduler: DraftTestClock()) { _ in ("edited", [item]) }
        let c = center(state, book)
        book.changed(.claude)
        c.backup()
        guard case .backupFailed = reports.last else { return XCTFail("Missing in this topic") }
        XCTAssertTrue(disk.backups().isEmpty)
        XCTAssertFalse(c.exportPortable(to: output, password: password))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testAnOldAttachmentOnTheSameTopicDoesNotExcuseAMissingNewOne() throws {
        let disk = try store()
        let old = ChatAttachment(fileName: "kept.txt", kind: .text, mediaType: "text/plain", byteCount: 3)
        let new = ChatAttachment(fileName: "added.txt", kind: .text, mediaType: "text/plain", byteCount: 3)
        let prior = SavedState(conversations: [Conversation(agent: .claude, draftAttachments: [old])])
        try disk.storeAttachment(Data("old".utf8), id: old.id)
        try disk.save(prior)
        let state = host(disk, prior)
        let book = ChatDraftBook(state: state, scheduler: DraftTestClock()) { _ in ("edited", [old, new]) }
        let c = center(state, book)
        _ = try exported(c)
        let original = try Data(contentsOf: output)
        book.changed(.claude)
        c.backup()
        guard case .backupFailed = reports.last else { return XCTFail("Only the old attachment was saved") }
        XCTAssertTrue(disk.backups().isEmpty)
        XCTAssertFalse(c.exportPortable(to: output, password: password))
        XCTAssertEqual(try Data(contentsOf: output), original)
        XCTAssertNotNil(book.pendingBackupDrafts())
        try disk.storeAttachment(Data("new".utf8), id: new.id)
        XCTAssertEqual(try backup(c).conversations.first?.draftAttachments, [old, new])
        let attachments = try exported(c).attachments
        XCTAssertEqual(attachments[old.id.uuidString], Data("old".utf8))
        XCTAssertEqual(attachments[new.id.uuidString], Data("new".utf8))
    }

    func testMissingFirstAttachmentCannotUseTheStagedSnapshotAsItsOwnEvidence() throws {
        let disk = try store()
        let state = host(disk, SavedState(conversations: [Conversation(agent: .claude)]))
        let item = ChatAttachment(fileName: "first.txt", kind: .text, mediaType: "text/plain", byteCount: 3)
        let book = ChatDraftBook(state: state, scheduler: DraftTestClock()) { _ in ("first", [item]) }
        let c = center(state, book)
        book.changed(.claude)
        c.backup()
        guard case .backupFailed = reports.last else { return XCTFail("No prior reference") }
        XCTAssertTrue(disk.backups().isEmpty)
        XCTAssertFalse(c.exportPortable(to: output, password: password))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        try disk.storeAttachment(Data("abc".utf8), id: item.id)
        XCTAssertEqual(try backup(c).conversations.first?.draftAttachments, [item])
        XCTAssertEqual(try exported(c).attachments[item.id.uuidString], Data("abc".utf8))
    }

    func testMissingPendingAttachmentLeavesTheExistingExportAloneUntilRetry() throws {
        let disk = try store()
        let prior = SavedState(conversations: [Conversation(agent: .claude, draft: "old")])
        try disk.save(prior)
        let state = host(disk, prior)
        let item = ChatAttachment(fileName: "attached.txt", kind: .text, mediaType: "text/plain", byteCount: 3)
        let book = ChatDraftBook(state: state, scheduler: DraftTestClock()) { _ in ("new", [item]) }
        let center = center(state, book)
        _ = try exported(center)
        let saved = try Data(contentsOf: output)
        book.changed(.claude)
        center.backup()
        XCTAssertTrue(disk.backups().isEmpty)
        XCTAssertFalse(center.exportPortable(to: output, password: password))
        XCTAssertEqual(try Data(contentsOf: output), saved)
        XCTAssertNotNil(book.pendingBackupDrafts())
        let bytes = Data("abc".utf8)
        try disk.storeAttachment(bytes, id: item.id)
        XCTAssertEqual(try backup(center).conversations.first?.draftAttachments, [item])
        XCTAssertEqual(try exported(center).attachments[item.id.uuidString], bytes)
    }

    func testNoPendingEditsKeepsTheExactDiskBackupAndTheSavedText() throws {
        let disk = try store()
        let prior = SavedState(conversations: [Conversation(agent: .codex, draft: "saved")])
        try disk.save(prior)
        let state = host(disk, prior)
        let book = ChatDraftBook(state: state, scheduler: DraftTestClock()) { _ in
            XCTFail("Clean desks must not be read from a composer.")
            return ("not accepted", [])
        }
        let center = center(state, book)
        center.backup()
        guard case .backedUp(let file) = reports.last else { return XCTFail("No backup") }
        XCTAssertEqual(try Data(contentsOf: file), try Data(contentsOf: disk.root.appendingPathComponent("state.aesgcm")))
        XCTAssertEqual(try exported(center).state.conversations, prior.conversations)
    }

    func testImportStillPreservesTheUnflushedClearInTheAutomaticBackup() throws {
        let disk = try store()
        let prior = SavedState(conversations: [Conversation(agent: .claude, draft: "erase")])
        try disk.save(prior)
        let state = host(disk, prior)
        let clock = DraftTestClock()
        let book = ChatDraftBook(state: state, scheduler: clock) { _ in ("", []) }
        let center = center(state, book)
        book.changed(.claude)
        let imported = SavedState(conversations: [Conversation(agent: .codex, draft: "imported")])
        center.replace(from: .portable(PortableExport(state: imported, attachments: [:])), using: Receiver())
        let file = try XCTUnwrap(disk.backups().first { $0.beforeRestore && !$0.unverified })
        let restored = try store("before-import").restore(from: file.url)
        XCTAssertEqual(restored.conversations.first?.id, prior.conversations.first?.id)
        XCTAssertEqual(restored.conversations.first?.draft, "")
        XCTAssertFalse(clock.hasPendingSave)
        XCTAssertEqual(try disk.load().conversations.first?.draft, "imported")
    }

    func testRestoreSafetyCopyKeepsFailedAutosaveAndNewerPendingClear() throws {
        for portable in [false, true] {
            let disk = try store(portable ? "import" : "restore")
            let next = SavedState(conversations: [Conversation(agent: .codex, draft: "other")])
            try disk.save(next)
            let original = try disk.backup()
            let prior = SavedState(conversations: [
                Conversation(agent: .claude, draft: "old"), Conversation(agent: .codex, draft: "erase")])
            try disk.save(prior)
            let failing = try limitedStore(disk)
            let state = host(failing, prior)
            let clock = DraftTestClock()
            let book = ChatDraftBook(state: state, scheduler: clock) { ($0 == .claude ? "unsaved" : "", []) }
            let c = center(state, book)
            book.changed(.claude)
            clock.fire()
            XCTAssertTrue(state.lastSaveFailed)
            XCTAssertNil(book.pendingBackupDrafts())
            if portable { book.changed(.codex) }
            try FileManager.default.removeItem(at: blocked)
            let input: StateRestorer.Source = portable
                ? .portable(PortableExport(state: next, attachments: [:])) : .backup(original)
            c.replace(from: input, using: Receiver())
            XCTAssertEqual(try disk.load().conversations.first?.draft, "other")
            let file = try XCTUnwrap(disk.backups().first { $0.beforeRestore && !$0.unverified })
            let copy = try store(portable ? "read-import" : "read-restore").restore(from: file.url)
            XCTAssertEqual(copy.conversations.map(\.draft), ["unsaved", portable ? "" : "erase"])
            XCTAssertFalse(clock.hasPendingSave)
        }
    }


    func testRestoreAfterARejectedSaveNeverUsesMemoryOnlyEditsAsTheSafetyCopy() throws {
        let disk = try store()
        let prior = SavedState(conversations: [Conversation(agent: .claude, draft: "disk")])
        try disk.save(prior)
        let state = host(try limitedStore(disk), prior)
        state.persist()
        XCTAssertTrue(state.lastSaveFailed)
        state.storageAvailable = false
        state.memoryOnly = true
        state.archive.conversations[0].draft = "only in memory"
        try FileManager.default.removeItem(at: blocked)
        let book = ChatDraftBook(state: state, scheduler: DraftTestClock()) { _ in ("never read", []) }
        let source = PortableExport(state: SavedState(), attachments: [:])
        center(state, book).replace(from: .portable(source), using: Receiver())
        let file = try XCTUnwrap(disk.backups().first { $0.beforeRestore && !$0.unverified })
        XCTAssertEqual(try store("copy").restore(from: file.url).conversations, prior.conversations)
    }
}
