#if os(Windows)
import AIROOMFiles
import Foundation
import WinSDK
import XCTest
@testable import AIROOMCore

/// Exercise the actual write-back journal and the public Undo path, including
/// a new DeskWorkspace for recovery. Each test uses its own trash directory.
final class WindowsDeleteRecoveryTests: XCTestCase {
    private let files = FileManager.default
    private let topic = Foundation.UUID()
    private var base: URL!
    private var desk: DeskWorkspace!
    private var original: URL { base.appendingPathComponent("project") }
    private var file: URL { original.appendingPathComponent("item.txt") }
    private var created: Date!
    private var modified: Date!
    private var journal: URL { desk.staging.stageDirectory(topic).appendingPathComponent("write-back.json") }

    override func setUpWithError() throws {
        base = files.temporaryDirectory.appendingPathComponent("desk-undo-\(Foundation.UUID())", isDirectory: true)
        try files.createDirectory(at: original, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: file)
        try files.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_600_000_000)], ofItemAtPath: file.path)
        created = try XCTUnwrap(files.attributesOfItem(atPath: file.path)[.creationDate] as? Date)
        modified = try XCTUnwrap(files.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
        desk = try reopen()
    }

    override func tearDownWithError() throws {
        desk = nil
        if let base { try WorkspaceCopies().remove(base) }
    }

    private func reopen() throws -> DeskWorkspace {
        let bin = base.appendingPathComponent("trash", isDirectory: true)
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        return try DeskWorkspace(root: base.appendingPathComponent("desk")) { item in
            let output = bin.appendingPathComponent(Foundation.UUID().uuidString)
            try FileManager.default.moveItem(at: item, to: output)
            return output
        }
    }

    private func removeFromCopy() throws {
        try desk.beginRound(topic: topic, agent: .claude, original: original.path)
        try files.removeItem(at: desk.staging.workingDirectory(topic).appendingPathComponent("item.txt"))
    }

    private func recoverableDeletion() throws -> (DeskRecovery, DeskRecovery.Record) {
        let undo = DeskRecovery(folder: original, journal: journal, targets: [:])
        let before = desk.staging.baselineDirectory(topic).appendingPathComponent("item.txt")
        let record = try undo.prepare([.init(path: "item.txt", before: before, after: nil)], preservePermissions: true) { _, _ in [:] }
        return (undo, record)
    }

    private func checkRestored() throws {
        XCTAssertEqual(try Data(contentsOf: file), Data("old".utf8))
        XCTAssertTrue(try WindowsFileFixture.isHidden(file))
        XCTAssertEqual(try files.attributesOfItem(atPath: file.path)[.creationDate] as? Date, created)
        XCTAssertEqual(try files.attributesOfItem(atPath: file.path)[.modificationDate] as? Date, modified)
    }

    func testSecondFileLockedRollsBackTheExactEntryInAJournaledWrite() throws {
        let last = original.appendingPathComponent("z.txt")
        try Data("was".utf8).write(to: last)
        try WindowsFileFixture.setAttributes(file, readOnly: false, hidden: true)
        let identity = try WorkspaceRoot.readRegularFile(file).identity
        let permissions = try WindowsFileFixture.rules(of: file)
        try removeFromCopy()
        try Data("now".utf8).write(to: desk.staging.workingDirectory(topic).appendingPathComponent("z.txt"))
        let release = try WindowsFileFixture.denyDeletion(of: last)
        defer { release() }
        XCTAssertThrowsError(try desk.apply(topic: topic, original: original.path)) { error in
            XCTAssertEqual((error as NSError).code, WindowsFileFixture.sharingViolation)
        }
        try checkRestored()
        XCTAssertEqual(try WorkspaceRoot.readRegularFile(file).identity, identity)
        XCTAssertEqual(try WindowsFileFixture.rules(of: file), permissions)
        XCTAssertEqual(try Data(contentsOf: last), Data("was".utf8))
        XCTAssertFalse(files.fileExists(atPath: journal.path))
    }

    func testUserUndoNeverOverwritesANewFileAtTheOldName() throws {
        try removeFromCopy()
        _ = try desk.apply(topic: topic, original: original.path)
        try Data("new".utf8).write(to: file, options: .withoutOverwriting)
        let identity = try WorkspaceRoot.readRegularFile(file).identity
        desk = try reopen()
        XCTAssertThrowsError(try desk.undoRound(topic: topic, agent: .claude, original: original.path))
        XCTAssertEqual(try WorkspaceRoot.readRegularFile(file).identity, identity)
        XCTAssertEqual(try Data(contentsOf: file), Data("new".utf8))
        XCTAssertTrue(desk.canUndo(topic: topic))
    }

    func testUserCanUndoADeletionAfterReopeningAndApplyingAnotherChange() throws {
        try WindowsFileFixture.setAttributes(file, readOnly: false, hidden: true)
        try removeFromCopy()
        _ = try desk.apply(topic: topic, original: original.path)
        XCTAssertFalse(files.fileExists(atPath: file.path))
        try Data("another".utf8).write(to: desk.staging.workingDirectory(topic).appendingPathComponent("later.txt"))
        _ = try desk.apply(topic: topic, original: original.path)
        desk = try reopen()
        try desk.undoRound(topic: topic, agent: .claude, original: original.path)
        try checkRestored()
        XCTAssertFalse(files.fileExists(atPath: original.appendingPathComponent("later.txt").path))
    }

    func testAnInterruptionAfterTheRenameCanBeRecoveredFromTheSnapshot() throws {
        try WindowsFileFixture.setAttributes(file, readOnly: false, hidden: true)
        try removeFromCopy()
        let (undo, record) = try recoverableDeletion()
        // Close all handles without either commit or rollback, as on exit.
        do {
            let pending = WorkspaceRoot.PendingRemovals(in: try WorkspaceRoot(original), beside: journal)
            try pending.hold("item.txt", expected: undo.transactionFolder(record.id).appendingPathComponent("before-0"),
                             verifyingSnapshot: true)
        }
        XCTAssertFalse(files.fileExists(atPath: file.path))
        desk = try reopen()
        _ = try desk.recover(topic: topic, agent: .claude, original: original.path)
        try checkRestored()
    }

    func testRecoveryNeverReplacesAnUnrelatedFileAtTheOldPath() throws {
        try removeFromCopy()
        let (undo, record) = try recoverableDeletion()
        let transaction = undo.transactionFolder(record.id)
        do {
            let pending = WorkspaceRoot.PendingRemovals(in: try WorkspaceRoot(original), beside: journal)
            try pending.hold("item.txt", expected: transaction.appendingPathComponent("before-0"), verifyingSnapshot: true)
        }
        try Data("newer".utf8).write(to: file, options: .withoutOverwriting)
        desk = try reopen()
        XCTAssertThrowsError(try desk.recover(topic: topic, agent: .claude, original: original.path))
        XCTAssertEqual(try Data(contentsOf: file), Data("newer".utf8))
        XCTAssertTrue(files.fileExists(atPath: journal.path))
        XCTAssertEqual(try Data(contentsOf: transaction.appendingPathComponent("before-0")), Data("old".utf8))
    }

    private func expectRefusal(_ reason: WindowsUndoRefusal.Reason, _ operation: () throws -> Void) throws {
        let prior = try WorkspaceRoot.readRegularFile(file).identity
        XCTAssertThrowsError(try operation()) { error in
            guard let kept = error as? WindowsUndoRefusal else { return XCTFail("Unexpected failure \(error)") }
            XCTAssertEqual(kept.reason, reason)
            XCTAssertEqual(kept.path, self.file.path)
            XCTAssertTrue(kept.localizedDescription.contains(kept.path))
        }
        XCTAssertEqual(try WorkspaceRoot.readRegularFile(file).identity, prior)
        XCTAssertEqual(try Data(contentsOf: file), Data("old".utf8))
        XCTAssertFalse(files.fileExists(atPath: journal.path))
    }

    private func extraStream(write: Bool) throws -> UInt8 {
        let stream = PathRules.windows.native(file.path) + ":fixture"
        let opened = stream.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, write ? DWORD(GENERIC_WRITE) : DWORD(GENERIC_READ), 0, nil,
                        write ? DWORD(CREATE_NEW) : DWORD(OPEN_EXISTING), 0, nil)
        }
        guard let opened, opened != INVALID_HANDLE_VALUE else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        defer { CloseHandle(opened) }
        var byte: UInt8 = write ? 42 : 0
        var count: DWORD = 0
        let ok = write ? WriteFile(opened, &byte, 1, &count, nil) : ReadFile(opened, &byte, 1, &count, nil)
        guard ok, count == 1 else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        return byte
    }

    func testASecondStreamAddedAfterTheCopyKeepsTheOriginalInPlace() throws {
        try removeFromCopy()
        _ = try extraStream(write: true)
        try expectRefusal(.streams) { _ = try desk.apply(topic: topic, original: original.path) }
        XCTAssertEqual(try extraStream(write: false), 42)
    }

    func testProtectedAccessRulesCannotBeReplacedByInheritedOnes() throws {
        try removeFromCopy()
        let ordinary = try WindowsFileFixture.rules(of: file)
        try WindowsFileFixture.setRules("D:P(A;;FA;;;SY)(A;;FA;;;OW)", on: file)
        let protected = try WindowsFileFixture.rules(of: file)
        XCTAssertNotEqual(ordinary, protected)
        try expectRefusal(.customAccess) { _ = try desk.apply(topic: topic, original: original.path) }
        XCTAssertEqual(try WindowsFileFixture.rules(of: file), protected)
    }

    func testAnExistingHardLinkPreservesTheSharedIdentity() throws {
        try removeFromCopy()
        let other = base.appendingPathComponent("linked.txt")
        let ok = PathRules.windows.native(other.path).withCString(encodedAs: UTF16.self) { name in
            PathRules.windows.native(file.path).withCString(encodedAs: UTF16.self) { CreateHardLinkW(name, $0, nil) }
        }
        guard ok else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        try expectRefusal(.links) { _ = try desk.apply(topic: topic, original: original.path) }
        XCTAssertEqual(try WorkspaceRoot.readRegularFile(file).identity, try WorkspaceRoot.readRegularFile(other).identity)
    }

    func testAnUnrepresentableAttributeIsNotDiscarded() throws {
        try removeFromCopy()
        let ok = PathRules.windows.native(file.path).withCString(encodedAs: UTF16.self) {
            SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_NOT_CONTENT_INDEXED))
        }
        guard ok else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        try expectRefusal(.attributes) { _ = try desk.apply(topic: topic, original: original.path) }
    }

    func testHiddenAttributeChangedAfterPreparationStopsBeforeRename() throws {
        try removeFromCopy()
        let (undo, record) = try recoverableDeletion()
        let prior = try WorkspaceRoot.readRegularFile(file).identity
        try WindowsFileFixture.setAttributes(file, readOnly: false, hidden: true)
        XCTAssertThrowsError(try undo.apply(record)) { error in
            guard case WorkspaceError.conflict = error else { return XCTFail("Unexpected failure \(error)") }
        }
        XCTAssertEqual(try WorkspaceRoot.readRegularFile(file).identity, prior)
        try checkRestored()
    }

    func testRecheckTheOpenOriginalIfMetadataChangedAfterPreparation() throws {
        try removeFromCopy()
        let (undo, record) = try recoverableDeletion()
        _ = try extraStream(write: true)
        try expectRefusal(.streams) { try undo.apply(record) }
        XCTAssertEqual(try extraStream(write: false), 42)
    }
}
#endif
