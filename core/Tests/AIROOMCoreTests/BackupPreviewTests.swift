import XCTest
#if os(macOS)
import CryptoKit
#endif
@testable import AIROOMCore

/// Stands in for the Keychain key; another instance with a different byte can't open its files.
struct BackupTestProtector: StateProtector {
    var key: UInt8 = 0x5A
    func seal(_ plaintext: Data) throws -> Data { Data([key]) + Data(plaintext.map { $0 ^ key }) }
    func open(_ ciphertext: Data) throws -> Data {
        guard ciphertext.first == key else { throw StateProtectionError.invalidCiphertext }
        return Data(ciphertext.dropFirst().map { $0 ^ key })
    }
}

#if os(macOS)
private struct AESProtector: StateProtector {
    let key = SymmetricKey(size: .bits256)
    func seal(_ plaintext: Data) throws -> Data {
        try XCTUnwrap(AES.GCM.seal(plaintext, using: key).combined)
    }
    func open(_ ciphertext: Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: ciphertext), using: key)
    }
}
#endif

final class BackupPreviewTests: XCTestCase {
    private func store(_ protector: BackupTestProtector = BackupTestProtector()) throws -> (LocalStateStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-backup-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return (try LocalStateStore(root: dir, protector: protector), dir)
    }

    private func sample() -> SavedState {
        var state = SavedState()
        state.settings.userName = "小明"
        state.members[0].name = "克勞迪婭"
        state.members[0].memories = [MemoryEntry(text: "喜歡烏龍茶", source: .manual)]
        state.conversations = [Conversation(agent: .claude, title: "t", messages: [ChatMessage(role: .user, body: "hi"), ChatMessage(role: .assistant, body: "yo")])]
        state.rooms[0].entries = [RoomEntry(speaker: .user, displayName: "你", body: "大家好")]
        return state
    }

    func testPreviewSummarizesWithoutChangingAnything() throws {
        let (store, _) = try store()
        try store.save(sample())
        let file = try store.backup()
        var changed = sample(); changed.conversations = []
        try store.save(changed)

        let summary = try store.preview(file)
        XCTAssertEqual(summary.deskTopics, 1)
        XCTAssertEqual(summary.deskMessages, 2)
        XCTAssertEqual(summary.loungeMessages, 1)
        XCTAssertTrue(summary.memberNames.contains("克勞迪婭"))
        XCTAssertEqual(summary.memories, 1)
        XCTAssertEqual(summary.ownerName, "小明")
        XCTAssertEqual(try store.load().conversations.count, 0, "previewing restores nothing")
    }

    func testListMarksBackupsMadeBeforeARestore() throws {
        let (store, _) = try store()
        try store.save(sample())
        let manual = try store.backup()
        _ = try store.restore(from: manual)
        let files = store.backups()
        XCTAssertEqual(files.count, 2)
        XCTAssertEqual(files.filter(\.beforeRestore).count, 1, "a restore backs up the current data first")
        XCTAssertTrue(files.allSatisfy { $0.bytes > 0 })
    }

    func testDamagedOrForeignBackupsFailThePreview() throws {
        let (store, _) = try store()
        try store.save(sample())
        let file = try store.backup()
        let (other, _) = try self.store(BackupTestProtector(key: 0x33))
        XCTAssertThrowsError(try other.preview(file), "sealed with another key")
        try Data("garbage".utf8).write(to: file)
        XCTAssertThrowsError(try store.preview(file))
        XCTAssertThrowsError(try store.restore(from: file))
    }

    #if os(macOS)
    func testOldFormatBackupOverFiftyMiBCanBePreviewedAndRestored() throws {
        let (_, folder) = try store()
        let store = try LocalStateStore(root: folder, protector: AESProtector())
        var value = sample()
        let line = String(repeating: "a", count: 52 * 1024)
        value.conversations[0].messages = (0..<1024).map { _ in ChatMessage(role: .assistant, body: line) }
        try store.save(value)
        let backup = try store.backup()
        XCTAssertGreaterThan(try backup.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, 50 * 1024 * 1024)
        try store.save(sample())
        XCTAssertEqual(try store.preview(backup).deskMessages, 1024)
        XCTAssertEqual(try store.restore(from: backup).conversations[0].messages.count, 1024)
        XCTAssertEqual(try store.load().conversations[0].messages.last?.body, line)
    }
    #endif

    #if os(macOS)
    func testLargeLocalStateCanBeBackedUpAndRestoredInBothDirections() throws {
        let (_, folder) = try store()
        let store = try LocalStateStore(root: folder, protector: AESProtector())
        let small = sample()
        try store.save(small)
        let oldBackup = try store.backup()
        var large = sample()
        let text = String(repeating: "a", count: 1024 * 1024)
        large.conversations[0].messages = (0..<129).map { _ in ChatMessage(role: .assistant, body: text) }
        try store.save(large)

        let manual = try store.backup()
        XCTAssertGreaterThan(try manual.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, 128 * 1024 * 1024)
        XCTAssertEqual(try store.preview(manual).deskMessages, 129)
        XCTAssertEqual(try store.restore(from: oldBackup), small)
        let safety = try XCTUnwrap(store.backups().first(where: \.beforeRestore))
        XCTAssertEqual(try store.preview(safety.url).deskMessages, 129)
        XCTAssertEqual(try store.restore(from: safety.url).conversations[0].messages.count, 129)
        XCTAssertEqual(try store.load().conversations[0].messages.last?.body.count, text.count)
    }
    #endif

