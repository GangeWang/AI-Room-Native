import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

/// Leave the actual production receipts and hard links at each interruption
/// point. A different store instance must finish without any in-memory plan.
final class InterruptedRepairTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("repair-中斷-\(UUID())")
    private let disk = TransactionFiles()
    private let id = UUID(), added = UUID()
    private let damaged = Data("old sealed bytes".utf8)
    private let incoming = Data("replacement".utf8)
    private var transaction: MaterialTransaction { MaterialTransaction(root: root) }
    private var target: URL { root.appendingPathComponent("attachments/\(id).aesgcm") }

    private func store(_ path: URL) throws -> LocalStateStore {
        try LocalStateStore(root: path, protector: BackupTestProtector(), exportCrypto: fixtureExportCrypto)
    }

    override func tearDownWithError() throws { try disk.removeDirectory(root) }

    private func staged() throws -> (URL, URL) {
        let local = try store(root)
        var state = SavedState()
        state.settings.userName = "before"
        try local.save(state)
        try disk.createPrivateDirectory(target.deletingLastPathComponent())
        try disk.writeNew(damaged, to: target)
        let old = try XCTUnwrap(disk.entry(at: target))
        let stage = try transaction.begin(ids: [id, added], encrypted: true, replacing: [id: old])
        let staged = try store(stage)
        state.settings.userName = "after"
        try staged.save(state)
        try staged.storeAttachment(incoming, id: id)
        try staged.storeAttachment(Data([2]), id: added)
        let retained = try XCTUnwrap(disk.children(of: root).first { $0.lastPathComponent.hasPrefix("attachment-recovery-") })
        return (stage, retained.appendingPathComponent(target.lastPathComponent))
    }

    private func retain(_ stage: URL) throws {
        try transaction.retainOriginals(in: stage) { $0 == self.id && $1 == self.damaged }
    }

    private func checkRollback(_ stage: URL, _ old: URL) throws {
        XCTAssertEqual(try store(root).load().settings.userName, "before")
        XCTAssertEqual(try disk.read(target), damaged)
        XCTAssertEqual(try store(root).attachmentIDs(), [id])
        XCTAssertNil(try disk.entry(at: stage))
        XCTAssertNil(try disk.entry(at: old.deletingLastPathComponent()))
        try transaction.recover()
        XCTAssertEqual(try disk.read(target), damaged)
    }

    func testRestartAfterRetainingButBeforeRemovingTheOriginal() throws {
        let (stage, old) = try staged()
        let stop = MaterialTransaction(root: root, removeLink: { _ in throw CocoaError(.fileWriteNoPermission) })
        XCTAssertThrowsError(try stop.retainOriginals(in: stage) { _, _ in true })
        XCTAssertEqual(try disk.entry(at: old), try disk.entry(at: target))
        try checkRollback(stage, old)
    }

    func testRestartBeforeInstallingReplacementRestoresSameFile() throws {
        let (stage, old) = try staged()
        let identity = try XCTUnwrap(disk.entry(at: target))
        try retain(stage)
        XCTAssertNil(try disk.entry(at: target))
        XCTAssertEqual(try disk.read(old), damaged)
        try checkRollback(stage, old)
        XCTAssertEqual(try disk.entry(at: target), identity)
    }

    func testRestartAfterInstallationRestoresOriginalAndRemovesOnlyNewLinks() throws {
        let (stage, old) = try staged()
        try retain(stage)
        try transaction.install(id, from: stage)
        try transaction.install(added, from: stage)
        let active = try store(root)
        XCTAssertFalse(try active.hasPendingAttachmentRepair())
        XCTAssertEqual(try active.pendingAttachmentRepairs(), AttachmentRepairs(local: true))
        XCTAssertEqual(active.previewAttachment(id: id), .unavailable)
        for value in [id, added] {
            XCTAssertThrowsError(try active.loadAttachment(id: value)) {
                XCTAssertTrue($0 is MaterialTransaction.Unpublished)
            }
            XCTAssertThrowsError(try active.storeAttachment(Data([7]), id: value)) {
                XCTAssertTrue($0 is MaterialTransaction.Unpublished)
            }
        }
        try checkRollback(stage, old)
    }

    func testRestartAfterStatePublicationKeepsRepairAndIndependentOriginal() throws {
        let (stage, old) = try staged()
        try retain(stage)
        try transaction.install(id, from: stage)
        try transaction.install(added, from: stage)
        try FilePublication.publish(stage.appendingPathComponent("state.aesgcm"), to: root.appendingPathComponent("state.aesgcm"))
        XCTAssertEqual(try store(root).pendingAttachmentRepairs(), AttachmentRepairs())
        XCTAssertEqual(try store(root).previewAttachment(id: id), .ready(incoming))
        XCTAssertEqual(try store(root).load().settings.userName, "after")
        XCTAssertEqual(try store(root).loadAttachment(id: id), incoming)
        XCTAssertEqual(try disk.read(old), damaged)
        XCTAssertNotEqual(try disk.entry(at: old), try disk.entry(at: target))
        XCTAssertNil(try disk.entry(at: stage))
    }

    func testRestoreRefusesToPublishAccountWhileAttachmentRollbackIsBlocked() throws {
        let donor = try store(root.appendingPathComponent("donor"))
        var saved = SavedState()
        saved.settings.userName = "backup"
        try donor.save(saved)
        let backup = try donor.backup()
        let (stage, old) = try staged()
        try retain(stage)
        try transaction.install(id, from: stage)
        try disk.unlinkIfPresent(target)
        let external = Data("owner edit".utf8)
        try disk.writeNew(external, to: target)
        let active = try store(root)
        let live = root.appendingPathComponent("state.aesgcm")
        let before = try disk.read(live)
        XCTAssertThrowsError(try active.restore(from: backup)) { XCTAssertTrue($0 is AttachmentRollbackError, "\($0)") }
        XCTAssertEqual(try disk.read(live), before)
        XCTAssertEqual(try disk.read(target), external)
        XCTAssertEqual(try disk.read(old), damaged)
        XCTAssertNotNil(try disk.entry(at: stage))
        try disk.unlinkIfPresent(target)
        XCTAssertEqual(try active.restore(from: backup).settings.userName, "backup")
        XCTAssertEqual(try store(root).load().settings.userName, "backup")
        XCTAssertEqual(try disk.read(target), damaged)
        XCTAssertNil(try disk.entry(at: stage))
    }

    func testRollbackWillNotReplaceAnExternalFileAndCanRetry() throws {
        let (stage, old) = try staged()
        try retain(stage)
        try transaction.install(id, from: stage)
        try disk.unlinkIfPresent(target)
        let external = Data("not ours".utf8)
        try disk.writeNew(external, to: target)
        XCTAssertThrowsError(try transaction.recover())
        XCTAssertEqual(try disk.read(target), external)
        XCTAssertEqual(try disk.read(old), damaged)
        XCTAssertNotNil(try disk.entry(at: stage))
        try disk.unlinkIfPresent(target)
        try checkRollback(stage, old)
    }

    func testRollbackRejectsSubstitutedRecoveryFileEvenWithTheSameBytes() throws {
        let (stage, old) = try staged()
        try retain(stage)
        let original = root.appendingPathComponent("owner")
        try disk.linkExclusive(from: old, to: original)
        try disk.unlinkIfPresent(old)
        try disk.writeNew(damaged, to: old)
        XCTAssertThrowsError(try transaction.recover())
        XCTAssertNil(try disk.entry(at: target))
        XCTAssertNotNil(try disk.entry(at: stage))
        try disk.unlinkIfPresent(old)
        try disk.linkExclusive(from: original, to: old)
        try checkRollback(stage, old)
    }

    func testContentChangedDuringStagingIsNotReplaced() throws {
        let (stage, old) = try staged()
        let changed = Data("now readable".utf8)
        try changed.write(to: target)
        XCTAssertThrowsError(try retain(stage))
        XCTAssertEqual(try disk.read(target), changed)
        try transaction.recover()
        XCTAssertEqual(try disk.read(target), changed)
        XCTAssertNil(try disk.entry(at: old))
    }

    func testReplacementBetweenPlanningAndRetainingDoesNotLeaveAStuckTransaction() throws {
        let (stage, old) = try staged()
        let other = root.appendingPathComponent("owner")
        try disk.linkExclusive(from: target, to: other)
        try disk.unlinkIfPresent(target)
        let external = Data("owner edition".utf8)
        try disk.writeNew(external, to: target)
        XCTAssertThrowsError(try retain(stage))
        try transaction.recover()
        XCTAssertEqual(try disk.read(target), external)
        XCTAssertEqual(try disk.read(other), damaged)
        XCTAssertNil(try disk.entry(at: stage))
        XCTAssertNil(try disk.entry(at: old))
    }

    func testRestartBlocksMixedStateUntilOriginalIsAvailableAgain() throws {
        let (stage, old) = try staged()
        try retain(stage)
        try transaction.install(id, from: stage)
        let offline = root.appendingPathComponent("offline")
        try disk.linkExclusive(from: old, to: offline)
        try disk.unlinkIfPresent(old)
        XCTAssertThrowsError(try store(root).load()) { XCTAssertTrue($0 is AttachmentRollbackError) }
        XCTAssertEqual(try disk.read(offline), damaged)
        XCTAssertNotNil(try disk.entry(at: stage))
        XCTAssertEqual(try store(root).pendingAttachmentRepairs(), AttachmentRepairs(local: true))
        try disk.linkExclusive(from: offline, to: old)
        try checkRollback(stage, old)
        XCTAssertEqual(try store(root).pendingAttachmentRepairs(), AttachmentRepairs())
    }

    func testInvalidActiveReceiptCannotExportAStateWithMissingAttachments() throws {
        let (stage, old) = try staged()
        try retain(stage)
        let receipt = stage.appendingPathComponent("airoom-repair-ready")
        let valid = try disk.read(receipt)
        try Data("unreadable".utf8).write(to: receipt)
        XCTAssertThrowsError(try store(root).exportPortable(password: "source only", rounds: 10_000)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileReadCorruptFile)
        }
        XCTAssertNotNil(try disk.entry(at: stage))
        XCTAssertEqual(try disk.read(old), damaged)
        try valid.write(to: receipt)
        try checkRollback(stage, old)
    }

    func testFailureRemovingOnlyTheRedundantNameDoesNotBlockOpening() throws {
        let (stage, kept) = try staged()
        let stop = MaterialTransaction(root: root, removeLink: { _ in throw CocoaError(.fileWriteNoPermission) })
        XCTAssertThrowsError(try stop.retainOriginals(in: stage) { _, _ in true })
        let current = try XCTUnwrap(disk.entry(at: target))
        XCTAssertEqual(try disk.entry(at: kept), current)
        XCTAssertNoThrow(try stop.recover(openingState: true))
        XCTAssertEqual(try store(root).load().settings.userName, "before")
        XCTAssertEqual(try disk.entry(at: target), current)
        XCTAssertEqual(try disk.entry(at: kept), current)
        XCTAssertEqual(try disk.read(target), damaged)
        XCTAssertNil(try disk.entry(at: stage))
        try store(root).storeAttachment(Data([1]), id: added)
        XCTAssertEqual(try store(root).loadAttachment(id: added), Data([1]))
    }

    func testAlreadyRestoredOriginalDoesNotRequireAccessToAnExtraLink() throws {
        let (stage, kept) = try staged()
        let stop = MaterialTransaction(root: root, removeLink: { _ in throw CocoaError(.fileWriteNoPermission) })
        XCTAssertThrowsError(try stop.retainOriginals(in: stage) { _, _ in true })
        let elsewhere = root.appendingPathComponent("offline", isDirectory: true)
        try FileManager.default.moveItem(at: kept.deletingLastPathComponent(), to: elsewhere)
        XCTAssertEqual(try store(root).load().settings.userName, "before")
        XCTAssertEqual(try disk.read(target), damaged)
        XCTAssertEqual(try disk.read(elsewhere.appendingPathComponent(kept.lastPathComponent)), damaged)
        XCTAssertNil(try disk.entry(at: stage))
    }

    func testReceiptWithoutAnchorStillRecoversOnOriginalVolume() throws {
        let (stage, kept) = try staged()
        try retain(stage)
        let marker = stage.appendingPathComponent("airoom-repair-ready")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: disk.read(marker)) as? [String: Any])
        var repair = try XCTUnwrap(json["repair"] as? [String: Any])
        repair["anchor"] = nil
        json["repair"] = repair
        try JSONSerialization.data(withJSONObject: json).write(to: marker)
        try checkRollback(stage, kept)
    }

    #if !os(Windows)
    func testRemountRebindsOnlyIdentifiersFromTheSameVolume() throws {
        let (stage, kept) = try staged()
        try retain(stage)
        try transaction.install(id, from: stage)
        let marker = stage.appendingPathComponent("airoom-repair-ready")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: disk.read(marker)) as? [String: Any])
        var repair = try XCTUnwrap(json["repair"] as? [String: Any])
        guard repair["anchor"] != nil else { throw XCTSkip("No creation time") }
        for key in ["vault", "recovery"] {
            var location = try XCTUnwrap(repair[key] as? [String: Any])
            location["volume"] = UInt64.max
            repair[key] = location
        }
        var originals = try XCTUnwrap(repair["originals"] as? [Any])
        var entry = try XCTUnwrap(originals.last as? [String: Any])
        entry["volume"] = UInt64.max
        originals[originals.count - 1] = entry
        repair["originals"] = originals
        json["repair"] = repair
        try JSONSerialization.data(withJSONObject: json).write(to: marker)
        try checkRollback(stage, kept)
    }
    #endif

}
