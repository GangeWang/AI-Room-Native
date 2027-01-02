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

    func testBlockedRollbackIdentifiesOnlyTheLiveFileUntilMovedThenRestoresAndReimports() throws {
        let (stage, old) = try staged()
        try retain(stage)
        try transaction.install(id, from: stage)
        let live = root.appendingPathComponent("state.aesgcm")
        let before = try disk.read(live)
        let backup = try store(root).backup()
        let backupBytes = try disk.read(backup)
        let unrelated = UUID()
        try store(root).storeAttachment(Data([17]), id: unrelated)
        // Even identical bytes do not prove this is the installed link.
        let bytes = try disk.read(target)
        try disk.unlinkIfPresent(target)
        try disk.writeNew(bytes, to: target)
        let replacement = try XCTUnwrap(disk.entry(at: target))
        let original = try XCTUnwrap(disk.entry(at: old))
        let path = PathRules.current.native(target.path)
        let export = PortableExport(state: SavedState(settings: NativeSettings(userName: "reimported")),
                                    attachments: [id.uuidString: incoming])
        func blocked(_ error: Error) {
            XCTAssertEqual((error as? AttachmentRollbackError)?.blockedPaths, [path])
            XCTAssertFalse(error.localizedDescription.contains(path))
        }
        for _ in 0..<2 {
            let reopened = try store(root)
            XCTAssertThrowsError(try reopened.load(), "", blocked)
            XCTAssertThrowsError(try reopened.restore(from: backup), "", blocked)
            XCTAssertThrowsError(try reopened.importPortable(export), "", blocked)
            XCTAssertThrowsError(try reopened.loadAttachment(id: id))
            XCTAssertThrowsError(try reopened.storeAttachment(Data([18]), id: id))
            XCTAssertEqual(reopened.previewAttachment(id: id), .unavailable)
            XCTAssertEqual(try reopened.loadAttachment(id: unrelated), Data([17]))
            XCTAssertEqual(try disk.entry(at: target), replacement)
            XCTAssertEqual(try disk.entry(at: old), original)
            XCTAssertEqual(try disk.read(target), bytes)
            XCTAssertEqual(try disk.read(old), damaged)
            XCTAssertEqual(try disk.read(live), before)
            XCTAssertEqual(try disk.read(backup), backupBytes)
        }
        let aside = root.deletingLastPathComponent().appendingPathComponent("另存 \(UUID())", isDirectory: true)
        try disk.createPrivateDirectory(aside)
        defer { try? disk.removeDirectory(aside) }
        let kept = aside.appendingPathComponent(target.lastPathComponent)
        try FileManager.default.moveItem(at: target, to: kept)
        let reopened = try store(root)
        XCTAssertEqual(try reopened.load().settings.userName, "before")
        XCTAssertEqual(try disk.entry(at: target), original)
        XCTAssertEqual(try disk.read(target), damaged)
        XCTAssertNil(try disk.entry(at: stage))
        XCTAssertEqual(try reopened.pendingAttachmentRepairs(), AttachmentRepairs())
        XCTAssertEqual(try reopened.restore(from: backup).settings.userName, "before")
        XCTAssertThrowsError(try reopened.loadAttachment(id: id))
        XCTAssertEqual(try reopened.importPortable(export).settings.userName, "reimported")
        let finished = try store(root)
        XCTAssertEqual(try finished.load().settings.userName, "reimported")
        XCTAssertEqual(try finished.loadAttachment(id: id), incoming)
        XCTAssertEqual(try finished.loadAttachment(id: unrelated), Data([17]))
        XCTAssertEqual(try disk.entry(at: kept), replacement)
        XCTAssertEqual(try disk.read(kept), bytes)
        XCTAssertEqual(try disk.read(backup), backupBytes)
    }

    func testLateCollisionKeepsTheWholeRepairAndAccountOnHoldUntilReopen() throws {
        let local = try store(root)
        try local.save(SavedState(settings: NativeSettings(userName: "from backup")))
        let backup = try local.backup()
        try local.save(SavedState(settings: NativeSettings(userName: "current")))
        let primary = root.appendingPathComponent("state.aesgcm")
        let prior = try disk.read(primary)
        let first = UUID()
        let batch = [first, added, id] // First replace, then add, then encounter the obstruction.
        func live(_ id: UUID) -> URL { root.appendingPathComponent("attachments/\(id).aesgcm") }
        try disk.createPrivateDirectory(target.deletingLastPathComponent())
        var originals = [UUID: TransactionFiles.Entry]()
        for value in [first, id] {
            try disk.writeNew(damaged, to: live(value))
            originals[value] = try XCTUnwrap(disk.entry(at: live(value)))
        }
        let stage = try transaction.begin(ids: batch, encrypted: true, replacing: originals)
        let preparing = try store(stage)
        try preparing.save(SavedState(settings: NativeSettings(userName: "unpublished")))
        for value in batch { try preparing.storeAttachment(incoming, id: value) }
        let recovery = try transaction.retainedDirectory(for: stage)
        try transaction.retainOriginals(in: stage) { _, data in data == self.damaged }
        for value in batch { try transaction.install(value, from: stage) }
        try disk.unlinkIfPresent(target)
        let foreign = Data("third-party file".utf8)
        try disk.writeNew(foreign, to: target)
        let installed = try batch.map { try XCTUnwrap(disk.entry(at: live($0))) }
        let bytes = try batch.map { try disk.read(live($0)) }
        func untouched() throws {
            XCTAssertEqual(try disk.read(primary), prior)
            for (i, value) in batch.enumerated() {
                XCTAssertEqual(try disk.entry(at: live(value)), installed[i])
                XCTAssertEqual(try disk.read(live(value)), bytes[i])
                XCTAssertEqual(local.previewAttachment(id: value), .unavailable)
            }
            for (value, identity) in originals {
                XCTAssertEqual(try disk.entry(at: recovery.appendingPathComponent(live(value).lastPathComponent)), identity)
            }
        }
        XCTAssertThrowsError(try local.restore(from: backup))
        try untouched()
        XCTAssertThrowsError(try store(root).load())
        try untouched()
        let aside = root.deletingLastPathComponent().appendingPathComponent("conflict-\(UUID())")
        try FileManager.default.moveItem(at: target, to: aside)
        defer { try? disk.unlinkIfPresent(aside) }
        let reopened = try store(root)
        XCTAssertEqual(try reopened.load().settings.userName, "current")
        XCTAssertNil(try disk.entry(at: live(added)))
        for (value, identity) in originals { XCTAssertEqual(try disk.entry(at: live(value)), identity) }
        XCTAssertEqual(try reopened.restore(from: backup).settings.userName, "from backup")
        XCTAssertEqual(try disk.read(aside), foreign)
    }

    func testOnlyVerifiedRegularCollisionsAreListedEvenWhenOtherRepairsFail() throws {
        let alreadyRestored = UUID()
        let ids = [id, added, UUID(), UUID(), alreadyRestored]
        let active = try store(root)
        try active.save(SavedState())
        var originals = [UUID: TransactionFiles.Entry]()
        func live(_ id: UUID) -> URL { root.appendingPathComponent("attachments/\(id).aesgcm") }
        for id in ids {
            try active.storeAttachment(Data([1]), id: id)
            originals[id] = try XCTUnwrap(disk.entry(at: live(id)))
        }
        let stage = try transaction.begin(ids: ids, encrypted: true, replacing: originals)
        let preparing = try store(stage)
        try preparing.save(SavedState())
        for id in ids { try preparing.storeAttachment(Data([2]), id: id) }
        try transaction.retainOriginals(in: stage) { _, _ in true }
        for id in ids.prefix(3) { try disk.writeNew(Data([3]), to: live(id)) }
        // The third path has no staged copy to compare. The fourth is a directory.
        try disk.unlinkIfPresent(stage.appendingPathComponent("attachments/\(ids[2]).aesgcm"))
        try disk.createPrivateDirectory(live(ids[3]))
        // Even a redundant recovery link is left alone during preflight.
        let extra = try transaction.retainedDirectory(for: stage).appendingPathComponent(live(alreadyRestored).lastPathComponent)
        try disk.linkExclusive(from: extra, to: live(alreadyRestored))
        let expected = ids.prefix(2).map { PathRules.current.native(live($0).path) }.sorted()
        XCTAssertThrowsError(try active.load()) { error in
            XCTAssertEqual((error as? AttachmentRollbackError)?.blockedPaths, expected)
            XCTAssertEqual((error as? AttachmentRollbackError)?.remaining.count, 4)
        }
        for id in ids.prefix(3) { XCTAssertEqual(try disk.read(live(id)), Data([3])) }
        XCTAssertEqual(try disk.entry(at: live(ids[3]))?.kind, .directory)
        XCTAssertEqual(try disk.entry(at: extra), originals[alreadyRestored])
        XCTAssertEqual(try disk.entry(at: live(alreadyRestored)), originals[alreadyRestored])
        XCTAssertNotNil(try disk.entry(at: stage))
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
        XCTAssertThrowsError(try store(root).load()) {
            XCTAssertEqual(($0 as? AttachmentRollbackError)?.blockedPaths, [])
        }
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
