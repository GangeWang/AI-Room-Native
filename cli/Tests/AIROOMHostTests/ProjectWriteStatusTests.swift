@testable import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import XCTest

/// One real project write, interrupted just after changing the first file. All
/// successful recovery and archive calls use this bench's reversible Recycle Bin.
@MainActor
final class ProjectWriteFixture {
    let bench: ProjectBench
    let id = ProjectStates.siteID
    let stage: URL, journal: URL, snapshot: URL, original: URL
    private let fm = FileManager.default
    var rejectJournal = false
    private(set) var retired = [URL]()

    lazy var coordinator = ProjectFlowCoordinator(state: bench.host.state, services: ProjectFlowServices(
        runner: bench.runner, workspace: bench.root, quotaWaits: bench.host.projectSession.quotaWaits,
        activity: bench.host.activity, moveToTrash: { [unowned self] item in
            if rejectJournal && item.lastPathComponent == "write-back.json" { throw CocoaError(.fileWriteNoPermission) }
            let target = bench.root.appendingPathComponent(UUID().uuidString)
            try fm.moveItem(at: item, to: target)
            retired.append(target)
        }))

    init() async throws {
        let bench = try await ProjectAcceptanceTests.waitingForTheOwner()
        self.bench = bench
        let round = try XCTUnwrap(bench.host.archive.projectFlows[0].activeRound?.id)
        let stage = bench.data.appendingPathComponent("flows/\(id)/rounds/\(round)", isDirectory: true)
        self.stage = stage
        journal = stage.appendingPathComponent("write-back.json")
        original = bench.site.appendingPathComponent("index.html")
        let tx = DeskRecovery(folder: bench.site, journal: journal, targets: [.written: stage.appendingPathComponent("written")])
        let edit = WorkspaceDirectory.Edit(path: "index.html", before: original, after: stage.appendingPathComponent("work/index.html"))
        let record = try tx.prepare([edit], preservePermissions: true, project: ProjectWriteIdentity(bench.site, round: round)) { _, dir in
            let receipt = dir.appendingPathComponent("receipt")
            try FileManager.default.createDirectory(at: receipt, withIntermediateDirectories: false)
            return [.written: receipt]
        }
        snapshot = tx.transactionFolder(record.id).appendingPathComponent("before-0")
        try Data("<h1>暖色</h1>".utf8).write(to: original)
    }

    /// Keep a real write's evidence at the point where all files reached disk
    /// but the new receipt has not been installed. No production trash is used.
    func interruptBeforeReceipt(replacement: Bool) throws {
        try coordinator.recoverWrite(notice)
        retired.removeAll()
        let round = try XCTUnwrap(bench.host.archive.projectFlows.first?.activeRound?.id)
        let staging = try WorkspaceStaging(storage: stage.deletingLastPathComponent())
        let written = stage.appendingPathComponent("written")
        if replacement {
            try staging.writeBack(id: round, original: bench.site, remembers: true)
            try Data("second version".utf8).write(to: staging.workingDirectory(round).appendingPathComponent("index.html"))
        }

        // Save the immutable inputs before the normal cleanup. Putting them
        // back avoids relying on a particular OS's file removal API.
        let saved = bench.root.appendingPathComponent("saved-transaction")
        let note = bench.root.appendingPathComponent("saved-journal")
        try staging.writeBack(id: round, original: bench.site, remembers: true) {
            try fm.copyItem(at: journal, to: note)
            let record = try JSONDecoder().decode(DeskRecovery.Record.self, from: Data(contentsOf: note))
            // Only the frozen inputs are part of this crash point. A file
            // pending deletion can still be held open by the writer here.
            let transaction = stage.appendingPathComponent("transaction-\(record.id.uuidString)")
            try fm.createDirectory(at: saved, withIntermediateDirectories: false)
            for name in try XCTUnwrap(record.digests).keys {
                try fm.copyItem(at: transaction.appendingPathComponent(name), to: saved.appendingPathComponent(name))
            }
        }
        let record = try JSONDecoder().decode(DeskRecovery.Record.self, from: Data(contentsOf: note))
        try fm.moveItem(at: written, to: bench.root.appendingPathComponent("unused-receipt"))
        if replacement { try fm.copyItem(at: saved.appendingPathComponent("written-before"), to: written) }
        try fm.moveItem(at: saved, to: stage.appendingPathComponent("transaction-\(record.id.uuidString)"))
        try fm.moveItem(at: note, to: journal)
    }

    var text: String { get throws { try String(contentsOf: original, encoding: .utf8) } }
    var notice: ProjectWriteNotice { get throws { try XCTUnwrap(coordinator.pendingWrite(id)) } }
    func close() { bench.close() }
}

@MainActor
final class ProjectWriteStatusTests: XCTestCase {
    func testOnlyVerifiedRolledBackProjectReportsCleanupOnly() async throws {
        let fixture = try await ProjectWriteFixture()
        defer { fixture.close() }
        let first = try fixture.notice
        XCTAssertTrue(first.canRecover)
        XCTAssertFalse(first.cleanupOnly)
        XCTAssertEqual(first.paths, ["index.html"])
        fixture.rejectJournal = true
        XCTAssertThrowsError(try fixture.coordinator.recoverWrite(first))
        XCTAssertEqual(try fixture.text, "<h1>舊</h1>")
        let remaining = try fixture.notice
        XCTAssertNotEqual(remaining, first)
        XCTAssertTrue(remaining.canRecover)
        XCTAssertTrue(remaining.cleanupOnly)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.snapshot.path))
        try Data("user edit".utf8).write(to: fixture.original)
        fixture.rejectJournal = false
        try fixture.coordinator.recoverWrite(remaining)
        XCTAssertEqual(try fixture.text, "user edit")
        XCTAssertNil(fixture.coordinator.pendingWrite(fixture.id))
    }

    func testUnverifiedAndUnreadableRecordsCannotClaimCleanupOnly() async throws {
        let fixture = try await ProjectWriteFixture()
        defer { fixture.close() }
        try Data(#"{"rolledBack":true}"#.utf8).write(to: fixture.journal)
        let legacy = try fixture.notice
        XCTAssertFalse(legacy.cleanupOnly)
        XCTAssertFalse(legacy.canRecover)
        XCTAssertTrue(legacy.canFinishManually)
        let rounds = fixture.stage.deletingLastPathComponent()
        try FileManager.default.moveItem(at: rounds, to: fixture.bench.root.appendingPathComponent("held"))
        try Data().write(to: URL(fileURLWithPath: rounds.path, isDirectory: false))
        let scanFailure = try fixture.notice
        XCTAssertFalse(scanFailure.cleanupOnly)
        XCTAssertFalse(scanFailure.canRecover)
        XCTAssertFalse(scanFailure.canFinishManually)
        XCTAssertEqual(scanFailure.journal.lastPathComponent, "rounds")
        XCTAssertTrue(fixture.retired.isEmpty)
    }
}
