import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore
#if canImport(AIROOMAppleStorage)
import AIROOMAppleStorage
import CryptoKit
#elseif canImport(AIROOMWindowsStorage)
import AIROOMWindowsStorage
#endif

/// Password recovery must still work when the original device can no longer open its own files.
@MainActor
final class PortableAttachmentRepairTests: XCTestCase {
    private let disk = TransactionFiles()
    private let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("repair-\(UUID())", isDirectory: true)
    private let password = "portable fixture only"
    private var root: URL { sandbox.appendingPathComponent("data", isDirectory: true) }
    private var archive: URL { sandbox.appendingPathComponent("saved.airoomexport") }
    private var stateFile: URL { root.appendingPathComponent("state.aesgcm") }
    private func file(_ id: UUID) -> URL { root.appendingPathComponent("attachments/\(id).aesgcm") }
    private func payload(_ id: UUID) -> Data { Data("附件 \(id)".utf8) }

    // No login Keychain lookups. Windows gets a different disposable DPAPI folder for each key.
    private func device(_ label: UInt8) throws -> any StateProtector {
        #if canImport(AIROOMAppleStorage)
        let key = SymmetricKey(size: .bits256)
        return KeychainStateProtector(key: { key })
        #elseif canImport(AIROOMWindowsStorage)
        let directory = sandbox.appendingPathComponent("key-\(label)", isDirectory: true)
        try disk.createPrivateDirectory(directory)
        return try DeviceKeyProtector(root: directory)
        #else
        return BackupTestProtector(key: label)
        #endif
    }

    private func seed(_ ids: [UUID], protector: (any StateProtector)? = nil) throws -> LocalStateStore {
        let folder = sandbox
        try disk.createPrivateDirectory(folder)
        addTeardownBlock { try TransactionFiles().removeDirectory(folder) }
        let key = try protector ?? device(1)
        let store = try LocalStateStore(root: root, protector: key, exportCrypto: fixtureExportCrypto)
        let attachments = try ids.map { id in
            let data = payload(id)
            try store.storeAttachment(data, id: id)
            return ChatAttachment(id: id, fileName: "note.txt", kind: .text, mediaType: "text/plain", byteCount: data.count)
        }
        let message = ChatMessage(role: .user, body: "fixture", attachments: attachments)
        let topic = Conversation(agent: .claude, title: "recover", messages: [message])
        var state = SavedState(conversations: [topic])
        state.settings.userName = "exported"
        try store.save(state)
        try store.exportPortable(to: archive, password: password, rounds: 10_000)
        state.settings.userName = "local"
        try store.save(state)
        return store
    }

    private func recoveries() throws -> [URL] {
        try disk.children(of: root).filter { $0.lastPathComponent.hasPrefix("attachment-recovery-") }
    }

    private func checkReceipt(_ retained: URL, store: LocalStateStore) throws {
        // Preserve the data root the owner supplied even when macOS lists its /private alias.
        let folders = try recoveries()
        XCTAssertEqual(folders.count, 1)
        let listed = try XCTUnwrap(folders.first)
        let expected = store.root.appendingPathComponent(listed.lastPathComponent, isDirectory: true)
        XCTAssertEqual(retained.path, expected.path)
        let identity = try XCTUnwrap(disk.entry(at: listed))
        XCTAssertEqual(try disk.entry(at: retained), identity)
    }

    private func checkRepaired(_ store: LocalStateStore, ids: [UUID], retained: [UUID: Data]) throws {
        let restored = try store.load()
        XCTAssertEqual(restored.settings.userName, "exported")
        XCTAssertEqual(restored.conversations.first?.messages.first?.attachments.map(\.id), ids)
        for id in ids { XCTAssertEqual(try store.loadAttachment(id: id), payload(id)) }
        let data = try store.exportPortable(password: password, rounds: 10_000)
        let roundTrip = try PortableExportCodec.open(data, password: password, using: fixtureExportCrypto)
        XCTAssertEqual(roundTrip.attachments, Dictionary(uniqueKeysWithValues: ids.map { ($0.uuidString, payload($0)) }))
        let folders = try recoveries()
        XCTAssertEqual(folders.count, 1)
        let folder = try XCTUnwrap(folders.first)
        let names = try disk.children(of: folder).filter { $0.pathExtension == "aesgcm" }.map(\.lastPathComponent)
        XCTAssertEqual(Set(names), Set(retained.keys.map { "\($0).aesgcm" }))
        for (id, raw) in retained {
            XCTAssertEqual(try disk.read(folder.appendingPathComponent("\(id).aesgcm")), raw)
        }
    }

