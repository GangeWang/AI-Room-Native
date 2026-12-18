import Foundation
import XCTest
@testable import AIROOMCore

/// Uses only the production transaction and filesystem so it can also run
/// independently of the Apple app, backup cryptography and the rest of Core.
final class MaterialTransactionTests: XCTestCase {
    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("交易 🍵 \(UUID())")
    private let first = UUID(), second = UUID()
    private var transaction: MaterialTransaction { MaterialTransaction(root: root) }

    override func setUpWithError() throws {
        try fm.createDirectory(at: root.appendingPathComponent("attachments"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    private func file(_ id: UUID, in directory: URL? = nil) -> URL {
        (directory ?? root).appendingPathComponent("attachments/\(id).aesgcm")
    }

    private func staged(encrypted: Bool = true) throws -> URL {
        let stage = try transaction.begin(ids: [first, second], encrypted: encrypted)
        try fm.createDirectory(at: stage.appendingPathComponent("attachments"), withIntermediateDirectories: false)
        try Data([1]).write(to: file(first, in: stage))
        try Data([2]).write(to: file(second, in: stage))
        try Data([3]).write(to: stage.appendingPathComponent(encrypted ? "state.aesgcm" : "state.json"))
        return stage
    }

    func testRollbackAfterCollisionPreservesEarlierAttachment() throws {
        let stage = try staged()
        try Data([9]).write(to: file(second))
        try transaction.install(first, from: stage)
        XCTAssertThrowsError(try transaction.install(second, from: stage))
        try transaction.locked { try transaction.recover() }
        XCTAssertFalse(fm.fileExists(atPath: file(first).path))
        XCTAssertEqual(try Data(contentsOf: file(second)), Data([9]))
        XCTAssertFalse(fm.fileExists(atPath: stage.path))
    }

    func testLegacyRollbackKeepsSameBytesUnderNewIdentity() throws {
        let stage = try staged(encrypted: false)
        try transaction.install(first, from: stage)
        try transaction.install(second, from: stage)
        try fm.removeItem(at: file(second))
        try Data([2]).write(to: file(second))
        try transaction.recover()
        XCTAssertFalse(fm.fileExists(atPath: file(first).path))
        XCTAssertEqual(try Data(contentsOf: file(second)), Data([2]))
        XCTAssertFalse(fm.fileExists(atPath: stage.path))
    }

    func testCommitPreservesLinksAndRetriesStageCleanup() throws {
        let stage = try staged()
        try transaction.install(first, from: stage)
        try fm.moveItem(at: stage.appendingPathComponent("state.aesgcm"), to: root.appendingPathComponent("state.aesgcm"))
        let blocked = MaterialTransaction(root: root, removeStage: { _ in throw CocoaError(.fileWriteNoPermission) })
        try blocked.recover()
        XCTAssertTrue(fm.fileExists(atPath: stage.path))
        try transaction.recover()
        XCTAssertEqual(try Data(contentsOf: file(first)), Data([1]))
        XCTAssertFalse(fm.fileExists(atPath: stage.path))
    }

    func testFailedUnlinkContinuesThenRetriesOnlyRemainingLink() throws {
        let stage = try staged()
        try transaction.install(first, from: stage)
        try transaction.install(second, from: stage)
        let blocked = MaterialTransaction(root: root, removeLink: { [self] url in
            if url.lastPathComponent == file(first).lastPathComponent { throw CocoaError(.fileWriteNoPermission) }
            try fm.removeItem(at: url)
        })
        XCTAssertThrowsError(try blocked.recover()) { error in
            let remaining = (error as? AttachmentRollbackError)?.remaining
            XCTAssertEqual(remaining?.count, 1)
            XCTAssertTrue(remaining?.first?.contains(self.first.uuidString) == true)
        }
        XCTAssertTrue(fm.fileExists(atPath: stage.path))
        XCTAssertTrue(fm.fileExists(atPath: file(first).path))
        XCTAssertFalse(fm.fileExists(atPath: file(second).path))
        try transaction.recover()
        XCTAssertFalse(fm.fileExists(atPath: file(first).path))
        XCTAssertFalse(fm.fileExists(atPath: stage.path))
    }

    func testCopiedManifestCannotClaimAnotherDirectory() throws {
        let stage = try staged()
        let original = root.appendingPathComponent("retained")
        try fm.moveItem(at: stage, to: original)
        try fm.copyItem(at: original, to: stage)
        try transaction.recover()
        XCTAssertEqual(try Data(contentsOf: file(first, in: stage)), Data([1]))
    }

    func testSymbolicManifestIsNotAReceipt() throws {
        let stage = try staged()
        let marker = stage.appendingPathComponent("airoom-material-v1")
        let original = root.appendingPathComponent("original")
        try fm.moveItem(at: marker, to: original)
        try fm.createSymbolicLink(at: marker, withDestinationURL: original)
        try transaction.recover()
        XCTAssertTrue(fm.fileExists(atPath: stage.path))
        XCTAssertTrue(fm.fileExists(atPath: original.path))
    }

    func testSymlinkedAttachmentDirectoryCannotRedirectRollback() throws {
        let stage = try staged()
        try transaction.install(first, from: stage)
        let outside = root.appendingPathComponent("retained")
        let attachments = root.appendingPathComponent("attachments")
        try fm.moveItem(at: attachments, to: outside)
        try fm.createSymbolicLink(at: attachments, withDestinationURL: outside)
        try transaction.recover()
        let kept = outside.appendingPathComponent(file(first).lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: kept), Data([1]))
        XCTAssertFalse(fm.fileExists(atPath: stage.path))
    }

    func testInvalidStateEntryStopsCleanup() throws {
        let stage = try staged()
        try transaction.install(first, from: stage)
        let state = stage.appendingPathComponent("state.aesgcm")
        try fm.removeItem(at: state)
        try fm.createDirectory(at: state, withIntermediateDirectories: false)
        XCTAssertThrowsError(try transaction.recover()) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadCorruptFile)
        }
        XCTAssertTrue(fm.fileExists(atPath: stage.path))
        XCTAssertEqual(try Data(contentsOf: file(first)), Data([1]))
    }

    func testLockFailureDoesNotEnterTransaction() throws {
        let missing = root.appendingPathComponent("absent")
        XCTAssertThrowsError(try MaterialTransaction(root: missing).locked { XCTFail("locked a missing directory") })
        XCTAssertFalse(fm.fileExists(atPath: missing.path))
    }
}
