import AIROOMFiles
import Dispatch
import Foundation
import XCTest
@testable import AIROOMCore

/// Two independent stores share one real directory. Hold one operation at
/// a known filesystem boundary and start the other on a separate queue.
final class ConcurrentMaterialAccessTests: XCTestCase {
    private enum Timeout: Error { case enter, release, start, finish }

    private final class Pause: @unchecked Sendable {
        private let entered = DispatchSemaphore(value: 0)
        private let released = DispatchSemaphore(value: 0)

        func stop() throws {
            entered.signal()
            guard released.wait(timeout: .now() + 15) == .success else { throw Timeout.release }
        }

        func waitForEntry() throws {
            guard entered.wait(timeout: .now() + 5) == .success else { throw Timeout.enter }
        }

        func resume() { released.signal() }
    }

    /// Only read the result after the worker has finished. A recursive file
    /// lock must fail this case instead of wedging the test executable.
    private final class Call<Value: Sendable>: @unchecked Sendable {
        private let started = DispatchSemaphore(value: 0)
        private let finished = DispatchGroup()
        private let lock = NSLock()
        private var outcome: Result<Value, Error>?

        init(_ operation: @escaping @Sendable () throws -> Value) {
            finished.enter()
            DispatchQueue(label: "AIROOM material test").async { [self] in
                defer { finished.leave() }
                started.signal()
                let result = Result(catching: operation)
                lock.withLock { outcome = result }
            }
        }

        func expectWaiting(file: StaticString, line: UInt) throws {
            guard started.wait(timeout: .now() + 5) == .success else { throw Timeout.start }
            XCTAssertEqual(finished.wait(timeout: .now() + .milliseconds(150)), .timedOut,
                           "The second operation returned while the first was paused.", file: file, line: line)
        }

        func result(within timeout: TimeInterval = 10) throws -> Result<Value, Error> {
            guard finished.wait(timeout: .now() + timeout) == .success, let value = lock.withLock({ outcome })
            else { throw Timeout.finish }
            return value
        }
    }

    private func overlap<A: Sendable, B: Sendable>(
        _ first: @escaping @Sendable (Pause) throws -> A,
        inspect: () throws -> Void = {},
        with second: @escaping @Sendable () throws -> B,
        file: StaticString = #filePath, line: UInt = #line
    ) throws -> (Result<A, Error>, Result<B, Error>) {
        let pause = Pause()
        let leader = Call { try first(pause) }
        let follower: Call<B>
        do {
            defer { pause.resume() }
            try pause.waitForEntry()
            // Read only the fixture bytes here. A public API on this thread
            // would wait for the very lock the test has to release.
            try inspect()
            follower = Call(second)
            try follower.expectWaiting(file: file, line: line)
        }
        return try (leader.result(), follower.result())
    }

    private struct PausedReader: StateProtector {
        let pause: Pause
        func seal(_ plaintext: Data) throws -> Data { try BackupTestProtector().seal(plaintext) }
        func open(_ ciphertext: Data) throws -> Data {
            try pause.stop()
            return try BackupTestProtector().open(ciphertext)
        }
    }

    private struct Fixture: Sendable {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("m-\(UUID())", isDirectory: true)
        let id = UUID(), other = UUID()
        let damaged = Data("AIROOM1\n".utf8) + Data([0, 1, 2])
        let replacement = Data("import".utf8), local = Data("later write".utf8), stable = Data("unrelated".utf8)
        var file: URL { root.appendingPathComponent("attachments/\(id).aesgcm") }
        var stateFile: URL { root.appendingPathComponent("state.aesgcm") }

        func store() throws -> LocalStateStore {
            try LocalStateStore(root: root, protector: BackupTestProtector())
        }

        func state(_ name: String) -> SavedState {
            var value = SavedState()
            value.settings.userName = name
            return value
        }

