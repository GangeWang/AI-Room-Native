import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

final class AttachmentDeliveryPathTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("delivery-\(UUID())", isDirectory: true)
    private let disk = TransactionFiles()
    private let password = "fixture only"

    override func setUpWithError() throws { try disk.createPrivateDirectory(root) }
    override func tearDownWithError() throws { try disk.removeDirectory(root) }

    private func store() throws -> LocalStateStore {
        try LocalStateStore(root: root.appendingPathComponent("data"), protector: BackupTestProtector())
    }

    func testExportDistinguishesNoAttachmentsFromAnUnreadableDirectory() throws {
        let store = try store()
        try store.save(SavedState())
        let output = root.appendingPathComponent("original.airoomexport")
        try store.exportPortable(to: output, password: password, rounds: 10_000)
        XCTAssertTrue(try store.openPortable(output, password: password).attachments.isEmpty)
        let original = try Data(contentsOf: output)
        let bad = store.root.appendingPathComponent("attachments")
        try Data("not a directory".utf8).write(to: bad)
        XCTAssertThrowsError(try store.attachmentIDs())
        XCTAssertThrowsError(try store.exportPortable(to: output, password: password, rounds: 10_000))
        XCTAssertEqual(try Data(contentsOf: output), original)
    }

    func testUnreadableTextCannotBecomeASuccessfulPartialPrompt() throws {
        let store = try store()
        let first = ChatAttachment(fileName: "a.txt", kind: .text, mediaType: "text/plain", byteCount: 3)
        let last = ChatAttachment(fileName: "b.txt", kind: .text, mediaType: "text/plain", byteCount: 3)
        try store.storeAttachment(Data("one".utf8), id: first.id)
        XCTAssertThrowsError(try AttachmentPreparation.prepare([first], from: nil))
        XCTAssertThrowsError(try AttachmentPreparation.prepare([first, last], from: store))
        try store.storeAttachment(Data("two".utf8), id: last.id)
        let prepared = try AttachmentPreparation.prepare([first, last], from: store)
        XCTAssertTrue(prepared.inline.contains("one") && prepared.inline.contains("two"))
        XCTAssertNil(prepared.scratch)
        let second = store.root.appendingPathComponent("attachments/\(last.id).aesgcm")
        try Data("corrupt".utf8).write(to: second)
        XCTAssertThrowsError(try AttachmentPreparation.prepare([first, last], from: store))
        XCTAssertThrowsError(try store.exportPortable(password: password, rounds: 10_000))
    }

    func testImportReusesTheSameBytesAndRefusesToReplaceAnExistingID() throws {
        let store = try store()
        let id = UUID(), fresh = UUID()
        let existing = Data("kept".utf8)
        let current = SavedState()
        try store.save(current)
        try store.storeAttachment(existing, id: id)
        var state = current
        state.settings.userName = "incoming"
        var transfer = PortableExport(state: state, attachments: [
            id.uuidString: Data("wrong".utf8), fresh.uuidString: Data("new".utf8)
        ])
        XCTAssertThrowsError(try store.importPortable(transfer))
        XCTAssertEqual(try store.loadAttachment(id: id), existing)
        XCTAssertEqual(try store.attachmentIDs(), [id])
        XCTAssertEqual(try store.load(), current)
        transfer.attachments[id.uuidString] = existing
        _ = try store.importPortable(transfer)
        XCTAssertEqual(try store.loadAttachment(id: fresh), Data("new".utf8))
        XCTAssertEqual(try store.loadAttachment(id: id), existing)
        XCTAssertEqual(try store.load().settings.userName, "incoming")
    }

    func testImportRollsBackNewAttachmentsWhenTheFinalPublicationFails() throws {
        let store = try store()
        let old = SavedState(), fresh = UUID()
        try store.save(old)
        let stateFile = store.root.appendingPathComponent("state.aesgcm")
        let blocked = try LocalStateStore(root: store.root, protector: BackupTestProtector(), publish: { source, target in
            if target == stateFile { throw CocoaError(.fileWriteNoPermission) }
            try FilePublication.publish(source, to: target)
        }, setFilePermissions: { _ in })
        var state = old
        state.settings.userName = "rejected"
        let incoming = PortableExport(state: state, attachments: [fresh.uuidString: Data("new".utf8)])
        XCTAssertThrowsError(try blocked.importPortable(incoming))
        XCTAssertEqual(try store.load(), old)
        XCTAssertTrue(try store.attachmentIDs().isEmpty)
        XCTAssertFalse(try disk.children(of: store.root).contains { $0.lastPathComponent.hasPrefix(".material-") })
    }

    func testMalformedAndDuplicateAttachmentIDsDoNotPartiallyImport() throws {
        let store = try store()
        let old = SavedState()
        try store.save(old)
        var state = old
        state.settings.userName = "invalid import"
        let key = "ABCDEF00-0000-0000-0000-000000000001"
        for alias in ["not-an-id", key.lowercased()] {
            let bytes = Data("attachment".utf8)
            let export = PortableExport(state: state, attachments: [key: bytes, alias: bytes])
            XCTAssertThrowsError(try store.importPortable(export, prepare: { _ in XCTFail("Rejected input must not reach preparation.") })) {
                XCTAssertEqual($0 as? PortableExportError, .wrongPasswordOrDamaged)
            }
            XCTAssertTrue(try store.listedBackups().isEmpty)
            XCTAssertEqual(try store.load(), old)
            XCTAssertTrue(try store.attachmentIDs().isEmpty)
        }
    }

    func testRedirectedAttachmentRootCannotReceiveFilesDuringImport() throws {
        let store = try store(), old = SavedState()
        try store.save(old)
        let target = root.appendingPathComponent("outside", isDirectory: true)
        try disk.createPrivateDirectory(target)
        let link = store.root.appendingPathComponent("attachments", isDirectory: true)
        #if os(Windows)
        try WindowsFileFixture.junction(at: link, to: target)
        #else
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #endif
        var next = old
        next.settings.userName = "invalid target"
        let id = UUID(), bytes = Data("unrelated".utf8)
        let incoming = PortableExport(state: next, attachments: [id.uuidString: bytes])
        func checkFolderError(_ error: Error) {
            XCTAssertEqual(error as? AttachmentError, .redirectedFolder)
            XCTAssertTrue(error.localizedDescription.contains("attachments"))
        }
        XCTAssertThrowsError(try store.storeAttachment(bytes, id: id)) { checkFolderError($0) }
        XCTAssertThrowsError(try store.exportPortable(password: password, rounds: 10_000)) { checkFolderError($0) }
        XCTAssertThrowsError(try store.importPortable(incoming)) { checkFolderError($0) }
        XCTAssertTrue(try disk.children(of: target).isEmpty)
        XCTAssertEqual(try store.load(), old)
        XCTAssertThrowsError(try store.attachmentIDs())
    }

    func testRepeatedLoungeReferenceRetainsBothPositionsAndCleansUp() throws {
        let store = try store()
        let first = ChatAttachment(fileName: "a.png", kind: .image, mediaType: "image/png", byteCount: 3)
        let next = ChatAttachment(fileName: "b.png", kind: .image, mediaType: "image/png", byteCount: 3)
        let a = Data("one".utf8), b = Data("two".utf8)
        try store.storeAttachment(a, id: first.id)
        try store.storeAttachment(b, id: next.id)
        let items = [first, next, first]
        let result = try AttachmentPreparation.prepare(items, from: store, temporary: root)
        XCTAssertEqual(result.files.map(\.attachment), items)
        XCTAssertEqual(try result.files.map { try Data(contentsOf: $0.file) }, [a, b, a])
        AttachmentPreparation.removeScratch(result.scratch)
        XCTAssertNil(try disk.entry(at: XCTUnwrap(result.scratch)))
    }

    func testPartialPreparationCleansOnlyItsOwnFiles() throws {
        let store = try store()
        let a = ChatAttachment(fileName: "a.png", kind: .image, mediaType: "image/png", byteCount: 3)
        let b = ChatAttachment(fileName: "b.pdf", kind: .pdf, mediaType: "application/pdf", byteCount: 3)
        try store.storeAttachment(Data("one".utf8), id: a.id)
        let existing = root.appendingPathComponent("airoom-attachments-other")
        try Data("keep".utf8).write(to: existing)
        let before = try disk.children(of: root).map(\.path).sorted()
        XCTAssertThrowsError(try AttachmentPreparation.prepare([a, b], from: store, temporary: root))
        XCTAssertEqual(try disk.children(of: root).map(\.path).sorted(), before)
        XCTAssertEqual(try Data(contentsOf: existing), Data("keep".utf8))
    }
}