    private func confirmRecovery(_ store: LocalStateStore, id: UUID) throws {
        let state = try disk.read(stateFile), raw = try disk.read(file(id))
        XCTAssertThrowsError(try store.load())
        XCTAssertThrowsError(try store.loadAttachment(id: id))
        let opened = try store.openPortable(archive, password: password)
        let restorer = StateRestorer()
        guard case .needsConfirmation(let copy) = restorer.replace(from: .portable(opened), in: store, drafts: nil)
        else { return XCTFail("An unreadable state must first be preserved and confirmed.") }
        XCTAssertEqual(try disk.read(copy), state)
        XCTAssertEqual(try disk.read(stateFile), state)
        XCTAssertEqual(try disk.read(file(id)), raw)
        XCTAssertTrue(try recoveries().isEmpty)
        let pending = try XCTUnwrap(restorer.takePendingConfirmation())
        XCTAssertEqual(pending.copy, copy)
        let outcome = restorer.replace(from: pending.source, in: store, drafts: nil, confirmedUnverifiedCopy: pending.copy)
        guard case .restored(_, _, .repairedAttachments(let retained, confirmed: true)) = outcome
        else { return XCTFail("Confirmed import must report its retained attachment.") }
        try checkReceipt(retained, store: store)
        XCTAssertEqual(try disk.read(copy), state)
        try checkRepaired(store, ids: [id], retained: [id: raw])
    }

    func testDamagedStateAndAttachmentArePreservedUntilConfirmedImport() async throws {
        let id = UUID(), store = try seed([id])
        try Data("damaged state".utf8).write(to: stateFile)
        try Data("damaged attachment".utf8).write(to: file(id))
        try confirmRecovery(store, id: id)
    }

    func testChangedDeviceKeyCanRecoverTheSameAttachmentIDFromThePasswordExport() async throws {
        let id = UUID(), original = try seed([id])
        let replacement = try device(2)
        let store = try LocalStateStore(root: root, protector: replacement, exportCrypto: fixtureExportCrypto)
        try confirmRecovery(store, id: id)
        XCTAssertThrowsError(try original.loadAttachment(id: id))
        let reopened = try LocalStateStore(root: root, protector: replacement, exportCrypto: fixtureExportCrypto)
        XCTAssertEqual(try reopened.loadAttachment(id: id), payload(id))
    }

    func testTruncatedAttachmentAloneDoesNotNeedAnUnverifiedStateConfirmation() async throws {
        let id = UUID(), store = try seed([id])
        let truncated = Data("AIROOM1\n".utf8)
        try truncated.write(to: file(id))
        let opened = try store.openPortable(archive, password: password)
        let result = StateRestorer().replace(from: .portable(opened), in: store, drafts: nil)
        guard case .restored(_, _, .repairedAttachments(let retained, confirmed: false)) = result
        else { return XCTFail("A valid current state can be backed up normally.") }
        try checkReceipt(retained, store: store)
        try checkRepaired(store, ids: [id], retained: [id: truncated])
        let backup = try XCTUnwrap(store.backups().first)
        XCTAssertFalse(backup.unverified)
        XCTAssertEqual(try store.preview(backup.url).ownerName, "local")
    }

    private enum PublicationError: Error { case blocked }

