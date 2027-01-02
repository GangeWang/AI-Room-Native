#if os(macOS)
import AIROOMFiles
import Darwin
import Foundation
import XCTest
@testable import AIROOMCore

/// Use the Finder flag on disposable files. A permissions-only fake does
/// not exercise copyItem's metadata or failed recursive deletion.
final class DeskLockedSnapshotTests: XCTestCase {
    private let manager = FileManager.default
    private let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("finder-\(UUID())", isDirectory: true)
    private var root: URL { base.appendingPathComponent("desk", isDirectory: true) }
    private let topic = UUID()

    override func tearDownWithError() throws {
        guard manager.fileExists(atPath: base.path) else { return }
        for url in try items(in: base) where try locked(url) {
            try manager.setAttributes([.immutable: false], ofItemAtPath: url.path)
        }
        try manager.removeItem(at: base)
    }

    private func locked(_ item: URL) throws -> Bool {
        var value = stat()
        guard lstat(item.path, &value) == 0 else { throw CocoaError(.fileReadUnknown) }
        return value.st_flags & UInt32(UF_IMMUTABLE) != 0
    }

    private func items(in folder: URL) throws -> [URL] {
        let entries = try XCTUnwrap(manager.enumerator(at: folder, includingPropertiesForKeys: nil))
        return entries.compactMap { $0 as? URL }
    }

    private func lock(_ file: URL) throws {
        try manager.setAttributes([.immutable: true], ofItemAtPath: file.path)
        XCTAssertTrue(try locked(file))
    }

    func testPersonalUndoLeavesOneOriginalAfterThreeLockedTurns() throws {
        try threeTurns(personal: true)
    }

    func testProjectUndoKeepsBothPrivateTreesBoundedAndTheOriginalLocked() throws {
        try threeTurns(personal: false)
    }

