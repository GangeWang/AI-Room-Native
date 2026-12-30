#if os(Windows)
import AIROOMFiles
import AIROOMWindowsStorage
import Foundation
import WinSDK
import XCTest
@testable import AIROOMCore

/// Both hard links share the original file's attributes and access rules.
/// A real password export must be usable even when the old attachment is read-only.
final class WindowsReadOnlyRepairTests: XCTestCase {
    private let disk = TransactionFiles()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("ro-\(Foundation.UUID())", isDirectory: true)
    private let id = Foundation.UUID()
    private let plain = Data("可還原的附件".utf8)
    private let damaged = Data("damaged attachment".utf8)
    private var state: URL { root.appendingPathComponent("state.aesgcm") }
    private var attachment: URL { root.appendingPathComponent("attachments/\(id).aesgcm") }

    override func setUpWithError() throws { try disk.createPrivateDirectory(root) }
    override func tearDownWithError() throws { try disk.removeDirectory(root) }

    private func reopen() throws -> LocalStateStore {
        try LocalStateStore(root: root, protector: DeviceKeyProtector(root: root), exportCrypto: fixtureExportCrypto)
    }

    private func prepare() throws -> PortableExport {
        let store = try reopen()
        try store.storeAttachment(plain, id: id)
        let item = ChatAttachment(id: id, fileName: "file.txt", kind: .text, mediaType: "text/plain", byteCount: plain.count)
        let topic = Conversation(agent: .claude, title: "recover", messages: [ChatMessage(role: .user, body: "test", attachments: [item])])
        var saved = SavedState(conversations: [topic])
        saved.settings.userName = "exported"
        try store.save(saved)
        let password = "read only fixture"
        let archive = root.appendingPathComponent("saved.airoomexport")
        try store.exportPortable(to: archive, password: password, rounds: 10_000)
        saved.settings.userName = "current"
        try store.save(saved)
        try damaged.write(to: FileAccessPath.url(attachment))
        try WindowsFileFixture.setRules("D:P(A;;FA;;;SY)(A;;FA;;;OW)", on: attachment)
        try WindowsFileFixture.setAttributes(attachment, readOnly: true, hidden: true)
        XCTAssertThrowsError(try store.loadAttachment(id: id))
        return try store.openPortable(archive, password: password)
    }

    private func checkReadOnly(_ file: URL) throws {
        let path = try XCTUnwrap(WindowsLandingPath.extended(file))
        let flags = path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        XCTAssertNotEqual(flags, INVALID_FILE_ATTRIBUTES)
        XCTAssertNotEqual(flags & DWORD(FILE_ATTRIBUTE_READONLY), 0)
    }

    private func checkOriginal(_ file: URL, identity: TransactionFiles.Entry, rules: String) throws {
        XCTAssertEqual(try disk.entry(at: file), identity)
        XCTAssertEqual(try disk.read(file), damaged)
        XCTAssertEqual(try WindowsFileFixture.rules(of: file), rules)
        try checkReadOnly(file)
        XCTAssertTrue(try WindowsFileFixture.isHidden(file))
    }

    private func recoveries() throws -> [URL] {
        try disk.children(of: root).filter { $0.lastPathComponent.hasPrefix("attachment-recovery-") }
    }

    func testReadOnlyDamageRepairsWithoutChangingTheRetainedFileOrOtherLinks() throws {
        let opened = try prepare()
        let original = try XCTUnwrap(disk.entry(at: attachment))
        let rules = try WindowsFileFixture.rules(of: attachment)
        let other = root.appendingPathComponent("third-link")
        try disk.linkExclusive(from: attachment, to: other)
        // The ordinary removal API must not inherit the repair exception.
        XCTAssertThrowsError(try disk.unlinkIfPresent(other))
        let imported = try reopen().importPortable(opened)
        XCTAssertEqual(imported.settings.userName, "exported")
        let store = try reopen()
        XCTAssertEqual(try store.load(), imported)
        XCTAssertEqual(try store.loadAttachment(id: id), plain)
        XCTAssertNotEqual(try disk.entry(at: attachment), original)
        let folders = try recoveries()
        XCTAssertEqual(folders.count, 1)
        let kept = try XCTUnwrap(folders.first).appendingPathComponent(attachment.lastPathComponent)
        try checkOriginal(kept, identity: original, rules: rules)
        try checkOriginal(other, identity: original, rules: rules)
    }