    func testPublicationFailureRollsBackRepairsAndNewFilesThenAllowsRetry() async throws {
        let first = UUID(), second = UUID(), same = UUID(), fresh = UUID()
        let ids = [first, second, same, fresh]
        let key = BackupTestProtector(), store = try seed(ids, protector: key)
        let damaged = [first: Data([1, 2]), second: Data([3, 4])]
        for (id, bytes) in damaged { try bytes.write(to: file(id)) }
        try disk.unlinkIfPresent(file(fresh))
        let sameFile = try XCTUnwrap(disk.entry(at: file(same)))
        let state = try disk.read(stateFile), destination = stateFile
        let expected = try ids.map { (file($0), Data("AIROOM1\n".utf8) + (try key.seal(payload($0)))) }
        let blocked = try LocalStateStore(root: root, protector: key, exportCrypto: fixtureExportCrypto,
                                         publish: { source, target in
            if target == destination {
                // Require all links to be installed before simulating failure at the commit point.
                for (url, data) in expected { XCTAssertEqual(try TransactionFiles().read(url), data) }
                throw PublicationError.blocked
            }
            try FilePublication.publish(source, to: target)
        }, setFilePermissions: { _ in })
        let opened = try blocked.openPortable(archive, password: password)
        XCTAssertThrowsError(try blocked.importPortable(opened)) {
            guard case PublicationError.blocked = $0 else { return XCTFail("Did not reach publication: \($0)") }
        }
        // Check before load(), which could otherwise hide a missing immediate rollback.
        XCTAssertEqual(try disk.read(stateFile), state)
        for (id, bytes) in damaged { XCTAssertEqual(try disk.read(file(id)), bytes) }
        XCTAssertEqual(try disk.entry(at: file(same)), sameFile)
        XCTAssertNil(try disk.entry(at: file(fresh)))
        XCTAssertTrue(try recoveries().isEmpty)
        _ = try store.importPortable(opened)
        try checkRepaired(store, ids: ids, retained: damaged)
        XCTAssertEqual(try disk.entry(at: file(same)), sameFile)
    }

    func testConflictingReadableIDStopsTheWholeRepair() async throws {
        let damaged = UUID(), conflict = UUID(), store = try seed([damaged, conflict])
        try Data([0]).write(to: file(damaged))
        let other = Data("still used by a local backup".utf8)
        try store.storeAttachment(other, id: conflict)
        let state = try disk.read(stateFile)
        let opened = try store.openPortable(archive, password: password)
        XCTAssertThrowsError(try store.importPortable(opened))
        XCTAssertEqual(try disk.read(stateFile), state)
        XCTAssertEqual(try disk.read(file(damaged)), Data([0]))
        XCTAssertEqual(try store.loadAttachment(id: conflict), other)
        XCTAssertTrue(try recoveries().isEmpty)
    }

    func testInaccessibleAttachmentBytesCannotBeTreatedAsDamagedCiphertext() async throws {
        let id = UUID(), store = try seed([id]), url = file(id)
        let state = try disk.read(stateFile), raw = try disk.read(url)
        let opened = try store.openPortable(archive, password: password)
        do {
            #if os(Windows)
            let original = try WindowsFileFixture.rules(of: url)
            try WindowsFileFixture.setRules("D:P(D;;0x1;;;WD)(A;;FA;;;OW)", on: url)
            defer { try? WindowsFileFixture.setRules(original, on: url) }
            #else
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
            #endif
            XCTAssertEqual(try disk.entry(at: url)?.kind, .regular)
            XCTAssertThrowsError(try disk.read(url))
            XCTAssertThrowsError(try store.importPortable(opened))
        }
        XCTAssertEqual(try disk.read(stateFile), state)
        XCTAssertEqual(try disk.read(url), raw)
        XCTAssertTrue(try recoveries().isEmpty)
    }

    /// Only the attachment's key lookup fails. Staging the replacement would succeed.
    private struct FailingLookup: StateProtector {
        let attachment: Data
        let failure: StateProtectionError
        func seal(_ plaintext: Data) throws -> Data { try BackupTestProtector().seal(plaintext) }
        func open(_ ciphertext: Data) throws -> Data {
            if ciphertext == attachment { throw failure }
            return try BackupTestProtector().open(ciphertext)
        }
    }

    func testUnavailableProtectionDoesNotQuarantineAnIntactAttachment() async throws {
        let id = UUID(), store = try seed([id], protector: BackupTestProtector())
        let state = try disk.read(stateFile), raw = try disk.read(file(id))
        let opened = try store.openPortable(archive, password: password)
        let body = try BackupTestProtector().seal(payload(id))
        for error in [StateProtectionError.keychain(-1), .encryptionUnavailable] {
            let locked = try LocalStateStore(root: root, protector: FailingLookup(attachment: body, failure: error))
            XCTAssertNoThrow(try locked.load())
            XCTAssertThrowsError(try locked.loadAttachment(id: id))
            XCTAssertThrowsError(try locked.importPortable(opened))
            XCTAssertEqual(try disk.read(stateFile), state)
            XCTAssertEqual(try disk.read(file(id)), raw)
            XCTAssertTrue(try recoveries().isEmpty)
        }
    }
}