        func prepare() throws {
            let original = try store()
            try original.save(state("before"))
            try original.storeAttachment(stable, id: other)
            try TransactionFiles().writeNew(damaged, to: file)
        }

        func incoming(_ bytes: Data? = nil) -> PortableExport {
            PortableExport(state: state("after"), attachments: [id.uuidString: bytes ?? replacement])
        }

        enum Stop: Sendable { case staging, publishing, fail, cancel }

        func repairing(_ pause: Pause, at point: Stop) throws -> String {
            let writer = try LocalStateStore(root: root, protector: BackupTestProtector(), publish: { source, target in
                if target == stateFile, point != .staging {
                    try pause.stop()
                    if point == .fail { throw CocoaError(.fileWriteNoPermission) }
                    if point == .cancel { throw CancellationError() }
                }
                try FilePublication.publish(source, to: target)
            }, setFilePermissions: { temporary in
                if point == .staging, temporary.lastPathComponent == file.lastPathComponent { try pause.stop() }
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
            })
            return try writer.importPortable(incoming()).settings.userName
        }

        /// Recreate the repair directory under another identity, as when a
        /// complete data tree is copied before publishing the staged state.
        func leaveCopiedRepair() throws {
            let disk = TransactionFiles()
            let tx = MaterialTransaction(root: root)
            let entry = try XCTUnwrap(disk.entry(at: file))
            let stage = try tx.begin(ids: [id], encrypted: true, replacing: [id: entry])
            let staged = try LocalStateStore(root: stage, protector: BackupTestProtector())
            try staged.save(state("unpublished"))
            try staged.storeAttachment(replacement, id: id)
            try tx.retainOriginals(in: stage) { $0 == id && $1 == damaged }
            try tx.install(id, from: stage)
            let original = root.appendingPathComponent("source", isDirectory: true)
            try FileManager.default.moveItem(at: stage, to: original)
            try FileManager.default.copyItem(at: original, to: stage)
            XCTAssertNotEqual(try disk.entry(at: original), try disk.entry(at: stage))
        }
    }

    private let fixture = Fixture()

    override func setUpWithError() throws {
        let f = fixture
        try Call { try f.prepare() }.result().get()
    }

    override func tearDownWithError() throws { try TransactionFiles().removeDirectory(fixture.root) }

    private func assertDamage(_ read: Result<Data, Error>, line: UInt = #line) {
        XCTAssertThrowsError(try read.get(), line: line) {
            guard case StateProtectionError.invalidCiphertext = $0 else {
                return XCTFail("Expected the original ciphertext error, got \($0)", line: line)
            }
        }
    }

    private func checkLive(_ owner: String, _ expected: Data, line: UInt = #line) throws {
        let f = fixture
        let live = try Call {
            let store = try f.store()
            return try (store.load().settings.userName, store.loadAttachment(id: f.id), store.loadAttachment(id: f.other))
        }.result().get()
        XCTAssertEqual(live.0, owner, line: line)
        XCTAssertEqual(live.1, expected, line: line)
        XCTAssertEqual(live.2, f.stable, line: line)
    }

    func testPreviewReturnsBusyDuringPublicationThenReadsTheCommittedAttachment() throws {
        let f = fixture, pause = Pause()
        let writer = Call { try f.repairing(pause, at: .publishing) }
        do {
            defer { pause.resume() }
            try pause.waitForEntry()
            let preview = Call { try f.store().previewAttachment(id: f.id) }
            XCTAssertEqual(try preview.result(within: 2).get(), .busy)
        }
        XCTAssertEqual(try writer.result().get(), "after")
        XCTAssertEqual(try f.store().previewAttachment(id: f.id), .ready(f.replacement))
        XCTAssertEqual(try f.store().previewAttachment(id: UUID()), .unavailable)
    }

