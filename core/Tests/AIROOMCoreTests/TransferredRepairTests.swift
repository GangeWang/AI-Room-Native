import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

/// Copy each individual file, so none of the old file identities or hard
/// links can be used to clean up in the destination.
final class TransferredRepairTests: XCTestCase {
    private let disk = TransactionFiles()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("moved-\(UUID())", isDirectory: true)
    private var source: URL { root.appendingPathComponent("original", isDirectory: true) }
    private var copy: URL { root.appendingPathComponent("copy", isDirectory: true) }
    private var transaction: MaterialTransaction { MaterialTransaction(root: copy) }
    private let id = UUID(), stable = UUID()
    private let replacement = Data("replacement".utf8), original = Data("invalid".utf8)
    private let unaffected = Data("unchanged".utf8)
    private var live: URL { copy.appendingPathComponent("state.aesgcm") }
    private var file: URL { copy.appendingPathComponent("attachments/\(id).aesgcm") }

    override func setUpWithError() throws { try disk.createPrivateDirectory(root) }
    override func tearDownWithError() throws { try disk.removeDirectory(root) }

    private func store(_ path: URL) throws -> LocalStateStore {
        try LocalStateStore(root: path, protector: BackupTestProtector(), exportCrypto: fixtureExportCrypto)
    }

    private func clone(_ from: URL, _ to: URL) throws {
        try disk.createPrivateDirectory(to)
        for url in try disk.children(of: from) {
            let entry = try XCTUnwrap(disk.entry(at: url))
            let target = to.appendingPathComponent(url.lastPathComponent, isDirectory: entry.kind == .directory)
            if entry.kind == .directory { try clone(url, target) }
            else {
                XCTAssertEqual(entry.kind, .regular)
                try disk.writeNew(disk.read(url), to: target)
            }
        }
    }

    private func state(_ user: String) -> SavedState {
        var value = SavedState()
        value.settings.userName = user
        return value
    }

    private func copied(published: Bool = false) throws -> URL {
        let before = try store(source), tx = MaterialTransaction(root: source)
        try before.save(state("before"))
        try before.storeAttachment(unaffected, id: stable)
        let bad = source.appendingPathComponent("attachments/\(id).aesgcm")
        try disk.writeNew(original, to: bad)
        let entry = try XCTUnwrap(disk.entry(at: bad))
        let folder = try tx.begin(ids: [id], encrypted: true, replacing: [id: entry])
        let staged = try store(folder)
        try staged.save(state("after"))
        try staged.storeAttachment(replacement, id: id)
        try tx.retainOriginals(in: folder) { $0 == self.id && $1 == self.original }
        try tx.install(id, from: folder)
        if published {
            try FilePublication.publish(folder.appendingPathComponent("state.aesgcm"), to: source.appendingPathComponent("state.aesgcm"))
        }
        try clone(source, copy)
        let moved = copy.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
        XCTAssertNotEqual(try disk.entry(at: moved), try disk.entry(at: folder))
        return moved
    }

    private func verifyBlocked<T>(_ operation: @autoclosure () throws -> T, line: UInt = #line) {
        XCTAssertThrowsError(try operation(), line: line) { error in
            XCTAssertTrue(error is MaterialTransaction.Transferred, "\(error)", line: line)
            XCTAssertTrue(error.localizedDescription.contains("完整密碼匯出檔"), line: line)
        }
    }

    private func retry() -> PortableExport {
        PortableExport(state: state("retry"), attachments: [id.uuidString: replacement, stable.uuidString: unaffected])
    }

