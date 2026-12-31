#if os(Windows)
import AIROOMFiles
import Foundation
import WinSDK
import XCTest
@testable import AIROOMCore

/// Use NTFS attributes and real sharing modes on files owned by this test.
final class WindowsDeskUndoCleanupTests: XCTestCase {
    private let base = FileManager.default.temporaryDirectory.appendingPathComponent("wu-\(Foundation.UUID())")
    private var root: URL { base.appendingPathComponent("desk") }
    private let topic = Foundation.UUID()
    private var owner: URL { base.appendingPathComponent("source") }
    private var changed: URL { owner.appendingPathComponent("a") }
    private var other: URL { owner.appendingPathComponent("other") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: owner, withIntermediateDirectories: true)
        try Data([1]).write(to: changed)
        try Data([7]).write(to: other)
    }

    override func tearDownWithError() throws { try WorkspaceCopies().remove(base) }

    private func desk() throws -> DeskWorkspace {
        try DeskWorkspace(root: root) { [base] item in
            let destination = base.appendingPathComponent(Foundation.UUID().uuidString)
            try FileManager.default.moveItem(at: item, to: destination)
            return destination
        }
    }

    private func isReadOnly(_ file: URL) throws -> Bool {
        let path = file.path.replacingOccurrences(of: "/", with: "\\")
        let flags = path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        guard flags != INVALID_FILE_ATTRIBUTES else { throw CocoaError(.fileReadUnknown) }
        return flags & DWORD(FILE_ATTRIBUTE_READONLY) != 0
    }

    private func change(_ workspace: DeskWorkspace, to byte: UInt8) throws {
        try workspace.beginRound(topic: topic, agent: .codex, original: owner.path)
        let work = try workspace.workingFolder(topic: topic, agent: .codex, original: owner.path)
        try Data([byte]).write(to: work.appendingPathComponent("a"))
        XCTAssertEqual(try workspace.apply(topic: topic, original: owner.path).map(\.path), ["a"])
        XCTAssertEqual(try Data(contentsOf: changed), Data([byte]))
    }

    func testReadOnlySiblingSurvivesThreeTurnsAndCleanupWithoutUnlockingTheOriginal() throws {
        try WindowsFileFixture.setAttributes(other, readOnly: true, hidden: false)
        let workspace = try desk()
        for n: UInt8 in 2...4 {
            try change(workspace, to: n)
            XCTAssertTrue(try isReadOnly(other))
            XCTAssertTrue(try isReadOnly(workspace.roundDirectory(topic).appendingPathComponent("work/other")))
        }
        XCTAssertNil(try workspace.undoReportingCleanup(topic: topic, agent: .codex, original: owner.path))
        XCTAssertEqual(try Data(contentsOf: changed), Data([3]))
        XCTAssertTrue(try isReadOnly(other))
        XCTAssertEqual(try Data(contentsOf: other), Data([7]))
        XCTAssertFalse(try desk().canUndo(topic: topic))
        let rounds = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("rounds").path)
        XCTAssertEqual(rounds, [".id-" + workspace.roundDirectory(topic).lastPathComponent])
        let files = try FileManager.default.contentsOfDirectory(atPath: workspace.staging.stageDirectory(topic).path)
        XCTAssertFalse(files.contains { $0.hasPrefix("transaction-") })
    }

    func testChangedReadOnlyOriginalIsNeverUnlockedToApplyAnEdit() throws {
        try WindowsFileFixture.setAttributes(changed, readOnly: true, hidden: false)
        let workspace = try desk()
        try workspace.beginRound(topic: topic, agent: .codex, original: owner.path)
        let work = try workspace.workingFolder(topic: topic, agent: .codex, original: owner.path)
        let copy = work.appendingPathComponent("a")
        try WindowsFileFixture.setAttributes(copy, readOnly: false, hidden: false)
        try Data([2]).write(to: copy)
        XCTAssertThrowsError(try workspace.apply(topic: topic, original: owner.path))
        XCTAssertEqual(try Data(contentsOf: changed), Data([1]))
        XCTAssertTrue(try isReadOnly(changed))
        XCTAssertNil(workspace.recoveryJournal(topic: topic))
        try WindowsFileFixture.setAttributes(changed, readOnly: false, hidden: false)
        XCTAssertEqual(try workspace.apply(topic: topic, original: owner.path).map(\.path), ["a"])
        XCTAssertEqual(try Data(contentsOf: changed), Data([2]))
    }

    func testOpenSnapshotReportsRemainingPathAndCannotReplayAfterRelease() throws {
        let workspace = try desk()
        try change(workspace, to: 2)
        let snapshot = workspace.roundDirectory(topic).appendingPathComponent("work/other")
        let residual: URL
        do {
            let close = try WindowsFileFixture.denyDeletion(of: snapshot)
            defer { close() }
            residual = try XCTUnwrap(workspace.undoReportingCleanup(topic: topic, agent: .codex, original: owner.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: residual.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: residual.appendingPathComponent("work/other").path))
            XCTAssertFalse(workspace.canUndo(topic: topic))
        }
        XCTAssertEqual(try Data(contentsOf: changed), Data([1]))
        XCTAssertEqual(try Data(contentsOf: other), Data([7]))
        let next = try desk()
        XCTAssertFalse(next.canUndo(topic: topic))
        XCTAssertThrowsError(try next.undoReportingCleanup(topic: topic, agent: .codex, original: owner.path)) {
            guard case WorkspaceError.invalidPhase = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertTrue(try next.discard(topic: topic).remainingSnapshots.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: residual.path))
    }

    func testAnOpenOriginalRemainsARealUndoFailureUntilReleased() throws {
        let workspace = try desk()
        try change(workspace, to: 2)
        do {
            let close = try WindowsFileFixture.denyReading(of: changed)
            defer { close() }
            XCTAssertThrowsError(try workspace.undoReportingCleanup(topic: topic, agent: .codex, original: owner.path))
            XCTAssertTrue(workspace.canUndo(topic: topic))
        }
        XCTAssertEqual(try Data(contentsOf: changed), Data([2]))
        XCTAssertNil(try workspace.undoReportingCleanup(topic: topic, agent: .codex, original: owner.path))
        XCTAssertEqual(try Data(contentsOf: changed), Data([1]))
        XCTAssertFalse(workspace.canUndo(topic: topic))
    }
}
#endif