    func testPreviewCannotReadAQuarantinedCopyOrTreatItAsAContentionRetry() throws {
        let f = fixture
        try f.leaveCopiedRepair()
        let store = try f.store()
        XCTAssertEqual(store.previewAttachment(id: f.id), .unavailable)
        XCTAssertEqual(store.previewAttachment(id: f.other), .ready(f.stable))
        XCTAssertEqual(try store.pendingAttachmentRepairs(), AttachmentRepairs(transferred: true))
    }

    func testReentryAcrossStoresIsRejectedWhileAnotherRootIsIndependentAndExitReleasesOwnership() throws {
        let f = fixture
        let call = Call {
            let other = try LocalStateStore(root: f.root.appendingPathComponent("separate"), protector: BackupTestProtector())
            let store = try f.store()
            let transaction = MaterialTransaction(root: f.root)
            enum Stop: Error { case done }
            do {
                try transaction.locked {
                    for operation in [
                        { try store.save(f.state("recursive")) },
                        { _ = try store.loadAttachment(id: f.other) },
                        { _ = try store.backup() }
                    ] {
                        XCTAssertThrowsError(try operation()) { error in
                            guard case TransactionFiles.AccessError.reentrant = error else {
                                return XCTFail("Unexpected reentry error: \(error)")
                            }
                        }
                    }
                    XCTAssertEqual(store.previewAttachment(id: f.other), .busy)
                    try other.save(f.state("separate"))
                    XCTAssertEqual(try other.load().settings.userName, "separate")
                    throw Stop.done
                }
            } catch Stop.done {}
            XCTAssertEqual(try store.load().settings.userName, "before")
            try store.save(f.state("saved"))
            return try store.load().settings.userName
        }
        XCTAssertEqual(try call.result().get(), "saved")
    }