    private func threeTurns(personal: Bool) throws {
        let desk = try DeskWorkspace(root: root)
        let owner = personal ? try desk.personalFolder(.codex) : base.appendingPathComponent("project", isDirectory: true)
        let original = personal ? "" : owner.path
        let file = owner.appendingPathComponent("a.txt")
        let other = owner.appendingPathComponent("sub/locked.txt")
        try manager.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: file)
        try Data([42]).write(to: other)
        try lock(other)
        let originalID = try WorkspaceRoot.readRegularFile(other).identity
        for n: UInt8 in 2...4 {
            try desk.beginRound(topic: topic, agent: .codex, original: original)
            let work = try desk.workingFolder(topic: topic, agent: .codex, original: original)
            try Data([n]).write(to: work.appendingPathComponent("a.txt"))
            try desk.finishRound(topic: topic, agent: .codex, original: original)
            if !personal { _ = try desk.apply(topic: topic, original: original) }
            XCTAssertEqual(try Data(contentsOf: file), Data([n]))
            let files = try items(in: root).filter { $0.lastPathComponent == "locked.txt" }
            XCTAssertEqual(files.count, personal ? 3 : 4)
            let lockedIDs = try files.filter { try locked($0) }.map { try WorkspaceRoot.readRegularFile($0).identity }
            XCTAssertEqual(lockedIDs, personal ? [originalID] : [])
            XCTAssertTrue(try locked(other))
        }
        XCTAssertNil(try desk.undoReportingCleanup(topic: topic, agent: .codex, original: original))
        XCTAssertEqual(try Data(contentsOf: file), Data([3]))
        XCTAssertTrue(try locked(other))
        XCTAssertEqual(try WorkspaceRoot.readRegularFile(other).identity, originalID)
        XCTAssertEqual(try Data(contentsOf: other), Data([42]))
        XCTAssertEqual(try items(in: root).filter { $0.lastPathComponent == "locked.txt" }.count, personal ? 1 : 2)
        XCTAssertFalse(desk.canUndo(topic: topic))
        let reopened = try DeskWorkspace(root: root)
        XCTAssertFalse(reopened.canUndo(topic: topic))
        XCTAssertThrowsError(try reopened.undoReportingCleanup(topic: topic, agent: .codex, original: original)) {
            guard case WorkspaceError.invalidPhase = $0 else { return XCTFail("\($0)") }
        }
    }

    func testEditAndDeletionOfALockedOriginalAreRefusedAndCanRetryAfterOwnerUnlocks() throws {
        let desk = try DeskWorkspace(root: root)
        let owner = base.appendingPathComponent("original", isDirectory: true)
        try manager.createDirectory(at: owner, withIntermediateDirectories: true)
        let file = owner.appendingPathComponent("locked.txt")
        try Data([1]).write(to: file)
        try lock(file)
        try desk.beginRound(topic: topic, agent: .codex, original: owner.path)
        let work = try desk.workingFolder(topic: topic, agent: .codex, original: owner.path)
        let copy = work.appendingPathComponent("locked.txt")
        XCTAssertFalse(try locked(copy))
        try Data([2]).write(to: copy)
        XCTAssertThrowsError(try desk.apply(topic: topic, original: owner.path))
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
        XCTAssertTrue(try locked(file))
        XCTAssertNil(desk.recoveryJournal(topic: topic))
        try manager.removeItem(at: copy)
        XCTAssertThrowsError(try desk.apply(topic: topic, original: owner.path))
        XCTAssertTrue(try locked(file))
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
        XCTAssertNil(desk.recoveryJournal(topic: topic))
        try Data([2]).write(to: copy)
        try manager.setAttributes([.immutable: false], ofItemAtPath: file.path)
        XCTAssertEqual(try desk.apply(topic: topic, original: owner.path).map(\.path), ["locked.txt"])
        XCTAssertEqual(try Data(contentsOf: file), Data([2]))
        try lock(file)
        XCTAssertThrowsError(try desk.undoReportingCleanup(topic: topic, agent: .codex, original: owner.path))
        XCTAssertEqual(try Data(contentsOf: file), Data([2]))
        XCTAssertTrue(try locked(file))
        XCTAssertTrue(desk.canUndo(topic: topic))
        try manager.setAttributes([.immutable: false], ofItemAtPath: file.path)
        XCTAssertNil(try desk.undoReportingCleanup(topic: topic, agent: .codex, original: owner.path))
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
    }

    func testDiscardSweepsLockedFilesFromOldStageAndNestedTransaction() throws {
        let actual = base.appendingPathComponent("actual", isDirectory: true)
        let alias = base.appendingPathComponent("alias", isDirectory: true)
        try manager.createDirectory(at: actual, withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: alias, withDestinationURL: actual)
        let desk = try DeskWorkspace(root: alias.appendingPathComponent("desk", isDirectory: true))
        let owner = base.appendingPathComponent("owner", isDirectory: true)
        try manager.createDirectory(at: owner, withIntermediateDirectories: true)
        let file = owner.appendingPathComponent("locked.txt")
        try Data([42]).write(to: file)
        try lock(file)
        let stage = desk.staging.stageDirectory(topic)
        for child in ["work", "baseline", "transaction-\(UUID())/baseline-before"] {
            let slot = stage.appendingPathComponent(child, isDirectory: true)
            try manager.createDirectory(at: slot, withIntermediateDirectories: true)
            try manager.copyItem(at: file, to: slot.appendingPathComponent("locked.txt"))
        }
        _ = try desk.discard(topic: topic)
        let discarded = actual.appendingPathComponent("desk/copies/discarded", isDirectory: true)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: discarded.path), [])
        XCTAssertEqual(try Data(contentsOf: file), Data([42]))
        XCTAssertTrue(try locked(file))
    }

    func testLockedLegacyRoundCanBeReplacedAndOldSnapshotsRemoved() throws {
        let desk = try DeskWorkspace(root: root)
        let home = try desk.personalFolder(.codex)
        let file = home.appendingPathComponent("locked.txt")
        try Data([1]).write(to: file)
        try lock(file)
        let round = root.appendingPathComponent("rounds/\(topic)")
        for folder in ["work", "personal-after"] {
            try manager.createDirectory(at: round.appendingPathComponent(folder), withIntermediateDirectories: true)
            try manager.copyItem(at: file, to: round.appendingPathComponent("\(folder)/locked.txt"))
            XCTAssertTrue(try locked(round.appendingPathComponent("\(folder)/locked.txt")))
        }
        try desk.beginRound(topic: topic, agent: .codex, original: "")
        try desk.finishRound(topic: topic, agent: .codex, original: "")
        let rounds = try manager.contentsOfDirectory(atPath: round.deletingLastPathComponent().path)
        XCTAssertEqual(rounds, [topic.uuidString])
        try lock(round.appendingPathComponent("work/locked.txt"))
        XCTAssertNil(try desk.undoReportingCleanup(topic: topic, agent: .codex, original: ""))
        XCTAssertTrue(try manager.contentsOfDirectory(atPath: round.deletingLastPathComponent().path).isEmpty)
        XCTAssertTrue(try locked(file))
    }
}
#endif
