import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

#if os(Windows)
private let receiptName = "retained"
#else
private let receiptName = "undone.json"
#endif

final class DeskUndoCleanupTests: XCTestCase {
    private let topic = UUID()
    private let manager = UndoCleanupFiles()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("undo-\(UUID())", isDirectory: true)
    private var round: URL { WorkspacePaths.folder(root.appendingPathComponent("rounds", isDirectory: true), topic) }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func prepared() throws -> (DeskWorkspace, URL) {
        let desk = try DeskWorkspace(root: root, copies: WorkspaceCopies(manager: manager)) { _ in
            throw CocoaError(.fileWriteNoPermission)
        }
        let file = try desk.personalFolder(.codex).appendingPathComponent("a")
        try Data([1]).write(to: file)
        try desk.beginRound(topic: topic, agent: .codex, original: "")
        try Data([2]).write(to: file)
        try desk.finishRound(topic: topic, agent: .codex, original: "")
        return (desk, file)
    }

    private func restart() throws -> DeskWorkspace {
        try DeskWorkspace(root: root) { [root] item in
            let bin = root.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: item, to: bin)
            return bin
        }
    }

    func testRetirementFailureCannotReplayAfterRestartAndDoesNotBlockNextTurn() throws {
        let (desk, file) = try prepared()
        manager.refuseRetirement = true
        let remaining = try desk.undoReportingCleanup(topic: topic, agent: .codex, original: "")
        XCTAssertEqual(remaining?.path, round.path)
        XCTAssertTrue(manager.fileExists(atPath: round.appendingPathComponent(receiptName).path))
        XCTAssertNil(desk.recoveryJournal(topic: topic))
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
        XCTAssertFalse(desk.canUndo(topic: topic))
        let next = try restart()
        XCTAssertFalse(next.canUndo(topic: topic))
        XCTAssertThrowsError(try next.undoReportingCleanup(topic: topic, agent: .codex, original: "")) {
            guard case WorkspaceError.invalidPhase = $0 else { return XCTFail("\($0)") }
        }
        try next.beginRound(topic: topic, agent: .codex, original: "")
        try Data([3]).write(to: file)
        try next.finishRound(topic: topic, agent: .codex, original: "")
        XCTAssertTrue(next.canUndo(topic: topic))
        XCTAssertNil(try next.undoReportingCleanup(topic: topic, agent: .codex, original: ""))
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
        XCTAssertFalse(next.canUndo(topic: topic))
    }

    func testIncompleteRetiredRoundIsNotAnInterruptedPersonalTurn() throws {
        let (desk, _) = try prepared()
        manager.refuseRetirement = true
        XCTAssertNotNil(try desk.undoReportingCleanup(topic: topic, agent: .codex, original: ""))
        try FileManager.default.removeItem(at: round.appendingPathComponent("personal-after"))
        let next = try restart()
        try next.recoverInterruptedRound(topic: topic, agent: .codex, original: "")
        XCTAssertFalse(manager.fileExists(atPath: round.appendingPathComponent("interrupted-personal").path))
        XCTAssertFalse(manager.fileExists(atPath: round.appendingPathComponent("personal-after").path))
        XCTAssertFalse(next.canUndo(topic: topic))
    }

    func testUncommittedReceiptKeepsJournalAndCanRecoverBeforeUndoingAgain() throws {
        let (desk, file) = try prepared()
        manager.refuseReceipt = true
        XCTAssertThrowsError(try desk.undoReportingCleanup(topic: topic, agent: .codex, original: "")) {
            guard case WorkspaceError.recoveryRequired = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(desk.recoveryJournal(topic: topic)?.lastPathComponent, "undo.json")
        XCTAssertFalse(desk.canUndo(topic: topic))
        let next = try restart()
        _ = try next.recover(topic: topic, agent: .codex, original: "")
        XCTAssertNil(next.recoveryJournal(topic: topic))
        XCTAssertEqual(try Data(contentsOf: file), Data([2]))
        XCTAssertTrue(next.canUndo(topic: topic))
        XCTAssertNil(try next.undoReportingCleanup(topic: topic, agent: .codex, original: ""))
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
    }

    #if !os(Windows)
    func testPartialDeletionReportsOnlyRetiredPathAndDiscardCanRetry() throws {
        let (desk, file) = try prepared()
        manager.failAfterReceiptRemoval = true
        let residual = try XCTUnwrap(desk.undoReportingCleanup(topic: topic, agent: .codex, original: ""))
        XCTAssertTrue(residual.lastPathComponent.hasPrefix("retained-\(topic)-"))
        XCTAssertFalse(manager.fileExists(atPath: round.path))
        XCTAssertFalse(manager.fileExists(atPath: residual.appendingPathComponent("undone.json").path))
        XCTAssertTrue(manager.fileExists(atPath: residual.appendingPathComponent("work/a").path))
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
        let next = try restart()
        XCTAssertFalse(next.canUndo(topic: topic))
        let retry = try next.discard(topic: topic)
        XCTAssertTrue(retry.remainingSnapshots.isEmpty)
        XCTAssertEqual(retry.trashedSnapshots.count, 1)
        XCTAssertFalse(manager.fileExists(atPath: residual.path))
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
    }

    func testFailedDiscardOfConsumedRoundCannotResurrectUndo() throws {
        let (desk, file) = try prepared()
        manager.refuseRetirement = true
        XCTAssertNotNil(try desk.undoReportingCleanup(topic: topic, agent: .codex, original: ""))
        manager.refuseRetirement = false
        manager.failAfterReceiptRemoval = true
        XCTAssertThrowsError(try desk.discard(topic: topic))
        XCTAssertFalse(manager.fileExists(atPath: round.path))
        XCTAssertFalse(try restart().canUndo(topic: topic))
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
    }
    #endif
}

private final class UndoCleanupFiles: FileManager {
    var refuseRetirement = false
    var refuseReceipt = false
    var failAfterReceiptRemoval = false

    override func moveItem(at source: URL, to destination: URL) throws {
        if (refuseRetirement && (destination.lastPathComponent.hasPrefix("retained-") || destination.lastPathComponent.hasPrefix("keep-")))
            || (refuseReceipt && destination.lastPathComponent == receiptName) {
            throw CocoaError(.fileWriteNoPermission)
        }
        try super.moveItem(at: source, to: destination)
    }

    override func removeItem(at url: URL) throws {
        let receipt = url.appendingPathComponent("undone.json")
        if failAfterReceiptRemoval, fileExists(atPath: receipt.path) {
            try super.removeItem(at: receipt)
            throw CocoaError(.fileWriteNoPermission)
        }
        try super.removeItem(at: url)
    }
}
