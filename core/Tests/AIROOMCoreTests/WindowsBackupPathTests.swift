#if os(Windows)
import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

final class WindowsBackupPathTests: XCTestCase {
    private let fm = FileManager.default
    private let disk = TransactionFiles()
    private let base = FileManager.default.temporaryDirectory.appendingPathComponent("backup-\(UUID())", isDirectory: true)

    override func setUpWithError() throws { try fm.createDirectory(at: base, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try WorkspaceCopies().remove(base) }

    private func root(manualLength: Int) throws -> URL {
        let name = "AIROOM-backup-2026-12-29T12-00-00Z-\(UUID()).airoombackup"
        let folder = "資料+🗂-"
        let example = base.appendingPathComponent(folder).appendingPathComponent("backups").appendingPathComponent(name)
        let count = manualLength - example.path.utf16.count
        guard count >= 0 else { throw CocoaError(.fileWriteInvalidFileName) }
        return base.appendingPathComponent(folder + String(repeating: "a", count: count), isDirectory: true)
    }

    private func archive(_ owner: String) -> SavedState {
        var state = SavedState()
        state.settings.userName = owner
        return state
    }

    func testBackupCrossesTheLimitOnlyWhenPublishedAndSurvivesRestart() throws {
        for length in [259, 260, 300] {
            let root = try root(manualLength: length)
            let store = try LocalStateStore(root: root, protector: BackupTestProtector())
            let original = archive("備份內容")
            try store.save(original)
            let state = root.appendingPathComponent("state.aesgcm")
            let bytes = try Data(contentsOf: state)
            let file = try store.backup()
            XCTAssertEqual(file.path.utf16.count, length)
            XCTAssertFalse(file.path.hasPrefix("//?/"))
            let current = archive("還原前")
            try store.save(current)
            let reopened = try LocalStateStore(root: root, protector: BackupTestProtector())
            let entries = try reopened.listedBackups()
            XCTAssertEqual(entries.map(\.url), [file])
            XCTAssertEqual(entries.first?.bytes, bytes.count)
            XCTAssertEqual(try reopened.preview(file).ownerName, "備份內容")
            XCTAssertEqual(try reopened.restore(from: file), original)
            XCTAssertEqual(try reopened.load(), original)
            let safety = try XCTUnwrap(reopened.listedBackups().first(where: \.beforeRestore))
            XCTAssertEqual(safety.url.path.utf16.count, length + "-before-restore".utf16.count)
            XCTAssertFalse(safety.unverified)
            XCTAssertEqual(try reopened.preview(safety.url).ownerName, "還原前")
            XCTAssertEqual(try reopened.restore(from: safety.url), current)
            try reopened.deleteBackup(file)
            XCTAssertNil(try disk.entry(at: file))
            let remaining = try disk.children(of: reopened.backupDirectory)
            XCTAssertEqual(remaining.count, 2)
            XCTAssertTrue(remaining.allSatisfy { $0.lastPathComponent.hasSuffix("-before-restore.airoombackup") })
        }
    }

    func testLongUnverifiedCopyStillRequiresConfirmationOfTheSameBytes() throws {
        let root = try root(manualLength: 300)
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        let saved = archive("正確備份")
        try store.save(saved)
        let file = try store.backup()
        let state = root.appendingPathComponent("state.aesgcm")
        let first = Data("damaged 1".utf8)
        try first.write(to: state)
        func requireConfirmation(_ supplied: URL?) throws -> URL {
            do { _ = try store.restore(from: file, confirmedUnverifiedCopy: supplied) }
            catch LocalBackupError.unverifiedSafetyBackup(let copy) { return copy }
            XCTFail("A damaged save requires a safety copy and confirmation.")
            throw StateProtectionError.invalidCiphertext
        }
        let copy = try requireConfirmation(nil)
        XCTAssertTrue(try store.listedBackups().contains { $0.unverified && $0.beforeRestore && $0.url == copy })
        let newer = Data("damaged 2".utf8)
        try newer.write(to: state)
        let replacement = try requireConfirmation(copy)
        XCTAssertNotEqual(copy, replacement)
        XCTAssertEqual(try Data(contentsOf: state), newer)
        XCTAssertEqual(try Data(contentsOf: FileAccessPath.url(copy)), first)
        XCTAssertEqual(try Data(contentsOf: FileAccessPath.url(replacement)), newer)
        XCTAssertEqual(try store.restore(from: file, confirmedUnverifiedCopy: replacement), saved)
    }

    func testDirectoryItselfBeyond260StillListsTheExactStoredBytes() throws {
        let root = try root(manualLength: 360)
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        XCTAssertGreaterThan(store.backupDirectory.path.utf16.count, 260)
        let current = archive("深層存檔")
        try store.save(current)
        let state = root.appendingPathComponent("state.aesgcm", isDirectory: false)
        let before = try Data(contentsOf: FileAccessPath.url(state))
        let file = try store.backup()
        XCTAssertEqual(file.path.utf16.count, 360)
        let reopened = try LocalStateStore(root: root, protector: BackupTestProtector())
        XCTAssertEqual(try reopened.listedBackups().map(\.url), [file])
        XCTAssertEqual(try Data(contentsOf: FileAccessPath.url(file)), before)
        XCTAssertEqual(try reopened.preview(file).ownerName, current.settings.userName)
    }

    func testMissingBackupFolderIsEmptyButAnUnreadableShelfBlocksRestore() throws {
        let root = try root(manualLength: 300)
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        XCTAssertTrue(try store.listedBackups().isEmpty)
        let other = try LocalStateStore(root: base.appendingPathComponent("other"), protector: BackupTestProtector())
        try other.save(archive("不能覆蓋"))
        let incoming = try other.backup()
        let current = archive("保留原件")
        try store.save(current)
        let before = try Data(contentsOf: root.appendingPathComponent("state.aesgcm"))
        let occupied = root.appendingPathComponent("backups", isDirectory: false)
        let marker = Data("occupied".utf8)
        try marker.write(to: occupied, options: .withoutOverwriting)
        XCTAssertThrowsError(try store.listedBackups())
        XCTAssertThrowsError(try store.restore(from: incoming)) {
            guard case LocalBackupError.couldNotPreserveCurrentState = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(try Data(contentsOf: occupied), marker)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("state.aesgcm")), before)
        XCTAssertEqual(try store.load(), current)
    }