    func testOversizeExternalBackupHasBackupSpecificError() throws {
        let (store, folder) = try store()
        let external = folder.appendingPathComponent("external.airoombackup")
        try Data().write(to: external)
        let handle = try FileHandle(forWritingTo: external)
        try handle.truncate(atOffset: UInt64(LocalStateStore.maximumExternalBackupBytes) + 1)
        try handle.close()
        XCTAssertThrowsError(try store.preview(external)) {
            guard case LocalBackupError.externalBackupTooLarge(128) = $0 else { return XCTFail("\($0)") }
        }
    }

    func testRestoreLeavesCurrentStateWhenSafetyBackupFails() throws {
        let (store, folder) = try store()
        try store.save(sample())
        let created = try store.backup()
        let external = folder.appendingPathComponent("external.airoombackup")
        try FileManager.default.copyItem(at: created, to: external)
        try FileManager.default.moveItem(at: store.backupDirectory, to: folder.appendingPathComponent("saved-backups"))
        try Data().write(to: store.backupDirectory)
        var current = sample()
        current.settings.userName = "keep this"
        try store.save(current)

        XCTAssertThrowsError(try store.restore(from: external)) {
            guard case LocalBackupError.couldNotPreserveCurrentState = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(try store.load(), current)
    }

    func testOnlyFilesInTheBackupFolderCanBeDeleted() throws {
        let (store, dir) = try store()
        try store.save(sample())
        let file = try store.backup()
        let outside = dir.appendingPathComponent("AIROOM-backup-x.airoombackup")
        try Data("x".utf8).write(to: outside)
        XCTAssertThrowsError(try store.deleteBackup(outside))
        let link = store.backupDirectory.appendingPathComponent("AIROOM-backup-link.airoombackup")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertThrowsError(try store.deleteBackup(link))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        try store.deleteBackup(file)
        XCTAssertEqual(store.backups().count, 0)
    }
}

extension BackupPreviewTests {
    func testDamagedCurrentStateRequiresApprovalOfTheExactUnverifiedCopy() throws {
        let (store, folder) = try store()
        let expected = sample()
        try store.save(expected)
        let backup = try store.backup()
        let state = folder.appendingPathComponent("state.aesgcm")
        let damaged = Data("damaged fixture".utf8)
        try damaged.write(to: state)
        XCTAssertThrowsError(try store.backup()) {
            guard case LocalBackupError.unreadableCurrentState = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(store.backups().count, 1)
        var unverified: URL?
        XCTAssertThrowsError(try store.restore(from: backup)) {
            guard case LocalBackupError.unverifiedSafetyBackup(let file) = $0 else { return XCTFail("\($0)") }
            unverified = file
        }
        let copy = try XCTUnwrap(unverified)
        XCTAssertEqual(try Data(contentsOf: state), damaged)
        XCTAssertEqual(try Data(contentsOf: copy), damaged)
        XCTAssertThrowsError(try store.preview(copy))
        let listed = try XCTUnwrap(store.backups().first(where: \.unverified))
        XCTAssertTrue(listed.beforeRestore)
        XCTAssertEqual(listed.url.lastPathComponent, copy.lastPathComponent)

        let newerDamage = Data("a different damaged fixture".utf8)
        try newerDamage.write(to: state)
        var replacementCopy: URL?
        XCTAssertThrowsError(try store.restore(from: backup, confirmedUnverifiedCopy: copy)) {
            guard case LocalBackupError.unverifiedSafetyBackup(let file) = $0 else { return XCTFail("\($0)") }
            replacementCopy = file
        }
        XCTAssertEqual(try Data(contentsOf: state), newerDamage)
        XCTAssertEqual(try store.restore(from: backup, confirmedUnverifiedCopy: XCTUnwrap(replacementCopy)), expected)
        XCTAssertEqual(try store.load(), expected)
    }

    #if os(macOS)
    func testNewBackupSortsFirstEvenWhenItsSourceFileIsOld() throws {
        let (store, folder) = try store()
        try store.save(sample())
        let old = Date(timeIntervalSinceNow: -30 * 86_400)
        let state = folder.appendingPathComponent("state.aesgcm")
        try FileManager.default.setAttributes([.creationDate: old], ofItemAtPath: state.path)
        let iso = ISO8601DateFormatter().string(from: Date(timeIntervalSinceNow: -60)).replacingOccurrences(of: ":", with: "-")
        let first = try store.backup()
        try FileManager.default.moveItem(at: first, to: store.backupDirectory.appendingPathComponent("AIROOM-backup-\(iso).airoombackup"))
        let newest = try store.backup()
        let listed = try XCTUnwrap(store.backups().first)
        XCTAssertEqual(listed.url.lastPathComponent, newest.lastPathComponent)
        XCTAssertGreaterThan(listed.createdAt, Date(timeIntervalSinceNow: -5))
    }
    #endif
}
