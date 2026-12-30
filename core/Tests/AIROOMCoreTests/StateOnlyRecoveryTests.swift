import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

/// A never-published new attachment can be left behind without changing any
/// previous attachment. Keep its receipt so a later open can retry cleanup.
@MainActor
final class StateOnlyRecoveryTests: XCTestCase {
    private let disk = TransactionFiles()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("orphan-\(UUID())", isDirectory: true)
    private let id = UUID()
    private var attachment: URL { root.appendingPathComponent("attachments/\(id).aesgcm") }
    private var live: URL { root.appendingPathComponent("state.aesgcm") }

    private func store(at folder: URL) throws -> LocalStateStore {
        try LocalStateStore(root: folder, protector: BackupTestProtector(), exportCrypto: fixtureExportCrypto)
    }

    private func state(_ user: String) -> SavedState {
        var value = SavedState()
        value.settings.userName = user
        return value
    }

    private func blockRemoval(_ block: Bool) throws {
        #if os(Windows)
        try WindowsFileFixture.setAttributes(attachment, readOnly: block, hidden: false)
        #elseif os(macOS)
        try FileManager.default.setAttributes([.immutable: block], ofItemAtPath: attachment.path)
        #else
        try FileManager.default.setAttributes([.posixPermissions: block ? 0o500 : 0o700],
                                              ofItemAtPath: attachment.deletingLastPathComponent().path)
        #endif
    }

    private func withOrphan(_ check: (LocalStateStore) throws -> Void) throws {
        try disk.createPrivateDirectory(root)
        defer { try? disk.removeDirectory(root) }
        let local = try store(at: root)
        try local.save(state("current"))
        try disk.createPrivateDirectory(attachment.deletingLastPathComponent())
        let transaction = MaterialTransaction(root: root)
        let folder = try transaction.begin(ids: [id], encrypted: true)
        let staged = try store(at: folder)
        try staged.save(state("never published"))
        try staged.storeAttachment(Data([7]), id: id)
        try transaction.install(id, from: folder)
        let original = try XCTUnwrap(disk.entry(at: attachment))
        let bytes = try disk.read(attachment)
        try blockRemoval(true)
        do {
            defer { XCTAssertNoThrow(try blockRemoval(false)) }
            XCTAssertThrowsError(try transaction.recover()) { XCTAssertTrue($0 is AttachmentRollbackError) }
            try check(local)
            XCTAssertEqual(try disk.entry(at: attachment), original)
            XCTAssertEqual(try disk.read(attachment), bytes)
            XCTAssertNotNil(try disk.entry(at: folder))
        }
        let reopened = try store(at: root)
        XCTAssertNotEqual(try reopened.load().settings.userName, "never published")
        XCTAssertNil(try disk.entry(at: attachment))
        XCTAssertNil(try disk.entry(at: folder))
    }

    private func recover(portable: Bool, damaged: Bool) throws {
        try withOrphan { local in
            let source: StateRestorer.Source
            let expected = portable ? "from password" : "from backup"
            if portable {
                // Export from a separate store with no attachment files.
                let clean = try store(at: root.appendingPathComponent("source", isDirectory: true))
                try clean.save(state(expected))
                let password = "fixture password"
                let file = root.appendingPathComponent("no-files.airoomexport")
                try clean.exportPortable(to: file, password: password, rounds: 10_000)
                let opened = try local.openPortable(file, password: password)
                XCTAssertTrue(opened.attachments.isEmpty)
                source = .portable(opened)
            } else {
                try local.save(state(expected))
                source = .backup(try local.backup())
                try local.save(state("current"))
            }
            if damaged { try Data("broken".utf8).write(to: FileAccessPath.url(live)) }
            let before = try disk.read(live)
            let restorer = StateRestorer()
            var result = restorer.replace(from: source, in: local, drafts: nil)
            if damaged {
                guard case .needsConfirmation(let copy) = result else { return XCTFail("Missing confirmation") }
                XCTAssertEqual(try disk.read(live), before)
                XCTAssertEqual(try disk.read(copy), before)
                let pending = try XCTUnwrap(restorer.takePendingConfirmation())
                result = restorer.replace(from: pending.source, in: local, drafts: nil, confirmedUnverifiedCopy: pending.copy)
                XCTAssertEqual(try disk.read(copy), before)
            }
            if case .failed(let error) = result { throw error }
            guard case .restored(let value, _, let completion) = result else { return XCTFail("No result") }
            XCTAssertEqual(completion, damaged ? .confirmed : (portable ? .portable : .backup))
            XCTAssertEqual(value.settings.userName, expected)
            XCTAssertEqual(try store(at: root).load().settings.userName, expected)
        }
    }

    func testBackupRestoresWithLockedNewAttachment() async throws {
        try recover(portable: false, damaged: false)
    }

    func testConfirmedBackupRescuesDamagedStateWithLockedNewAttachment() async throws {
        try recover(portable: false, damaged: true)
    }

    func testEmptyImportRestoresWithLockedNewAttachment() async throws {
        try recover(portable: true, damaged: false)
    }

    func testConfirmedEmptyImportRescuesDamagedStateWithLockedNewAttachment() async throws {
        try recover(portable: true, damaged: true)
    }

    func testUnfinishedCleanupStillBlocksMaterialWritesAndExport() async throws {
        try withOrphan { local in
            let before = try disk.read(live)
            let other = UUID()
            let incoming = PortableExport(state: state("with attachment"), attachments: [other.uuidString: Data([9])])
            XCTAssertThrowsError(try local.save(state("other"), adding: [])) { XCTAssertTrue($0 is AttachmentRollbackError) }
            XCTAssertThrowsError(try local.importPortable(incoming)) { XCTAssertTrue($0 is AttachmentRollbackError) }
            XCTAssertThrowsError(try local.exportPortable(password: "fixture password", rounds: 10_000)) {
                XCTAssertTrue($0 is AttachmentRollbackError)
            }
            XCTAssertEqual(try disk.read(live), before)
            XCTAssertEqual(try local.load().settings.userName, "current")
            XCTAssertEqual(try local.attachmentIDs(), [id])
        }
    }
}