    private enum PublicationError: Error { case blocked(Int) }

    func testReadOnlyStateRollsBackReadOnlyAttachmentAndReopensBeforeRetry() throws {
        let opened = try prepare()
        let original = try XCTUnwrap(disk.entry(at: attachment))
        let rules = try WindowsFileFixture.rules(of: attachment)
        try WindowsFileFixture.setAttributes(state, readOnly: true, hidden: false)
        let previous = try disk.read(state), file = attachment, destination = state, before = damaged
        let store = try LocalStateStore(root: root, protector: DeviceKeyProtector(root: root),
                                        exportCrypto: fixtureExportCrypto, publish: { source, target in
            if target == destination {
                // Reach the actual Windows publication call after replacing the attachment.
                XCTAssertNotEqual(try TransactionFiles().read(file), before)
                do { try FilePublication.publish(source, to: target) }
                catch { throw PublicationError.blocked((error as NSError).code) }
            } else {
                try FilePublication.publish(source, to: target)
            }
        }, setFilePermissions: { try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: $0.path) })
        XCTAssertThrowsError(try store.importPortable(opened)) {
            guard case PublicationError.blocked(let code) = $0 else { return XCTFail("Unexpected failure: \($0)") }
            XCTAssertEqual(code, Int(ERROR_ACCESS_DENIED))
        }
        // Check before load() can replay any unfinished rollback.
        XCTAssertEqual(try disk.read(state), previous)
        try checkReadOnly(state)
        try checkOriginal(attachment, identity: original, rules: rules)
        XCTAssertTrue(try recoveries().isEmpty)
        let restored = try reopen()
        XCTAssertEqual(try restored.load().settings.userName, "current")
        try WindowsFileFixture.setAttributes(state, readOnly: false, hidden: false)
        _ = try restored.importPortable(opened)
        let retried = try reopen()
        XCTAssertEqual(try retried.load().settings.userName, "exported")
        XCTAssertEqual(try retried.loadAttachment(id: id), plain)
    }

    func testDeletePermissionIsStillRequiredEvenWithAnotherVerifiedLink() throws {
        _ = try prepare()
        let folder = attachment.deletingLastPathComponent()
        let kept = root.appendingPathComponent("kept")
        try disk.linkExclusive(from: attachment, to: kept)
        let original = try XCTUnwrap(disk.entry(at: attachment))
        let onFolder = try WindowsFileFixture.rules(of: folder)
        let onFile = try WindowsFileFixture.rules(of: attachment)
        // Deny FILE_DELETE_CHILD on the parent as well as DELETE on the file.
        try WindowsFileFixture.setRules("D:P(D;;0x40;;;WD)(A;;FA;;;OW)", on: folder)
        defer { XCTAssertNoThrow(try WindowsFileFixture.setRules(onFolder, on: folder)) }
        try WindowsFileFixture.setRules("D:P(D;;0x10000;;;WD)(A;;FA;;;OW)", on: attachment)
        defer { XCTAssertNoThrow(try WindowsFileFixture.setRules(onFile, on: attachment)) }
        let denied = try WindowsFileFixture.rules(of: attachment)
        XCTAssertThrowsError(try disk.unlinkDuplicate(attachment, keeping: kept, matching: original)) {
            XCTAssertEqual(($0 as NSError).code, Int(ERROR_ACCESS_DENIED))
        }
        try checkOriginal(attachment, identity: original, rules: denied)
        try checkOriginal(kept, identity: original, rules: denied)
    }
}
#endif
