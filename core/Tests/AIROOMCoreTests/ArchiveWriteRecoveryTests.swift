import AIROOMFiles
import Dispatch
import Foundation
import XCTest
@testable import AIROOMCore

/// Each test has its own device fixture. Leave a registered write unfinished
/// at the same boundary as a killed writer, then open through another store.
final class ArchiveWriteRecoveryTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("qa-\(UUID())", isDirectory: true)
    private let fm = FileManager.default
    private let disk = TransactionFiles()
    private let device = BackupTestProtector()
    private var backups: URL { root.appendingPathComponent("backups", isDirectory: true) }
    private var state: URL { root.appendingPathComponent("state.aesgcm") }
    private let bytes = Data("fixture: temporary sealed data".utf8)
    private var owner: ArchiveWriteRecovery { ArchiveWriteRecovery(root: root, protector: device) }

    private struct Stage {
        let folder: URL, file: URL, receipt: URL
    }

    private func store(_ key: (any StateProtector)? = nil) throws -> LocalStateStore {
        try LocalStateStore(root: root, protector: key ?? device, exportCrypto: fixtureExportCrypto)
    }

    override func setUpWithError() throws {
        var saved = SavedState()
        saved.settings.userName = "unchanged"
        try store().save(saved)
        _ = try store().backup()
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

    private func present(_ url: URL) throws -> Bool { try disk.entry(at: url) != nil }

    private func markers() throws -> Set<URL> {
        Set(try disk.children(of: root).filter { $0.lastPathComponent.hasPrefix(".airoom-") &&
            !$0.lastPathComponent.hasSuffix(".lock") })
    }

    private func stage(_ output: ArchiveWriteRecovery.Output = .state) throws -> Stage {
        let id = UUID(), before = try markers()
        let folder = output.parent(root).appendingPathComponent(".write-\(id)", isDirectory: true)
        let file = folder.appendingPathComponent(output.name)
        try MaterialTransaction(root: root).locked {
            try disk.createPrivateDirectory(folder)
            try disk.writeNew(bytes, to: file)
            XCTAssertNotNil(owner.track(output, stage: id, expected: bytes))
        }
        let added = try markers().subtracting(before)
        XCTAssertEqual(added.count, 1)
        return Stage(folder: folder, file: file, receipt: try XCTUnwrap(added.first))
    }

    private func stagedBackup() throws -> (slot: ArchiveWriteRecovery.Output, file: URL) {
        let slot = ArchiveWriteRecovery.Output.backup(UUID())
        let url = backups.appendingPathComponent(slot.name)
        try MaterialTransaction(root: root).locked {
            try fm.copyItem(at: state, to: url)
            XCTAssertNotNil(owner.track(slot))
        }
        return (slot, url)
    }

    private func reopen(_ key: (any StateProtector)? = nil) throws {
        XCTAssertEqual(try store(key).load().settings.userName, "unchanged")
    }

    func testOnlyRegisteredNamesAreCollectedAndReopeningAgainIsQuiet() throws {
        let staged = try stage(), pending = try stagedBackup()
        let unclaimed = root.appendingPathComponent(".write-\(UUID())", isDirectory: true)
        let lookalike = backups.appendingPathComponent(".backup-\(UUID())")
        try fm.createDirectory(at: unclaimed, withIntermediateDirectories: false)
        let old = unclaimed.appendingPathComponent("state.aesgcm")
        try fm.copyItem(at: state, to: old)
        try fm.copyItem(at: state, to: lookalike)
        let formal = try XCTUnwrap(store().backups().first?.url)
        let primary = try disk.read(state)
        for _ in 0..<2 {
            try reopen()
            XCTAssertFalse(try present(staged.folder))
            XCTAssertFalse(try present(pending.file))
            XCTAssertTrue(try markers().isEmpty)
            for url in [state, formal, old, lookalike] { XCTAssertEqual(try disk.read(url), primary) }
        }
    }

    func testAStoppedDraftBeforeAndAfterPublicationCleansBothTemporaryNames() throws {
        for published in [false, true] {
            let prior = try stagedBackup()
            let replacement = try stage(prior.slot)
            if published { try FilePublication.publish(replacement.file, to: prior.file) }
            try reopen()
            XCTAssertFalse(try present(prior.file))
            XCTAssertFalse(try present(replacement.folder))
            XCTAssertTrue(try markers().isEmpty)
        }
    }

    func testSameBytesUnderANewIdentityAndAnUnrecognizedSiblingAreUntouched() throws {
        let first = try stage(), second = try stage(), backup = try stagedBackup()
        for file in [first.file, backup.file] {
            let data = try disk.read(file)
            try fm.moveItem(at: file, to: root.appendingPathComponent(UUID().uuidString))
            try disk.writeNew(data, to: file)
        }
        let extra = second.folder.appendingPathComponent("written-by-owner.txt")
        try disk.writeNew(bytes, to: extra)
        let proofs = try markers()
        try reopen()
        for file in [first.file, second.file, extra, backup.file] { XCTAssertTrue(try present(file)) }
        XCTAssertEqual(try markers(), proofs)
        try fm.removeItem(at: extra)
        try reopen()
        XCTAssertFalse(try present(second.folder))
        XCTAssertTrue(try present(first.file))
    }

    func testReplacingJustTheDirectoryDoesNotAuthorizeDeletingItsOriginalChild() throws {
        let pending = try stage()
        let held = root.appendingPathComponent("original", isDirectory: true)
        try fm.moveItem(at: pending.folder, to: held)
        try disk.createPrivateDirectory(pending.folder)
        try fm.moveItem(at: held.appendingPathComponent("state.aesgcm"), to: pending.file)
        try reopen()
        XCTAssertEqual(try disk.read(pending.file), bytes)
        XCTAssertTrue(try present(pending.receipt))
    }

    func testEditedPayloadAndExtraHardLinkSurviveEvenWithAValidReceipt() throws {
        let edited = try stage(), linked = try stage(), copy = try stagedBackup()
        let replacement = Data(repeating: 0x41, count: bytes.count)
        let writer = try FileHandle(forWritingTo: edited.file)
        try writer.write(contentsOf: replacement)
        try writer.close()
        let alias = root.appendingPathComponent("keep-me")
        try disk.linkExclusive(from: linked.file, to: alias)
        let backupAlias = root.appendingPathComponent("keep-copy")
        try disk.linkExclusive(from: copy.file, to: backupAlias)
        try reopen()
        XCTAssertEqual(try disk.read(edited.file), replacement)
        XCTAssertEqual(try disk.read(linked.file), bytes)
        XCTAssertEqual(try disk.read(alias), bytes)
        XCTAssertEqual(try disk.entry(at: copy.file), try disk.entry(at: backupAlias))
    }

    func testSameNameLinksNeverRedirectReclamation() throws {
        let item = try stage(), directory = try stage(), receipt = try stage(), backup = try stagedBackup()
        for url in [item.file, directory.folder, receipt.receipt, backup.file] {
            let original = root.appendingPathComponent(UUID().uuidString)
            try fm.moveItem(at: url, to: original)
            try fm.createSymbolicLink(at: url, withDestinationURL: original)
        }
        try reopen()
        for url in [item.file, directory.folder, receipt.receipt, backup.file] {
            XCTAssertEqual(try disk.entry(at: url)?.kind, .other)
        }
        XCTAssertEqual(try disk.read(item.file), bytes)
        XCTAssertEqual(try disk.read(directory.file), bytes)
        XCTAssertEqual(try disk.read(receipt.file), bytes)
        XCTAssertEqual(try disk.read(backup.file), try disk.read(state))
    }

    func testMissingCopiedRenamedAndIncompleteProofsDoNotPreventOpeningOrGrowOnRead() throws {
        let missing = try stage(), copied = try stage(), renamed = try stage(), partial = try stage()
        try fm.moveItem(at: missing.receipt, to: root.appendingPathComponent("withheld"))
        let original = root.appendingPathComponent("original-proof")
        try fm.moveItem(at: copied.receipt, to: original)
        try fm.copyItem(at: original, to: copied.receipt)
        let other = root.appendingPathComponent(".airoom-writer-\(UUID())")
        try fm.moveItem(at: renamed.receipt, to: other)
        let broken = try FileHandle(forWritingTo: partial.receipt)
        try broken.truncate(atOffset: 0)
        try broken.close()
        let before = try markers()
        for _ in 0..<3 {
            try reopen()
            XCTAssertEqual(try markers(), before)
            for stage in [missing, copied, renamed, partial] { XCTAssertEqual(try disk.read(stage.file), bytes) }
        }
    }

    func testAnotherRootCannotAdoptMovedStagesAndTheirReceipts() throws {
        let staged = try stage(), backup = try stagedBackup()
        let other = root.appendingPathComponent("another-store", isDirectory: true)
        let target = try LocalStateStore(root: other, protector: device, exportCrypto: nil)
        for url in try Array(markers()) + [staged.folder, backups] {
            try fm.moveItem(at: url, to: other.appendingPathComponent(url.lastPathComponent))
        }
        _ = try target.load()
        XCTAssertEqual(try disk.read(other.appendingPathComponent(staged.folder.lastPathComponent)
            .appendingPathComponent("state.aesgcm")), bytes)
        XCTAssertTrue(try present(other.appendingPathComponent("backups").appendingPathComponent(backup.file.lastPathComponent)))
    }

    func testAnOriginalTemporaryCopyInAReplacedBackupFolderIsNotOwned() throws {
        let copy = try stagedBackup()
        let previous = root.appendingPathComponent("previous", isDirectory: true)
        try fm.moveItem(at: backups, to: previous)
        try disk.createPrivateDirectory(backups)
        try fm.moveItem(at: previous.appendingPathComponent(copy.file.lastPathComponent), to: copy.file)
        try reopen()
        XCTAssertEqual(try disk.read(copy.file), try disk.read(state))
        XCTAssertEqual(try markers().count, 1)
    }

    func testOnlyTheLiveJournalWriterMayCleanItsOwnUnpublishedFile() throws {
        for replace in [false, true] {
            let journal = root.appendingPathComponent(".pending-project-\(UUID())")
            let files = SealedFiles(protector: device, publish: { source, _ in
                if replace {
                    let stored = source.deletingLastPathComponent().deletingLastPathComponent()
                        .appendingPathComponent("moved-aside")
                    try FileManager.default.moveItem(at: source, to: stored)
                    try FileManager.default.copyItem(at: stored, to: source)
                }
                throw CocoaError(.fileWriteUnknown)
            }, setPermissions: { _ in })
            XCTAssertThrowsError(try files.write(bytes, to: journal))
            XCTAssertTrue(try markers().isEmpty)
            try reopen()
            let current = try disk.children(of: root).filter { $0.lastPathComponent.hasPrefix(".write-") }
            XCTAssertEqual(current.count, replace ? 1 : 0)
            if replace {
                let file = try XCTUnwrap(current.first).appendingPathComponent(journal.lastPathComponent)
                XCTAssertEqual(try disk.read(file), bytes)
            }
        }
    }

    func testAnOpenTemporaryFileCannotBeConsumedUntilItsHolderLeaves() throws {
        let item = try stage()
        try ArchiveStagingFiles.inspect(item.file, deleting: false) { _, _ in
            try reopen()
            XCTAssertTrue(try present(item.file))
            XCTAssertTrue(try present(item.receipt))
            return false
        }
        try reopen()
        XCTAssertFalse(try present(item.folder))
        XCTAssertTrue(try markers().isEmpty)
    }

    private final class Gate: StateProtector {
        private let device = BackupTestProtector()
        var accountWrites = 0, proofWrites = 0, proofReads = 0
        var onSealProof: (() throws -> Void)?
        var refuseRead = false, refuseWrite = false

        func seal(_ value: Data) throws -> Data {
            if (try? JSONDecoder().decode(SavedState.self, from: value)) != nil {
                accountWrites += 1
                if refuseWrite { throw StateProtectionError.encryptionUnavailable }
            } else {
                proofWrites += 1
                try onSealProof?()
            }
            return try device.seal(value)
        }

        func open(_ data: Data) throws -> Data {
            let clear = try device.open(data)
            if (try? JSONDecoder().decode(SavedState.self, from: clear)) == nil {
                proofReads += 1
                if refuseRead { throw StateProtectionError.invalidCiphertext }
            }
            return clear
        }
    }

    func testDeviceFailureCannotReplaceThePrimaryOrTurnProofFailureIntoRepeatedWrites() throws {
        let gate = Gate()
        let diskStore = try store(gate)
        let saved = try diskStore.load()
        let old = try disk.read(state)
        gate.refuseWrite = true
        XCTAssertThrowsError(try diskStore.save(saved))
        XCTAssertEqual(gate.accountWrites, 1)
        XCTAssertEqual(gate.proofWrites, 0)
        XCTAssertEqual(try disk.read(state), old)
        gate.refuseWrite = false
        gate.onSealProof = { throw StateProtectionError.encryptionUnavailable }
        try diskStore.save(saved)
        _ = try diskStore.backup()
        XCTAssertTrue(try markers().isEmpty)
        XCTAssertEqual(gate.accountWrites, 2)
        XCTAssertEqual(gate.proofWrites, 2)
        for _ in 0..<2 { try reopen(gate) }
        XCTAssertEqual(gate.accountWrites, 2)
        XCTAssertEqual(gate.proofWrites, 2)
    }

    func testAnUnreadableProofStaysForARetryWithoutResealingOrBlockingState() throws {
        let gate = Gate(), pending = try stage()
        gate.refuseRead = true
        for _ in 0..<2 {
            try reopen(gate)
            XCTAssertTrue(try present(pending.file))
            XCTAssertTrue(try present(pending.receipt))
        }
        XCTAssertEqual(gate.proofReads, 2)
        XCTAssertEqual(gate.proofWrites, 0)
        gate.refuseRead = false
        try reopen(gate)
        XCTAssertFalse(try present(pending.folder))
        XCTAssertFalse(try present(pending.receipt))
    }

    func testReceiptWriterCannotReenterThroughAnotherStoreOnTheSameThread() throws {
        let gate = Gate(), other = try store()
        var refused = 0
        gate.onSealProof = {
            do { _ = try other.load(); XCTFail("Nested open saw a half-written receipt.") }
            catch TransactionFiles.AccessError.reentrant { refused += 1 }
        }
        let primary = try store(gate)
        try primary.save(try other.load())
        _ = try primary.backup()
        XCTAssertEqual(refused, 2)
        XCTAssertEqual(gate.accountWrites, 1)
        XCTAssertEqual(gate.proofWrites, 2)
        XCTAssertTrue(try markers().isEmpty)
    }

    private func shelf() -> StateBackups {
        let files = SealedFiles(protector: device, publish: { try FilePublication.publish($0, to: $1) },
                                setPermissions: { _ in })
        return StateBackups(directory: backups, state: state, files: files, migrate: {})
    }

    func testMetadataErrorsBeforeAndAfterBothBackupUpdatesLeaveNoNewTemporaryNames() throws {
        let original = try disk.read(state), before = try disk.children(of: backups)
        for point in [1, 2] {
            for applied in [false, true] {
                var shelf = shelf()
                var calls = 0
                let live = shelf.applyMetadata
                shelf.applyMetadata = { url, attributes in
                    calls += 1
                    if calls != point || applied { try live(url, attributes) }
                    if calls == point {
                        // A real metadata syscall reaching a non-directory.
                        try live(url.appendingPathComponent("invalid"), attributes)
                    }
                }
                let edits = BackupDrafts(unsaved: SavedState(), pending: nil)
                XCTAssertThrowsError(try MaterialTransaction(root: root).locked {
                    try shelf.make(beforeRestore: false, drafts: edits)
                })
                XCTAssertEqual(calls, point)
                XCTAssertEqual(try disk.children(of: backups), before)
                XCTAssertTrue(try markers().isEmpty)
                XCTAssertEqual(try disk.read(state), original)
            }
        }
    }

    func testMetadataFailureCannotDeleteAnotherFilePutInTheSameSlot() throws {
        for point in [1, 2] {
            var shelf = shelf(), calls = 0
            let previous = root.appendingPathComponent("previous-\(point)")
            var replaced: URL?
            let live = shelf.applyMetadata
            shelf.applyMetadata = { [fm] url, attributes in
                calls += 1
                try live(url, attributes)
                if calls == point {
                    try fm.moveItem(at: url, to: previous)
                    try fm.copyItem(at: previous, to: url)
                    replaced = url
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            let edits = BackupDrafts(unsaved: SavedState(), pending: nil)
            XCTAssertThrowsError(try MaterialTransaction(root: root).locked {
                try shelf.make(beforeRestore: false, drafts: edits)
            })
            let slot = try XCTUnwrap(replaced)
            let expected = try disk.read(previous)
            XCTAssertEqual(try disk.read(slot), expected)
            try reopen()
            XCTAssertEqual(try disk.read(slot), expected)
            XCTAssertEqual(try disk.read(previous), expected)
        }
    }

    #if os(macOS)
    func testOnlyTheCreationDateChosenBeforeBackupIsAllowedToChange() throws {
        let slot = ArchiveWriteRecovery.Output.backup(UUID(), creation: Date())
        let file = backups.appendingPathComponent(slot.name)
        try MaterialTransaction(root: root).locked {
            try fm.copyItem(at: state, to: file)
            XCTAssertNotNil(owner.track(slot))
        }
        let older = Date(timeIntervalSince1970: 1_000_000_000)
        try fm.setAttributes([.creationDate: older], ofItemAtPath: file.path)
        try reopen()
        XCTAssertEqual(try disk.read(file), try disk.read(state))
        XCTAssertEqual(try markers().count, 1)
    }
    #endif
}