    #if !os(Windows)
    func testReentryThroughAnAliasUsesTheOpenDirectoryIdentity() throws {
        let f = fixture
        let result = Call {
            let alias = f.root.appendingPathComponent("alias")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: f.root)
            return try MaterialTransaction(root: f.root).locked {
                try MaterialTransaction(root: alias).locked { true }
            }
        }
        XCTAssertThrowsError(try result.result().get()) { error in
            guard case TransactionFiles.AccessError.reentrant = error else {
                return XCTFail("Unexpected alias result: \(error)")
            }
        }
    }
    #endif

    func testReadWaitsForRepairBeforeOpeningTheOldDamagedFile() throws {
        let f = fixture
        let (writer, reader) = try overlap({ try f.repairing($0, at: .staging) }, inspect: {
            XCTAssertEqual(try TransactionFiles().read(f.file), f.damaged)
        }, with: { try f.store().loadAttachment(id: f.id) })
        XCTAssertEqual(try writer.get(), "after")
        XCTAssertEqual(try reader.get(), f.replacement)
        try checkLive("after", f.replacement)
    }

    func testBackupWaitsForPublicationAndCapturesTheStateThatWon() throws {
        let f = fixture
        let (writer, backup) = try overlap({ try f.repairing($0, at: .publishing) },
                                           with: { try f.store().backup() })
        XCTAssertEqual(try writer.get(), "after")
        let newer = f.root.appendingPathComponent("reader")
        let opened = try LocalStateStore(root: newer, protector: BackupTestProtector())
        XCTAssertEqual(try opened.restore(from: backup.get()).settings.userName, "after")
        try checkLive("after", f.replacement)
    }

    func testExportWaitsForACompleteStateAndItsAttachments() throws {
        let f = fixture
        let (writer, result) = try overlap({ try f.repairing($0, at: .publishing) }, with: {
            let local = try LocalStateStore(root: f.root, protector: BackupTestProtector(), exportCrypto: fixtureExportCrypto)
            return try local.exportPortable(password: "fixture-only", rounds: 10_000)
        })
        XCTAssertEqual(try writer.get(), "after")
        let opened = try PortableExportCodec.open(result.get(), password: "fixture-only", using: fixtureExportCrypto)
        XCTAssertEqual(opened.state.settings.userName, "after")
        XCTAssertEqual(opened.attachments[f.id.uuidString], f.replacement)
        XCTAssertEqual(opened.attachments[f.other.uuidString], f.stable)
    }

    func testOrdinarySaveWaitsForPublicationSoItsRevisionSurvives() throws {
        let f = fixture
        let (writer, save) = try overlap({ try f.repairing($0, at: .publishing) },
                                         with: { try f.store().save(f.state("later edit")) })
        XCTAssertEqual(try writer.get(), "after")
        try save.get()
        try checkLive("later edit", f.replacement)
    }

    private func checkConsecutiveImports(withAttachment: Bool) throws {
        let f = fixture
        let (first, second) = try overlap({ try f.repairing($0, at: .publishing) }, with: {
            let next = PortableExport(state: f.state("second"), attachments: withAttachment ? [f.id.uuidString: f.replacement] : [:])
            return try f.store().importPortable(next).settings.userName
        })
        XCTAssertEqual(try first.get(), "after")
        XCTAssertEqual(try second.get(), "second")
        let files = try f.store().backups().filter(\.beforeRestore)
        XCTAssertEqual(files.count, 2)
        let names = try files.map { backup in
            let folder = f.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let reader = try LocalStateStore(root: folder, protector: BackupTestProtector())
            return try reader.restore(from: backup.url).settings.userName
        }
        XCTAssertEqual(names.sorted(), ["after", "before"])
        try checkLive("second", f.replacement)
    }

    func testSecondImportPreservesTheRevisionPublishedByTheFirst() throws {
        try checkConsecutiveImports(withAttachment: true)
    }

    func testSecondImportWithoutFilesAlsoPreservesTheLatestRevision() throws {
        try checkConsecutiveImports(withAttachment: false)
    }

    func testCopiedRepairWarningWaitsForTheAttemptAndSurvivesCancellation() throws {
        let f = fixture
        try Call { try f.leaveCopiedRepair() }.result().get()
        let (writer, notice) = try overlap({ try f.repairing($0, at: .cancel) },
                                           with: { try f.store().hasPendingAttachmentRepair() })
        XCTAssertThrowsError(try writer.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertTrue(try notice.get())
        let (retry, cleared) = try overlap({ try f.repairing($0, at: .publishing) },
                                           with: { try f.store().hasPendingAttachmentRepair() })
        XCTAssertEqual(try retry.get(), "after")
        XCTAssertFalse(try cleared.get())
    }

    func testFailedPublicationDoesNotExposeInstalledBytesAndCanRetry() throws {
        let f = fixture
        let previous = try TransactionFiles().read(f.stateFile)
        let (writer, reader) = try overlap({ try f.repairing($0, at: .fail) }, inspect: {
            XCTAssertEqual(try TransactionFiles().read(f.stateFile), previous)
            let bytes = try BackupTestProtector().seal(f.replacement)
            XCTAssertEqual(try TransactionFiles().read(f.file), Data("AIROOM1\n".utf8) + bytes)
        }, with: { try f.store().loadAttachment(id: f.id) })
        XCTAssertThrowsError(try writer.get()) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteNoPermission) }
        assertDamage(reader)
        XCTAssertEqual(try TransactionFiles().read(f.file), f.damaged)
        XCTAssertEqual(try TransactionFiles().read(f.stateFile), previous)
        _ = try Call { try f.store().importPortable(f.incoming()) }.result().get()
        try checkLive("after", f.replacement)
    }

    func testUnrelatedAttachmentSurvivesAConcurrentRepair() throws {
        let f = fixture
        let (writer, reader) = try overlap({ try f.repairing($0, at: .publishing) },
                                           with: { try f.store().loadAttachment(id: f.other) })
        XCTAssertEqual(try writer.get(), "after")
        XCTAssertEqual(try reader.get(), f.stable)
        try checkLive("after", f.replacement)
    }

    func testCancelledPublicationRollsBackBeforeAStoreToTheSameID() throws {
        let f = fixture
        let previous = try TransactionFiles().read(f.stateFile)
        let (writer, save) = try overlap({ try f.repairing($0, at: .cancel) },
                                         with: { try f.store().storeAttachment(f.local, id: f.id) })
        XCTAssertThrowsError(try writer.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        try save.get()
        XCTAssertEqual(try TransactionFiles().read(f.stateFile), previous)
        try checkLive("before", f.local)
    }

    func testAlreadyStartedReadKeepsItsRealErrorBeforeRepair() throws {
        let f = fixture
        let (reader, repair) = try overlap({ pause in
            let store = try LocalStateStore(root: f.root, protector: PausedReader(pause: pause))
            return try store.loadAttachment(id: f.id)
        }, with: { try f.store().importPortable(f.incoming()) })
        assertDamage(reader)
        XCTAssertEqual(try repair.get().settings.userName, "after")
        try checkLive("after", f.replacement)
    }

    func testStoreInProgressMakesADifferentIncomingValueAConflict() throws {
        let f = fixture
        let (save, repair) = try overlap({ pause in
            let writer = try LocalStateStore(root: f.root, protector: BackupTestProtector(), setFilePermissions: { _ in
                try pause.stop()
            })
            try writer.storeAttachment(f.local, id: f.id)
        }, with: { try f.store().importPortable(f.incoming()) })
        try save.get()
        XCTAssertThrowsError(try repair.get()) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteFileExists) }
        try checkLive("before", f.local)
        _ = try Call { try f.store().importPortable(f.incoming(f.local)) }.result().get()
        try checkLive("after", f.local)
    }

    func testWaitingReadChecksCopiedReceiptAfterSuccessfulReimport() throws {
        let f = fixture
        try Call { try f.leaveCopiedRepair() }.result().get()
        let blocked = try Call { try f.store().loadAttachment(id: f.id) }.result()
        XCTAssertThrowsError(try blocked.get()) { XCTAssertTrue($0 is MaterialTransaction.Transferred, "\($0)") }
        let (writer, reader) = try overlap({ try f.repairing($0, at: .publishing) },
                                           with: { try f.store().loadAttachment(id: f.id) })
        XCTAssertEqual(try writer.get(), "after")
        XCTAssertEqual(try reader.get(), f.replacement)
        try checkLive("after", f.replacement)
    }

    func testWaitingStoreChecksCopiedReceiptAfterSuccessfulReimport() throws {
        let f = fixture
        try Call { try f.leaveCopiedRepair() }.result().get()
        let (writer, save) = try overlap({ try f.repairing($0, at: .publishing) },
                                         with: { try f.store().storeAttachment(f.local, id: f.id) })
        XCTAssertEqual(try writer.get(), "after")
        try save.get()
        try checkLive("after", f.local)
    }

    func testCancelledReimportKeepsTheCopiedRepairIsolatedUntilRetry() throws {
        let f = fixture
        try Call { try f.leaveCopiedRepair() }.result().get()
        let prior = try TransactionFiles().read(f.file)
        let (writer, reader) = try overlap({ try f.repairing($0, at: .cancel) },
                                           with: { try f.store().loadAttachment(id: f.id) })
        XCTAssertThrowsError(try writer.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertThrowsError(try reader.get()) { error in
            guard let copy = error as? MaterialTransaction.Transferred else { return XCTFail("Unexpected \(error)") }
            XCTAssertEqual(copy.ids, [f.id])
        }
        XCTAssertEqual(try TransactionFiles().read(f.file), prior)
        let stable = try Call { try f.store().loadAttachment(id: f.other) }.result().get()
        XCTAssertEqual(stable, f.stable)
        _ = try Call { try f.store().importPortable(f.incoming()) }.result().get()
        try checkLive("after", f.replacement)
    }
}