    func testListDeniedIsNotAnEmptyShelfAndCanBeRetried() throws {
        let root = try root(manualLength: 300)
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        try store.save(archive("備份"))
        let backup = try store.backup()
        let folder = store.backupDirectory
        let original = try WindowsFileFixture.rules(of: folder)
        do {
            try WindowsFileFixture.setRules("D:P(D;;0x1;;;WD)(A;;FA;;;OW)", on: folder)
            defer { try? WindowsFileFixture.setRules(original, on: folder) }
            XCTAssertEqual(try disk.entry(at: folder)?.kind, .directory)
            XCTAssertThrowsError(try disk.children(of: folder))
            XCTAssertThrowsError(try store.listedBackups())
        }
        XCTAssertEqual(try store.listedBackups().map(\.url), [backup])
    }

    func testInaccessibleStateCannotBecomeAnEmptySafetyCopy() throws {
        let root = try root(manualLength: 300)
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        try store.save(archive("過去"))
        let backup = try store.backup()
        let current = archive("保留目前資料")
        try store.save(current)
        let state = root.appendingPathComponent("state.aesgcm")
        let original = try WindowsFileFixture.rules(of: state)
        do {
            // A directory listing can still reveal attributes. Deny byte reads.
            try WindowsFileFixture.setRules("D:P(D;;0x1;;;WD)(A;;FA;;;OW)", on: state)
            defer { try? WindowsFileFixture.setRules(original, on: state) }
            XCTAssertThrowsError(try Data(contentsOf: state))
            XCTAssertThrowsError(try store.backup())
            XCTAssertThrowsError(try store.restore(from: backup)) {
                guard case LocalBackupError.couldNotPreserveCurrentState = $0 else { return XCTFail("\($0)") }
            }
        }
        XCTAssertEqual(try store.load(), current)
        XCTAssertEqual(try store.listedBackups().map(\.url), [backup])
    }

    func testUnresolvableSourceCannotBecomeAnEmptySafetyCopy() throws {
        // Model a parent junction that became unusable after migration. A
        // metadata error is distinct from a first launch with a missing file.
        let link = base.appendingPathComponent("loop", isDirectory: true)
        try WindowsFileFixture.junction(at: link, to: link)
        let source = link.appendingPathComponent("state.aesgcm", isDirectory: false)
        XCTAssertThrowsError(try disk.entry(at: source))
        let files = SealedFiles(protector: BackupTestProtector(),
                                publish: { try FilePublication.publish($0, to: $1) }, setPermissions: { _ in })
        let backups = base.appendingPathComponent("backups", isDirectory: true)
        let shelf = StateBackups(directory: backups, state: source, files: files, migrate: {})
        XCTAssertThrowsError(try shelf.make(beforeRestore: true))
        XCTAssertTrue(try disk.children(of: backups).isEmpty)
    }

    func testRedirectedBackupSubfolderDoesNotReceiveSafetyCopies() throws {
        let root = base.appendingPathComponent("local")
        let outside = base.appendingPathComponent("other")
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        try store.save(archive("原件"))
        try WindowsFileFixture.junction(at: store.backupDirectory, to: outside)
        XCTAssertThrowsError(try store.listedBackups())
        XCTAssertThrowsError(try store.backup())
        XCTAssertTrue(try disk.children(of: outside).isEmpty)
    }
}
#endif