    @MainActor
    func testUnreadableCopiedReceiptDoesNotReportACleanArchive() async throws {
        let receipt = try copied().appendingPathComponent("airoom-repair-ready")
        let local = try store(copy)
        let host = ArchiveState(persistence: local, runner: FakeCLIRunner([:]))
        let pending = AttachmentRepairs(transferred: true)
        func load() async -> Result<SavedState, Error> {
            await withCheckedContinuation { continuation in
                host.loadInBackground { continuation.resume(returning: $0) }
            }
        }
        let initial = await load()
        XCTAssertEqual(try initial.get().settings.userName, "before")
        XCTAssertEqual(host.pendingAttachmentRepair, pending)
        let evidence = try disk.read(receipt)
        do {
            #if os(Windows)
            let close = try WindowsFileFixture.denyReading(of: receipt)
            defer { close() }
            #else
            let manager = FileManager.default
            let previous = try XCTUnwrap(manager.attributesOfItem(atPath: receipt.path)[.posixPermissions])
            try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: receipt.path)
            defer { XCTAssertNoThrow(try manager.setAttributes([.posixPermissions: previous], ofItemAtPath: receipt.path)) }
            #endif
            XCTAssertThrowsError(try local.pendingAttachmentRepairs())
            let result = await load()
            XCTAssertThrowsError(try result.get())
            XCTAssertNil(host.pendingAttachmentRepair)
            host.refreshAttachmentRepair(using: local)
            XCTAssertNil(host.pendingAttachmentRepair)
        }
        XCTAssertEqual(try disk.read(receipt), evidence)
        host.refreshAttachmentRepair(using: local)
        XCTAssertEqual(host.pendingAttachmentRepair, pending)
        verifyBlocked(try local.loadAttachment(id: id))
    }

    func testDraftBackupChecksIsolationEvenWhenTheNewFileDecrypts() throws {
        _ = try copied()
        let store = try store(copy)
        let item = ChatAttachment(id: id, fileName: "new.txt", kind: .text, mediaType: "text/plain", byteCount: replacement.count)
        let topic = Conversation(agent: .claude, draft: "pending", draftAttachments: [item])
        let pending = BackupDrafts(state: SavedState(conversations: [topic]), topics: [topic.id])
        let snapshot = try disk.read(live)
        verifyBlocked(try store.backup(drafts: pending))
        XCTAssertTrue(store.backups().isEmpty)
        XCTAssertEqual(try disk.read(live), snapshot)
        _ = try store.importPortable(retry())
        XCTAssertEqual(try store.loadAttachment(id: id), replacement)
        let saved = try store.backup(drafts: pending)
        let reader = try self.store(root.appendingPathComponent("reader"))
        let restored = try reader.restore(from: saved)
        XCTAssertEqual(restored.conversations.first(where: { $0.id == topic.id })?.draftAttachments, [item])
    }

    func testCopiedInterruptedImportAllowsOnlyUnaffectedDataUntilCompleteRetry() throws {
        let folder = try copied()
        let store = try store(copy)
        let before = try disk.read(live), installed = try disk.read(file)
        verifyBlocked(try store.loadAttachment(id: id))
        XCTAssertEqual(try store.load().settings.userName, "before")
        XCTAssertEqual(try store.loadAttachment(id: stable), unaffected)
        verifyBlocked(try store.storeAttachment(Data([9]), id: id))
        verifyBlocked(try store.exportPortable(password: "test password", rounds: 10_000))
        let backup = try store.backup()
        XCTAssertEqual(try disk.read(live), before)
        XCTAssertEqual(try store.restore(from: backup).settings.userName, "before")
        XCTAssertTrue(try store.hasPendingAttachmentRepair())
        verifyBlocked(try store.loadAttachment(id: id))
        let afterRestoring = try disk.read(live)
        for attachments in [[:], [stable.uuidString: unaffected]] {
            verifyBlocked(try store.importPortable(PortableExport(state: state("partial"), attachments: attachments)))
        }
        XCTAssertEqual(try disk.read(live), afterRestoring)
        XCTAssertEqual(try disk.read(file), installed)
        XCTAssertEqual(try store.importPortable(retry()).settings.userName, "retry")
        let reopened = try self.store(copy)
        XCTAssertEqual(try reopened.load().settings.userName, "retry")
        XCTAssertFalse(try reopened.hasPendingAttachmentRepair())
        XCTAssertEqual(try reopened.loadAttachment(id: id), replacement)
        XCTAssertNoThrow(try reopened.exportPortable(password: "test password", rounds: 10_000))
        XCTAssertNil(try disk.entry(at: folder))
        let preserved = try XCTUnwrap(disk.children(of: copy).first { $0.lastPathComponent.hasPrefix("attachment-interrupted-") })
        XCTAssertEqual(try disk.read(preserved.appendingPathComponent("attachments/\(id).aesgcm")), installed)
        XCTAssertNotNil(try disk.entry(at: source.appendingPathComponent(folder.lastPathComponent)))
    }

    func testCopiedPublishedImportDoesNotReplayOrDeleteForeignStage() throws {
        let folder = try copied(published: true)
        let keep = try XCTUnwrap(disk.entry(at: folder))
        let reopened = try store(copy)
        XCTAssertFalse(try reopened.hasPendingAttachmentRepair())
        XCTAssertEqual(try reopened.load().settings.userName, "after")
        XCTAssertEqual(try reopened.loadAttachment(id: id), replacement)
        XCTAssertNoThrow(try reopened.exportPortable(password: "test password", rounds: 10_000))
        XCTAssertEqual(try disk.entry(at: folder), keep)
    }

    func testVerifiedStateRestoresWithoutPublishingTheCopiedRepair() throws {
        let folder = try copied()
        let local = try store(copy)
        let marker = folder.appendingPathComponent("airoom-repair-ready")
        let receipt = try disk.read(marker), installed = try disk.read(file)
        let origin = source.appendingPathComponent("attachments/\(id).aesgcm")
        let originalBytes = try disk.read(origin)
        let backup = try local.backup()
        try local.save(state("newer"))
        XCTAssertEqual(try local.restore(from: backup).settings.userName, "before")
        let saved = try XCTUnwrap(local.backups().first { $0.beforeRestore })
        XCTAssertEqual(try store(root.appendingPathComponent("control")).restore(from: saved.url).settings.userName, "newer")
        let opened = try store(copy)
        XCTAssertEqual(try opened.load().settings.userName, "before")
        XCTAssertTrue(try opened.hasPendingAttachmentRepair())
        verifyBlocked(try opened.loadAttachment(id: id))
        verifyBlocked(try opened.storeAttachment(Data([5]), id: id))
        verifyBlocked(try opened.exportPortable(password: "test password", rounds: 10_000))
        XCTAssertEqual(try opened.loadAttachment(id: stable), unaffected)
        XCTAssertEqual(try disk.read(file), installed)
        XCTAssertEqual(try disk.read(marker), receipt)
        XCTAssertEqual(try disk.read(origin), originalBytes)
        _ = try opened.importPortable(retry())
        XCTAssertFalse(try opened.hasPendingAttachmentRepair())
        XCTAssertEqual(try opened.loadAttachment(id: id), replacement)
        XCTAssertNoThrow(try opened.exportPortable(password: "test password", rounds: 10_000))
    }

    func testUnreadableStateRequiresCurrentConfirmationEvenWithACopiedRepair() throws {
        let folder = try copied()
        let local = try store(copy)
        let backup = try local.backup()
        let installed = try disk.read(file)
        let first = Data("damaged one".utf8), second = Data("damaged two".utf8)
        try first.write(to: FileAccessPath.url(live))
        func question(_ stale: URL?) throws -> URL {
            do {
                _ = try local.restore(from: backup, confirmedUnverifiedCopy: stale)
                XCTFail("Expected a new safety copy")
                throw CocoaError(.fileReadUnknown)
            } catch LocalBackupError.unverifiedSafetyBackup(let url) { return url }
        }
        let refused = try question(nil)
        XCTAssertEqual(try disk.read(refused), first)
        XCTAssertEqual(try disk.read(live), first)
        XCTAssertTrue(try local.hasPendingAttachmentRepair())
        try second.write(to: FileAccessPath.url(live))
        let fresh = try question(refused)
        XCTAssertNotEqual(refused, fresh)
        XCTAssertEqual(try disk.read(fresh), second)
        XCTAssertEqual(try disk.read(live), second)
        _ = try local.restore(from: backup, confirmedUnverifiedCopy: fresh)
        let reopened = try store(copy)
        XCTAssertEqual(try reopened.load().settings.userName, "before")
        XCTAssertTrue(try reopened.hasPendingAttachmentRepair())
        XCTAssertEqual(try disk.read(refused), first)
        XCTAssertEqual(try disk.read(fresh), second)
        XCTAssertEqual(try disk.read(file), installed)
        XCTAssertNotNil(try disk.entry(at: folder))
        verifyBlocked(try reopened.loadAttachment(id: id))
        verifyBlocked(try reopened.importPortable(PortableExport(state: state("empty"), attachments: [:])))
        XCTAssertEqual(try reopened.load().settings.userName, "before")
        _ = try reopened.importPortable(retry())
        XCTAssertEqual(try store(copy).loadAttachment(id: id), replacement)
    }

    func testUnreadableBackupCannotModifyAccountOrLiftAttachmentIsolation() throws {
        _ = try copied()
        let local = try store(copy)
        let backup = try local.backup()
        let before = try disk.read(live)
        try Data([3]).write(to: FileAccessPath.url(backup))
        XCTAssertThrowsError(try local.restore(from: backup))
        XCTAssertEqual(try disk.read(live), before)
        XCTAssertTrue(try local.hasPendingAttachmentRepair())
        verifyBlocked(try local.loadAttachment(id: id))
        XCTAssertFalse(local.backups().contains { $0.beforeRestore })
    }

    @MainActor
    func testCancellingTheReplacementOfAnUnreadableAccountKeepsItsCopiedRepair() async throws {
        let folder = try copied()
        let local = try store(copy)
        let backup = try local.backup()
        let unreadable = Data("original unreadable state".utf8)
        try unreadable.write(to: FileAccessPath.url(live))
        let restorer = StateRestorer()
        let result = restorer.replace(from: .backup(backup), in: local, drafts: nil)
        guard case .needsConfirmation(let saved) = result else { return XCTFail("Missing confirmation") }
        XCTAssertEqual(restorer.cancelPendingConfirmation(), saved)
        XCTAssertNil(restorer.takePendingConfirmation())
        XCTAssertEqual(try disk.read(live), unreadable)
        XCTAssertEqual(try disk.read(saved), unreadable)
        XCTAssertNotNil(try disk.entry(at: folder))
        XCTAssertTrue(try local.hasPendingAttachmentRepair())
        verifyBlocked(try local.loadAttachment(id: id))
    }

    private func stageRetry(publish: Bool) throws -> (old: URL, new: URL) {
        let old = try copied()
        let copies = try transaction.recover(acceptingCopy: true)
        XCTAssertEqual(copies.count, 1)
        let folder = try transaction.begin(ids: [], encrypted: true)
        try store(folder).save(state("retry"))
        try transaction.stageReimport(copies, in: folder)
        if publish { try FilePublication.publish(folder.appendingPathComponent("state.aesgcm"), to: live) }
        return (old, folder)
    }

    func testRetryInterruptedBeforePublicationDoesNotApproveAttachments() throws {
        let stages = try stageRetry(publish: false)
        let reopened = try store(copy)
        verifyBlocked(try reopened.loadAttachment(id: id))
        XCTAssertEqual(try reopened.load().settings.userName, "before")
        verifyBlocked(try reopened.loadAttachment(id: id))
        XCTAssertNotNil(try disk.entry(at: stages.old))
        XCTAssertNil(try disk.entry(at: stages.new))
        XCTAssertNoThrow(try reopened.importPortable(retry()))
    }

    private func assertPublished(_ old: URL) throws {
        let reopened = try store(copy)
        // Verify direct reads before load() can perform housekeeping.
        XCTAssertEqual(try reopened.loadAttachment(id: id), replacement)
        XCTAssertEqual(try reopened.load().settings.userName, "retry")
        XCTAssertEqual(try reopened.loadAttachment(id: id), replacement)
        XCTAssertNoThrow(try reopened.exportPortable(password: "test password", rounds: 10_000))
        XCTAssertNil(try disk.entry(at: old))
    }

    func testInterruptedAbortCannotTurnAnUnpublishedRetryIntoApproval() throws {
        let stages = try stageRetry(publish: false)
        let marker = stages.new.appendingPathComponent("reimport.json")
        let state = stages.new.appendingPathComponent("state.aesgcm")
        XCTAssertNotNil(try disk.entry(at: marker))
        // Simulate a recursive removal interrupted just after deleting the
        // staged state. Without the ordering guard this looks like publication.
        let interrupted = MaterialTransaction(root: copy, removeStage: { folder in
            XCTAssertEqual(folder, stages.new)
            try self.disk.unlinkIfPresent(state)
            throw CocoaError(.fileWriteNoPermission)
        })
        try interrupted.finish(stages.new)
        XCTAssertNil(try disk.entry(at: state))
        XCTAssertNil(try disk.entry(at: marker))
        XCTAssertNotNil(try disk.entry(at: stages.new))
        let reopened = try store(copy)
        verifyBlocked(try reopened.loadAttachment(id: id))
        XCTAssertEqual(try reopened.load().settings.userName, "before")
        verifyBlocked(try reopened.loadAttachment(id: id))
        verifyBlocked(try reopened.exportPortable(password: "fixture password", rounds: 10_000))
        XCTAssertNotNil(try disk.entry(at: stages.old))
        XCTAssertEqual(try reopened.importPortable(retry()).settings.userName, "retry")
        XCTAssertEqual(try reopened.loadAttachment(id: id), replacement)
    }

    func testRetryInterruptedAfterPublicationStillApprovesAttachments() throws {
        let stages = try stageRetry(publish: true)
        XCTAssertFalse(try store(copy).hasPendingAttachmentRepair())
        try assertPublished(stages.old)
    }

    private func changeProof(_ folder: URL, _ alter: (inout [String: Any]) -> Void) throws {
        let file = folder.appendingPathComponent("reimport.json")
        var proof = try XCTUnwrap(JSONSerialization.jsonObject(with: disk.read(file)) as? [[String: Any]])
        alter(&proof[0])
        try JSONSerialization.data(withJSONObject: proof).write(to: FileAccessPath.url(file))
    }

    func testChangedMarkerIdentityCannotAuthorizeAnotherCopy() throws {
        let stages = try stageRetry(publish: true)
        try changeProof(stages.new) { json in
            var marker = json["marker"] as! [String: Any]
            marker["high"] = 41
            json["marker"] = marker
        }
        let reopened = try store(copy)
        verifyBlocked(try reopened.loadAttachment(id: id))
        XCTAssertEqual(try reopened.load().settings.userName, "retry")
        verifyBlocked(try reopened.loadAttachment(id: id))
        XCTAssertNotNil(try disk.entry(at: stages.old))
    }

    #if !os(Windows)
    func testCompletedRetrySurvivesRemountWithStableDirectoryBirth() throws {
        let stages = try stageRetry(publish: true)
        let birth = try XCTUnwrap(DirectoryIdentity.read(stages.old))
        guard birth.birthSeconds != 0 || birth.birthNanoseconds != 0 else { throw XCTSkip("No creation time") }
        try changeProof(stages.new) { json in
            for key in ["directory", "marker"] {
                var info = json[key] as! [String: Any]
                info["volume"] = UInt64.max
                json[key] = info
            }
        }
        try assertPublished(stages.old)
    }
    #endif
}
