@testable import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

/// A project awaiting acceptance, including its real persistent store and an isolated, reversible trash.
@MainActor
final class ProjectWriteRecoveryTests: ProjectFlowBenchCase {
    private struct Attempt {
        let b: Bench
        let stage: URL
        let journal: URL
        let store: LocalStateStore
        let host: ArchiveState
        let flows: ProjectFlowCoordinator
    }

    private let fm = FileManager.default
    private var rejectJournal = false
    private var moves: [URL] = []

    private func restart(_ store: LocalStateStore, _ b: Bench) throws -> Attempt {
        let host = ArchiveState(persistence: store, runner: FakeCLIRunner([:]))
        host.acceptLoadedState(try store.load())
        let stage = try roundCopy(b)
        let services = ProjectFlowServices(
            runner: b.runner, workspace: root, quotaWaits: RecordingQuotaWaits(), activity: activity,
            report: { [unowned self] in reports.append($0) }, moveToTrash: { [unowned self] url in
                if rejectJournal && url.lastPathComponent == "write-back.json" { throw CocoaError(.fileWriteNoPermission) }
                let target = root.appendingPathComponent(UUID().uuidString)
                try fm.moveItem(at: url, to: target)
                moves.append(target)
            })
        return Attempt(b: b, stage: stage, journal: stage.appendingPathComponent("write-back.json"),
                       store: store, host: host, flows: ProjectFlowCoordinator(state: host, services: services))
    }

    private func interruptCleanup(_ writer: WorkspaceStaging, round: UUID, source: URL) throws {
        #if os(Windows)
        // WindowsTree.remove uses native deletion, not the FileManager test double.
        // Hold the actual journal only from commit until the attempted cleanup.
        let journal = writer.stageDirectory(round).appendingPathComponent("write-back.json")
        var release: (() -> Void)?
        defer { release?() }
        try writer.writeBack(id: round, original: source, remembers: true) {
            release = try WindowsFileFixture.denyDeletion(of: journal)
        }
        #else
        try writer.writeBack(id: round, original: source, remembers: true)
        #endif
    }

    /// Leave a real journal by failing its final removal. Reconstruct the earlier interruption point
    /// by restoring just the second destination and the receipt from the transaction's frozen inputs.
    private func interrupted(partial: Bool = false, pending: Bool = false, prior: Bool = false,
                             beforeWrite: (URL) throws -> Void = { _ in }) async throws -> Attempt {
        let b = try await atAcceptance { work in
            try Data("A1".utf8).write(to: work.appendingPathComponent("kept/keep.txt"))
            try Data("B1".utf8).write(to: work.appendingPathComponent("sample.txt"))
        }
        let store = try XCTUnwrap(b.state.persistence)
        let stage = try roundCopy(b), round = try XCTUnwrap(b.flow.activeRound)
        let source = b.source, folder = stage.deletingLastPathComponent()
        if prior {
            let staging = try ProjectWorkspace(root: store.root, flowID: b.id).rounds
            try staging.writeBack(id: round.id, original: source, remembers: true)
            try fm.copyItem(at: stage.appendingPathComponent("written"), to: root.appendingPathComponent("prior"))
            try write("A2", to: staging.workingDirectory(round.id).appendingPathComponent("kept/keep.txt"))
            try write("B2", to: staging.workingDirectory(round.id).appendingPathComponent("sample.txt"))
        }
        if pending {
            b.state.archive.projectFlows[0].plan?.tasks.append(
                FlowTask(key: "later", roundKey: round.key, title: "Later", member: .codex, goal: "Finish"))
            b.state.archive.projectFlows[0].paused = true
        }
        try store.save(b.state.archive)
        let failure = HalfwayRemoval()
        failure.fails = true
        let writer = try WorkspaceStaging(storage: folder, copies: WorkspaceCopies(manager: failure), shortNames: true)
        let journal = stage.appendingPathComponent("write-back.json")
        try beforeWrite(source)
        XCTAssertThrowsError(try interruptCleanup(writer, round: round.id, source: source)) { error in
            guard case WorkspaceError.recoveryRequired(let path) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(path, journal.path)
        }
        XCTAssertEqual(b.text("kept/keep.txt"), prior ? "A2" : "A1")
        XCTAssertEqual(b.text("sample.txt"), prior ? "B2" : "B1")
        if partial {
            let record = try JSONDecoder().decode(DeskRecovery.Record.self, from: Data(contentsOf: journal))
            XCTAssertEqual(record.edits.map(\.path), ["kept/keep.txt", "sample.txt"])
            let tx = stage.appendingPathComponent("transaction-\(record.id.uuidString)")
            let second = WorkspaceDirectory.Edit(path: "sample.txt", before: tx.appendingPathComponent("after-1"),
                                                after: tx.appendingPathComponent("before-1"), checkPermissions: true)
            try WorkspaceDirectory(source).recover([second])
            let written = stage.appendingPathComponent("written")
            try fm.moveItem(at: written, to: root.appendingPathComponent("held"))
            if prior { try fm.copyItem(at: tx.appendingPathComponent("written-before"), to: written) }
        }
        return try restart(store, b)
    }

    /// Interrupt an update after all project files reached disk but while the receipt still says A1/B1.
    private func staleReceipt() async throws -> Attempt {
        let a = try await interrupted(prior: true)
        let written = a.stage.appendingPathComponent("written")
        try fm.moveItem(at: written, to: root.appendingPathComponent("held"))
        try fm.copyItem(at: root.appendingPathComponent("prior"), to: written)
        return a
    }

    func testManualFinishOfCompleteWriteAllowsReviewedRevisionAfterRestart() async throws {
        let a = try await staleReceipt()
        let notice = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertTrue(notice.canRecordCompletedWrite)
        try a.flows.finishManualWrite(notice)
        XCTAssertNil(a.flows.pendingWrite(a.b.id))
        XCTAssertEqual(a.b.text("kept/keep.txt"), "A2")
        XCTAssertEqual(a.b.text("sample.txt"), "B2")
        let b = try restart(a.store, a.b)
        let ws = try ProjectWorkspace(root: b.store.root, flowID: b.b.id)
        let round = try XCTUnwrap(b.b.flow.activeRound)
        let changes = try ws.rounds.changes(id: round.id)
        XCTAssertTrue(try ws.reopenRound(round.id, original: b.b.source.path, reported: changes))
        try write("A3", to: ws.rounds.workingDirectory(round.id).appendingPathComponent("kept/keep.txt"))
        try ws.acceptRound(round.id, original: b.b.source.path, reported: changes)
        XCTAssertEqual(b.b.text("kept/keep.txt"), "A3")
        XCTAssertEqual(b.b.text("sample.txt"), "B2")
    }

    private func assertRevisionConflicts(_ a: Attempt, original: String, line: UInt = #line) throws {
        let ws = try ProjectWorkspace(root: a.store.root, flowID: a.b.id)
        let id = try XCTUnwrap(a.b.flow.activeRound?.id)
        let changes = try ws.rounds.changes(id: id)
        XCTAssertTrue(try ws.reopenRound(id, original: a.b.source.path, reported: changes), line: line)
        let work = ws.rounds.workingDirectory(id).appendingPathComponent("kept/keep.txt")
        try write("A3", to: work)
        XCTAssertThrowsError(try ws.acceptRound(id, original: a.b.source.path, reported: changes), line: line) { error in
            guard case WorkspaceError.conflict(let paths) = error else { return XCTFail("\(error)", line: line) }
            XCTAssertTrue(paths.contains("kept/keep.txt"), line: line)
        }
        XCTAssertEqual(a.b.text("kept/keep.txt"), original, line: line)
        XCTAssertEqual(try String(contentsOf: work, encoding: .utf8), "A3", line: line)
    }

    /// Recreate the point after the initial file writes but before installing the first receipt.
    private func firstWriteWithoutReceipt() async throws -> Attempt {
        let a = try await interrupted()
        try fm.moveItem(at: a.stage.appendingPathComponent("written"), to: root.appendingPathComponent("held"))
        return a
    }

    private func confirmFirstWriteAndRevise(_ a: Attempt, line: UInt = #line) throws {
        let notice = try XCTUnwrap(a.flows.pendingWrite(a.b.id), line: line)
        XCTAssertFalse(notice.canRecover, line: line)
        XCTAssertEqual(notice.manualAction, .compareFirstWrite, line: line)
        XCTAssertEqual(notice.paths.sorted(), ["kept/keep.txt", "sample.txt"], line: line)
        try a.flows.finishManualWrite(notice)
        XCTAssertNil(a.flows.pendingWrite(a.b.id), line: line)
        XCTAssertEqual(a.b.text("kept/keep.txt"), "A1", line: line)
        XCTAssertFalse(exists(a.stage.appendingPathComponent("unverified-write")), line: line)
        let next = try restart(a.store, a.b)
        let ws = try ProjectWorkspace(root: next.store.root, flowID: next.b.id)
        let round = try XCTUnwrap(next.b.flow.activeRound, line: line)
        XCTAssertTrue(try ws.reopenRound(round.id, original: next.b.source.path, reported: round.changes), line: line)
        let work = ws.rounds.workingDirectory(round.id).appendingPathComponent("kept/keep.txt")
        try write("A3", to: work)
        try ws.acceptRound(round.id, original: next.b.source.path, reported: round.changes)
        XCTAssertEqual(a.b.text("kept/keep.txt"), "A3", line: line)
        XCTAssertEqual(a.b.text("sample.txt"), "B1", line: line)
    }

    func testFirstCompleteWriteAllowsARevisionAfterManualCleanup() async throws {
        let a = try await firstWriteWithoutReceipt()
        try write("damaged", to: folder(a).appendingPathComponent("before-0"))
        try confirmFirstWriteAndRevise(a)
    }

    func testFirstManualWriteSurvivesReturnAndAcceptanceThroughTheCoordinator() async throws {
        let a = try await firstWriteWithoutReceipt()
        try write("damaged", to: folder(a).appendingPathComponent("before-0"))
        let id = a.b.id
        try a.flows.finishManualWrite(XCTUnwrap(a.flows.pendingWrite(id)))
        let next = try restart(a.store, a.b)
        next.b.runner.script = { request in
            if request.access == .stagedWrite {
                let work = URL(fileURLWithPath: request.settings.workspacePath)
                let path = work.appendingPathComponent("kept/keep.txt")
                XCTAssertEqual(try String(contentsOf: path, encoding: .utf8), "A1")
                try Data("A3".utf8).write(to: path)
            }
            return "Reviewed"
        }
        XCTAssertTrue(next.flows.returnRound(id, opinion: "Revise keep.txt"))
        try await waitUntil { !running && next.host.archive.projectFlows[0].step == .acceptance }
        XCTAssertEqual(a.b.text("kept/keep.txt"), "A1")
        next.flows.acceptRound(id)
        try await waitUntil { !running }
        XCTAssertEqual(next.host.archive.projectFlows[0].step, .completed)
        XCTAssertEqual(try next.store.load().projectFlows.first?.step, .completed)
        XCTAssertEqual(a.b.text("kept/keep.txt"), "A3")
        XCTAssertEqual(a.b.text("sample.txt"), "B1")
    }

    func testFirstWriteCanBeComparedAfterCopyingTheFolderBack() async throws {
        let a = try await firstWriteWithoutReceipt()
        let saved = root.appendingPathComponent("old-project")
        try fm.moveItem(at: a.b.source, to: saved)
        try fm.copyItem(at: saved, to: a.b.source)
        try confirmFirstWriteAndRevise(a)
        XCTAssertEqual(try String(contentsOf: saved.appendingPathComponent("kept/keep.txt"), encoding: .utf8), "A1")
    }

    func testFirstWriteWithMissingSnapshotsCanUseTheRecordedOutputsAfterAnArchiveRetry() async throws {
        let a = try await firstWriteWithoutReceipt()
        rejectJournal = true
        XCTAssertThrowsError(try a.flows.finishManualWrite(XCTUnwrap(a.flows.pendingWrite(a.b.id))))
        XCTAssertFalse(exists(try folder(a)))
        XCTAssertTrue(exists(a.journal))
        rejectJournal = false
        try confirmFirstWriteAndRevise(a)
    }

    func testManualFirstWriteDoesNotAdoptAnOwnersLaterEdit() async throws {
        let a = try await firstWriteWithoutReceipt()
        try write("damaged", to: folder(a).appendingPathComponent("before-0"))
        try a.flows.finishManualWrite(XCTUnwrap(a.flows.pendingWrite(a.b.id)))
        try write("Owner", to: a.b.source.appendingPathComponent("kept/keep.txt"))
        try assertRevisionConflicts(a, original: "Owner")
    }

    func testFirstWriteRechecksBothCopiesAgainstTheJournalAtConfirmation() async throws {
        let a = try await firstWriteWithoutReceipt()
        try write("damaged", to: folder(a).appendingPathComponent("before-0"))
        let shown = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertEqual(shown.manualAction, .compareFirstWrite)
        try write("Owner", to: a.b.source.appendingPathComponent("kept/keep.txt"))
        XCTAssertThrowsError(try a.flows.finishManualWrite(shown))
        try write("Owner", to: a.stage.appendingPathComponent("work/kept/keep.txt"))
        XCTAssertThrowsError(try a.flows.finishManualWrite(shown))
        XCTAssertTrue(moves.isEmpty)
        let changed = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertEqual(changed.manualAction, .archiveOnly)
        try a.flows.finishManualWrite(changed)
        try assertRevisionConflicts(a, original: "Owner")
    }

    #if !os(Windows)
    func testFirstWriteRecognizesPermissionsInheritedAtAcceptance() async throws {
        let a = try await interrupted { source in
            let path = source.appendingPathComponent("kept/keep.txt").path
            let mode = try XCTUnwrap(self.fm.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
            try self.fm.setAttributes([.posixPermissions: mode ^ 0o100], ofItemAtPath: path)
        }
        try fm.moveItem(at: a.stage.appendingPathComponent("written"), to: root.appendingPathComponent("held"))
        try write("damaged", to: folder(a).appendingPathComponent("before-0"))
        let path = a.b.source.appendingPathComponent("kept/keep.txt").path
        let mode = try XCTUnwrap(fm.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
        let copy = a.stage.appendingPathComponent("work/kept/keep.txt")
        XCTAssertNotEqual(try fm.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int, mode)
        try confirmFirstWriteAndRevise(a)
        XCTAssertEqual(try fm.attributesOfItem(atPath: path)[.posixPermissions] as? Int, mode)
    }

    /// A round trip through exFAT can change a regular file to mode 0700 without changing its contents.
    func testFirstWriteKeepsPermissionsChangedByARestore() async throws {
        let a = try await firstWriteWithoutReceipt()
        let saved = root.appendingPathComponent("old-project")
        try fm.moveItem(at: a.b.source, to: saved)
        try fm.copyItem(at: saved, to: a.b.source)
        let path = a.b.source.appendingPathComponent("kept/keep.txt").path
        let before = try XCTUnwrap(fm.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
        XCTAssertNotEqual(before, 0o700)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        try confirmFirstWriteAndRevise(a)
        XCTAssertEqual(try fm.attributesOfItem(atPath: path)[.posixPermissions] as? Int, 0o700)
    }

    func testPermissionChangeStillBlocksReceiptReplacementAndAutomaticRecovery() async throws {
        let a = try await staleReceipt()
        let shown = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertTrue(shown.canRecordCompletedWrite)
        let path = a.b.source.appendingPathComponent("kept/keep.txt").path
        let mode = try XCTUnwrap(fm.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
        try fm.setAttributes([.posixPermissions: mode ^ 0o100], ofItemAtPath: path)
        let changed = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertEqual(changed.manualAction, .archiveOnly)
        XCTAssertThrowsError(try a.flows.finishManualWrite(shown))
        XCTAssertThrowsError(try a.flows.recoverWrite(changed)) { error in
            guard case WorkspaceError.conflict(["kept/keep.txt"]) = error else { return XCTFail("\(error)") }
        }
        XCTAssertTrue(moves.isEmpty && exists(a.journal))
        XCTAssertEqual(a.b.text("kept/keep.txt"), "A2")
        XCTAssertEqual(a.b.text("sample.txt"), "B2")
        XCTAssertEqual(try fm.attributesOfItem(atPath: path)[.posixPermissions] as? Int, mode ^ 0o100)
    }
    #endif

    func testPartialFirstWriteCannotBeRecognizedFromALaterCoincidence() async throws {
        let a = try await interrupted(partial: true)
        let notice = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertEqual(notice.manualAction, .archiveOnly)
        try a.flows.finishManualWrite(notice)
        // Matching the missing file later does not prove that this transaction wrote both.
        try write("B1", to: a.b.source.appendingPathComponent("sample.txt"))
        try assertRevisionConflicts(a, original: "A1")
    }

    func testUndecodableJournalCanOnlyBeArchivedEvenWithTwoMatchingCopies() async throws {
        let a = try await firstWriteWithoutReceipt()
        try write("{", to: a.journal)
        let notice = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertTrue(notice.canFinishManually)
        XCTAssertFalse(notice.canRecover)
        XCTAssertEqual(notice.manualAction, .archiveOnly)
        try a.flows.finishManualWrite(notice)
        XCTAssertFalse(exists(a.journal))
        XCTAssertEqual(moves.count, 1)
        try assertRevisionConflicts(try restart(a.store, a.b), original: "A1")
    }

    func testMissingReceiptsAndAContradictoryJournalCannotClaimAFirstWrite() async throws {
        let a = try await staleReceipt()
        let tx = try folder(a)
        try fm.moveItem(at: a.stage.appendingPathComponent("written"), to: root.appendingPathComponent("missing"))
        try fm.moveItem(at: tx.appendingPathComponent("written-displaced"), to: root.appendingPathComponent("moved"))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: a.journal)) as? [String: Any])
        json["snapshots"] = [["target": "written", "before": false]]
        try JSONSerialization.data(withJSONObject: json).write(to: a.journal)
        let notice = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertFalse(notice.canRecover)
        XCTAssertEqual(notice.manualAction, .archiveOnly)
        try a.flows.finishManualWrite(notice)
        try assertRevisionConflicts(a, original: "A2")
    }

    func testFirstWriteCannotClaimAnUnreviewedOrChangedList() async throws {
        let a = try await firstWriteWithoutReceipt()
        try write("damaged", to: folder(a).appendingPathComponent("before-0"))
        let seen = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        let previous = a.host.archive.projectFlows[0]
        a.host.archive.projectFlows[0].step = .executing
        XCTAssertEqual(a.flows.pendingWrite(a.b.id)?.manualAction, .archiveOnly)
        a.host.archive.projectFlows[0] = previous
        a.host.archive.projectFlows[0].plan?.rounds[0].changes.removeLast()
        XCTAssertThrowsError(try a.flows.finishManualWrite(seen))
        XCTAssertEqual(a.flows.pendingWrite(a.b.id)?.manualAction, .archiveOnly)
        a.host.archive.projectFlows[0] = previous
        try write("not in report", to: a.stage.appendingPathComponent("work/unreported.txt"))
        XCTAssertEqual(a.flows.pendingWrite(a.b.id)?.manualAction, .archiveOnly)
        XCTAssertThrowsError(try a.flows.finishManualWrite(seen))
        XCTAssertTrue(exists(a.journal))
        XCTAssertTrue(moves.isEmpty)
    }

    func testFirstWriteRequiresConsistentMetadataAndNoPreviousDecision() async throws {
        let a = try await firstWriteWithoutReceipt()
        let data = try Data(contentsOf: a.journal)
        let seen = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertEqual(seen.manualAction, .compareFirstWrite)
        func refuse(_ edit: (inout [String: Any]) -> Void, line: UInt = #line) throws {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            edit(&json)
            try JSONSerialization.data(withJSONObject: json).write(to: a.journal)
            XCTAssertEqual(a.flows.pendingWrite(a.b.id)?.manualAction, .archiveOnly, line: line)
        }
        try refuse { $0["destination"] = "different" }
        try refuse { $0["rolledBack"] = true }
        try refuse { $0["digests"] = nil }
        try refuse { $0["snapshots"] = [] }
        try refuse { $0["edits"] = [["path": "elsewhere", "before": true, "after": true],
                                    ["path": "sample.txt", "before": true, "after": true]] }
        try data.write(to: a.journal)
        XCTAssertEqual(a.flows.pendingWrite(a.b.id)?.manualAction, .compareFirstWrite)
        try write("manual", to: a.stage.appendingPathComponent("unverified-write"))
        XCTAssertEqual(a.flows.pendingWrite(a.b.id)?.manualAction, .archiveOnly)
        XCTAssertThrowsError(try a.flows.finishManualWrite(seen))
        XCTAssertTrue(exists(a.journal) && moves.isEmpty)
    }

    func testPartialManualConfirmationCleansOnlyTheRegisteredPreparation() async throws {
        try checkManualPreparation(try await interrupted(partial: true, prior: true), action: .archiveOnly)
    }

    func testUpdatedReceiptCleansOnlyTheRegisteredPreparation() async throws {
        try checkManualPreparation(try await staleReceipt(), action: .updateReceipt)
    }

    func testFirstWriteComparisonCleansOnlyTheRegisteredPreparation() async throws {
        try checkManualPreparation(try await firstWriteWithoutReceipt(), action: .compareFirstWrite)
    }

    private func retainedReservation(_ a: Attempt, manual: Bool) throws {
        let record = try JSONDecoder().decode(DeskRecovery.Record.self, from: Data(contentsOf: a.journal))
        let tx = a.stage.appendingPathComponent("transaction-\(record.id)")
        let prep = try WorkspacePreparation(directory: tx, transaction: record.id, destinations: ["after-1": "sample.txt"])
        let token = UUID(), file = a.b.source.appendingPathComponent(".airoom-\(token)")
        try prep.reserve(token, path: "sample.txt", source: tx.appendingPathComponent("after-1"))
        try Data().write(to: file, options: .withoutOverwriting)
        let notice = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        if rejectJournal { XCTAssertThrowsError(try a.flows.recoverWrite(notice)) }
        else if manual { try a.flows.finishManualWrite(notice) }
        else { try a.flows.recoverWrite(notice) }
        XCTAssertEqual(a.flows.pendingWrite(a.b.id) != nil, rejectJournal)
        XCTAssertEqual(try Data(contentsOf: file), Data())
        guard case .retainedPreparations(let kept)? = reports.last ?? nil else { return XCTFail("Missing retained path") }
        XCTAssertEqual(kept.map(\.path), [file.path])
    }

    func testCleanupFailureStillReportsReservation() async throws {
        let a = try await interrupted()
        rejectJournal = true
        try retainedReservation(a, manual: false)
    }
    func testRecoveryReportsReservation() async throws { try retainedReservation(try await interrupted(), manual: false) }
    func testManualReceiptReportsReservation() async throws { try retainedReservation(try await staleReceipt(), manual: true) }
    func testManualFirstWriteReportsReservation() async throws { try retainedReservation(try await firstWriteWithoutReceipt(), manual: true) }

    private func checkManualPreparation(_ attempt: Attempt, action: ProjectWriteNotice.ManualAction) throws {
        let record = try JSONDecoder().decode(DeskRecovery.Record.self, from: Data(contentsOf: attempt.journal))
        let transaction = attempt.stage.appendingPathComponent("transaction-\(record.id)")
        let prep = try WorkspacePreparation(directory: transaction, transaction: record.id, destinations: ["after-1": "sample.txt"])
        let token = UUID()
        let owned = attempt.b.source.appendingPathComponent(".airoom-\(token)")
        let other = attempt.b.source.appendingPathComponent(".airoom-\(UUID())")
        let data = Data("B".utf8)
        try data.write(to: other)
        try prep.reserve(token, path: "sample.txt", source: transaction.appendingPathComponent("after-1"))
        try data.write(to: owned)
        try prep.record(token, file: XCTUnwrap(TransactionFiles().entry(at: owned)))
        let notice = try XCTUnwrap(attempt.flows.pendingWrite(attempt.b.id))
        XCTAssertTrue(notice.canRecover)
        XCTAssertEqual(notice.manualAction, action)
        try attempt.flows.finishManualWrite(notice)
        XCTAssertFalse(exists(owned))
        XCTAssertEqual(try Data(contentsOf: other), data)
        XCTAssertEqual(attempt.b.text("sample.txt"), action == .updateReceipt ? "B2" : "B1")
    }

    func testPartialManualFinishCannotClaimTheFileThatDidReachDisk() async throws {
        let a = try await interrupted(partial: true, prior: true)
        let notice = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertTrue(notice.canRecover)
        XCTAssertFalse(notice.canRecordCompletedWrite)
        try a.flows.finishManualWrite(notice)
        try assertRevisionConflicts(a, original: "A2")
        XCTAssertEqual(a.b.text("sample.txt"), "B1")
    }

    func testChangedOriginalInvalidatesConfirmationAndManualCleanupCannotAdoptIt() async throws {
        let a = try await staleReceipt()
        let seen = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertTrue(seen.canRecordCompletedWrite)
        try write("Owner", to: a.b.source.appendingPathComponent("kept/keep.txt"))
        XCTAssertThrowsError(try a.flows.finishManualWrite(seen))
        XCTAssertTrue(exists(a.journal))
        XCTAssertTrue(moves.isEmpty)
        let latest = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertFalse(latest.canRecordCompletedWrite)
        try a.flows.finishManualWrite(latest)
        try assertRevisionConflicts(a, original: "Owner")
    }

    func testChangeAfterReceiptConfirmationStillBlocksReplacement() async throws {
        let a = try await staleReceipt()
        let notice = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertTrue(notice.canRecordCompletedWrite)
        try a.flows.finishManualWrite(notice)
        try write("Owner", to: a.b.source.appendingPathComponent("kept/keep.txt"))
        try assertRevisionConflicts(a, original: "Owner")
    }

    func testLegacyDigestlessReceiptIsNotProofOfACompleteWrite() async throws {
        let a = try await staleReceipt()
        var record = try JSONDecoder().decode(DeskRecovery.Record.self, from: Data(contentsOf: a.journal))
        record.digests = nil
        try JSONEncoder().encode(record).write(to: a.journal, options: .atomic)
        let notice = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertTrue(notice.canRecover, "Older automatic recovery is still supported")
        XCTAssertFalse(notice.canRecordCompletedWrite)
        try a.flows.finishManualWrite(notice)
        try assertRevisionConflicts(a, original: "A2")
    }

    func testReceiptChangedWhileConfirmationIsOpenCannotBeReplaced() async throws {
        let a = try await staleReceipt()
        let before = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertTrue(before.canRecordCompletedWrite)
        let extra = a.stage.appendingPathComponent("written/unexpected")
        try write("Retain", to: extra)
        XCTAssertThrowsError(try a.flows.finishManualWrite(before))
        XCTAssertFalse(try XCTUnwrap(a.flows.pendingWrite(a.b.id)).canRecordCompletedWrite)
        XCTAssertEqual(try String(contentsOf: extra, encoding: .utf8), "Retain")
        XCTAssertTrue(exists(a.journal))
        XCTAssertTrue(moves.isEmpty)
    }

    func testDamagedOrObsoleteTransactionIsNeverAdopted() async throws {
        let a = try await staleReceipt()
        let before = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        a.host.archive.projectFlows[0].step = .executing
        XCTAssertFalse(try XCTUnwrap(a.flows.pendingWrite(a.b.id)).canRecordCompletedWrite)
        XCTAssertThrowsError(try a.flows.finishManualWrite(before))
        a.host.archive.projectFlows[0].step = .acceptance
        let record = try JSONDecoder().decode(DeskRecovery.Record.self, from: Data(contentsOf: a.journal))
        let copy = a.stage.appendingPathComponent("transaction-\(record.id.uuidString)/written-after/files.json")
        try Data("[]".utf8).write(to: copy)
        XCTAssertThrowsError(try a.flows.finishManualWrite(before))
        let latest = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertFalse(latest.canRecordCompletedWrite)
        try a.flows.finishManualWrite(latest)
        try assertRevisionConflicts(a, original: "A2")
    }

    func testReceiptUpdateCannotChangeAnUnrelatedVersionOrTakeOwnershipOfIt() throws {
        let prior = root.appendingPathComponent("prior")
        let next = root.appendingPathComponent("next")
        let key = UUID().uuidString, other = UUID().uuidString
        for dir in [prior, next] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            try write("Keep", to: dir.appendingPathComponent(other))
        }
        func save(_ directory: URL, accepted: Bool, includeChange: Bool) throws {
            var rows: [[String: Any]] = [["path": "owner.txt", "file": other, "accepted": accepted]]
            if includeChange { rows.append(["path": "change.txt", "file": key, "accepted": true]) }
            try JSONSerialization.data(withJSONObject: rows).write(to: directory.appendingPathComponent("files.json"))
        }
        try save(prior, accepted: false, includeChange: false)
        try save(next, accepted: false, includeChange: true)
        let replacement = root.appendingPathComponent("after")
        try write("New", to: replacement)
        try fm.copyItem(at: replacement, to: next.appendingPathComponent(key))
        let edit = WorkspaceDirectory.Edit(path: "change.txt", before: nil, after: replacement)
        func matches() throws -> Bool { try WorkspaceStaging.matchesReceiptUpdate([edit], prior: prior, next: next) }
        XCTAssertTrue(try matches())
        XCTAssertFalse(try WorkspaceStaging.matchesReceiptUpdate([edit, edit], prior: prior, next: next))
        try save(next, accepted: true, includeChange: true)
        XCTAssertFalse(try matches())
        try save(next, accepted: false, includeChange: false)
        XCTAssertFalse(try matches())
        try save(next, accepted: false, includeChange: true)
        try write("Other", to: next.appendingPathComponent(other))
        XCTAssertFalse(try matches())
        try write("Keep", to: next.appendingPathComponent(other))
        try write("Bad", to: next.appendingPathComponent(key))
        XCTAssertFalse(try matches())
    }

    func testUnconfirmedManualArchiveCannotRecreateMissingReceiptFromTheWorkCopy() async throws {
        let a = try await staleReceipt()
        let record = try JSONDecoder().decode(DeskRecovery.Record.self, from: Data(contentsOf: a.journal))
        let old = a.stage.appendingPathComponent("written")
        let displaced = a.stage.appendingPathComponent("transaction-\(record.id.uuidString)/written-displaced")
        try fm.moveItem(at: old, to: root.appendingPathComponent("missing-receipt"))
        try fm.moveItem(at: displaced, to: root.appendingPathComponent("missing-displaced"))
        let seen = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertFalse(seen.canRecordCompletedWrite)
        try a.flows.finishManualWrite(seen)
        try assertRevisionConflicts(a, original: "A2")
    }

    private func roundTrip(partial: Bool, prior: Bool) async throws {
        let a = try await interrupted(partial: partial, prior: prior)
        let id = a.b.id, notice = try XCTUnwrap(a.flows.pendingWrite(id))
        XCTAssertTrue(notice.canRecover)
        XCTAssertEqual(notice.roundNumber, 1)
        XCTAssertEqual(notice.paths, ["kept/keep.txt", "sample.txt"])
        a.flows.acceptRound(id)
        XCTAssertTrue(exists(a.journal))
        try a.flows.recoverWrite(notice)
        XCTAssertNil(a.flows.pendingWrite(id))
        XCTAssertFalse(exists(a.journal))
        XCTAssertEqual(a.b.text("kept/keep.txt"), prior ? "A1" : "Kept")
        XCTAssertEqual(a.b.text("sample.txt"), prior ? "B1" : "Original fixture")
        let written = a.stage.appendingPathComponent("written")
        if prior {
            XCTAssertTrue(try WorkspaceCopies().snapshots.sameTree(written, root.appendingPathComponent("prior")))
        } else { XCTAssertFalse(exists(written)) }
        let next = try restart(a.store, a.b)
        next.flows.acceptRound(id)
        try await waitUntil { !running }
        XCTAssertEqual(try a.store.load().projectFlows.first?.step, .completed)
        XCTAssertEqual(a.b.text("kept/keep.txt"), prior ? "A2" : "A1")
        XCTAssertEqual(a.b.text("sample.txt"), prior ? "B2" : "B1")
    }

    func testFirstFileThenRetry() async throws { try await roundTrip(partial: true, prior: false) }
    func testAllFilesThenRetry() async throws { try await roundTrip(partial: false, prior: false) }
    func testFirstFileRestoresPreviousReceipt() async throws { try await roundTrip(partial: true, prior: true) }
    func testAllFilesRestoresPreviousReceipt() async throws { try await roundTrip(partial: false, prior: true) }

    func testUnresolvedWritePreservesPendingWorkAndRefusesOrdinaryDeletion() async throws {
        let a = try await interrupted(partial: true, pending: true)
        let id = a.b.id, old = a.host.archive.projectFlows
        let bytes = try Data(contentsOf: a.journal), calls = a.b.runner.requests.count
        XCTAssertTrue(try XCTUnwrap(old.first).awaitsWithOpenTasks)
        func refused(_ change: () -> Void, line: UInt = #line) {
            reports.removeAll()
            change()
            guard reports.count == 1, case .applyFailed(WorkspaceError.recoveryRequired(let path))? = reports.last else {
                return XCTFail("Expected an immediate write recovery notice", line: line)
            }
            XCTAssertEqual(URL(fileURLWithPath: path).resolvingSymlinksInPath(), a.journal.resolvingSymlinksInPath(), line: line)
        }
        refused { XCTAssertFalse(a.flows.addTask(id, member: .codex, goal: "extra")) }
        refused { XCTAssertFalse(a.flows.returnRound(id, opinion: "revision")) }
        refused { XCTAssertFalse(a.flows.supplementTask(id, member: .codex, text: "also")) }
        refused { a.flows.resume(id) }
        refused { a.flows.acceptRound(id) }
        refused { a.flows.chooseLead(id, agent: .codex) }
        refused { a.flows.confirmPlan(id, reviewLevel: .standard) }
        refused { a.flows.ruleDisputes(id, taskID: UUID(), verdicts: [:]) }
        refused { a.flows.handOverQuotaWork(id, from: .codex, to: .claude) }
        refused { a.flows.startNewSegment(id) }
        refused { a.flows.startRound(id, note: "restart") }
        refused { a.flows.requestPlanChange(id, note: "rewrite") }
        XCTAssertFalse(a.flows.delete(id))
        try await waitUntil { !running }
        XCTAssertEqual(a.host.archive.projectFlows, old)
        XCTAssertEqual(try a.store.load().projectFlows, old)
        XCTAssertEqual(a.b.runner.requests.count, calls)
        XCTAssertEqual(try Data(contentsOf: a.journal), bytes)
        XCTAssertTrue(moves.isEmpty)
        XCTAssertEqual(a.b.text("kept/keep.txt"), "A1")
        XCTAssertEqual(a.b.text("sample.txt"), "Original fixture")
        XCTAssertFalse(exists(a.store.root.appendingPathComponent(".pending-project-\(id.uuidString)")))
        let other = try XCTUnwrap(a.flows.create(title: "Other", folder: a.b.source.path, members: [.claude, .codex], reviewLevel: .standard))
        XCTAssertNil(a.flows.pendingWrite(other))
        XCTAssertTrue(a.flows.delete(other))
    }

    func testOlderSavedPlanCannotBypassAnUnlistedRoundsJournal() async throws {
        let a = try await interrupted()
        let old = a.host.archive.projectFlows, id = a.b.id
        let elsewhere = a.stage.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: false)
        let unseen = elsewhere.appendingPathComponent("write-back.json")
        try fm.moveItem(at: a.journal, to: unseen)
        let notice = try XCTUnwrap(a.flows.pendingWrite(id))
        XCTAssertNil(notice.roundNumber)
        XCTAssertFalse(notice.canRecover)
        let count = a.b.runner.requests.count
        XCTAssertFalse(a.flows.addTask(id, member: .codex, goal: "new"))
        XCTAssertFalse(a.flows.returnRound(id, opinion: "revise"))
        XCTAssertFalse(a.flows.delete(id))
        try await waitUntil { !running }
        XCTAssertEqual(a.b.runner.requests.count, count)
        XCTAssertEqual(a.host.archive.projectFlows, old)
        XCTAssertTrue(exists(unseen))
        XCTAssertTrue(moves.isEmpty)
    }

    func testStaleJournalForAcceptedRoundNeverUndoesAnAcceptedResult() async throws {
        let a = try await interrupted()
        let seen = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        a.host.archive.projectFlows[0].plan?.rounds[0].status = .accepted
        let current = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertFalse(current.canRecover)
        XCTAssertThrowsError(try a.flows.recoverWrite(seen))
        XCTAssertThrowsError(try a.flows.recoverWrite(current))
        XCTAssertEqual(a.b.text("sample.txt"), "B1")
        XCTAssertTrue(exists(a.journal))
        XCTAssertTrue(moves.isEmpty)
    }

    func testWorkspaceCannotReplaceOrDiscardRoundWithJournal() async throws {
        let a = try await interrupted()
        let workspace = try ProjectWorkspace(root: a.store.root, flowID: a.b.id)
        let round = try XCTUnwrap(a.b.flow.activeRound?.id)
        let task = UUID()
        let taskStage = workspace.tasks.stageDirectory(task)
        let before = try Data(contentsOf: a.journal)
        let taskFolder = try workspace.tasks.prepare(id: task, source: a.b.source)
        func refused<T>(_ action: @autoclosure () throws -> T, line: UInt = #line) {
            XCTAssertThrowsError(try action(), line: line) {
                guard case WorkspaceError.recoveryRequired(let path) = $0 else { return XCTFail("\($0)", line: line) }
                XCTAssertEqual(URL(fileURLWithPath: path).resolvingSymlinksInPath(), a.journal.resolvingSymlinksInPath(), line: line)
            }
        }
        refused(try workspace.taskFolder(task, round: round))
        refused(try workspace.mergeTask(task, round: round))
        let pending = taskStage.appendingPathComponent("write-back.json")
        try Data("{}".utf8).write(to: pending)
        refused(try workspace.merged(task, round: round))
        let reported = try workspace.rounds.changes(id: round)
        refused(try workspace.reopenRound(round, original: a.b.source.path, reported: reported))
        refused(try workspace.acceptRound(round, original: a.b.source.path, reported: []))
        refused(try workspace.acceptRound(round, original: a.b.source.path))
        refused(try workspace.roundFolder(round, original: a.b.source.path))
        refused(try workspace.roundFolder(round, original: a.b.source.path, fresh: true))
        refused(try workspace.rounds.writeBack(id: round, original: a.b.source, remembers: true))
        // The destination is already up to date. Even the no-edit path must refuse its commit.
        var committed = false
        refused(try workspace.rounds.writeBack(id: round, original: a.b.source) { committed = true })
        XCTAssertFalse(committed)
        refused(try workspace.rounds.discard(id: round))
        workspace.dropRound(round)
        XCTAssertEqual(try Data(contentsOf: a.journal), before)
        XCTAssertTrue(exists(taskFolder))
        XCTAssertTrue(exists(pending))
        XCTAssertEqual(a.b.text("sample.txt"), "B1")
    }

    func testMissingTransactionCannotOverwriteOriginalsOrHideJournal() async throws {
        let a = try await interrupted()
        let notice = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        let record = try JSONDecoder().decode(DeskRecovery.Record.self, from: Data(contentsOf: a.journal))
        let directory = a.stage.appendingPathComponent("transaction-\(record.id.uuidString)")
        try fm.moveItem(at: directory, to: root.appendingPathComponent("elsewhere"))
        XCTAssertFalse(try XCTUnwrap(a.flows.pendingWrite(a.b.id)).canRecover)
        XCTAssertThrowsError(try a.flows.recoverWrite(notice))
        XCTAssertTrue(exists(a.journal))
        XCTAssertEqual(a.b.text("sample.txt"), "B1")
    }

    func testChangedOriginalConflictsBeforeAnyOtherRestoration() async throws {
        let a = try await interrupted()
        let notice = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        try write("Owner", to: a.b.source.appendingPathComponent("kept/keep.txt"))
        XCTAssertThrowsError(try a.flows.recoverWrite(notice)) { error in
            guard case WorkspaceError.conflict(["kept/keep.txt"]) = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(a.b.text("kept/keep.txt"), "Owner")
        XCTAssertEqual(a.b.text("sample.txt"), "B1")
        XCTAssertTrue(exists(a.journal))
        XCTAssertTrue(moves.isEmpty)
    }

    func testReceiptConflictLeavesAllUserFilesAlone() async throws {
        let a = try await interrupted(prior: true)
        let notice = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        try write("newer", to: a.stage.appendingPathComponent("written/files.json"))
        XCTAssertThrowsError(try a.flows.recoverWrite(notice))
        XCTAssertEqual(a.b.text("kept/keep.txt"), "A2")
        XCTAssertEqual(a.b.text("sample.txt"), "B2")
        XCTAssertTrue(exists(a.journal))
    }

    func testChangedWorkCannotRewriteEvidence() async throws {
        let a = try await interrupted(partial: true)
        let work = a.stage.appendingPathComponent("work/kept/keep.txt")
        try write("New revision", to: work)
        try a.flows.recoverWrite(XCTUnwrap(a.flows.pendingWrite(a.b.id)))
        XCTAssertEqual(a.b.text("kept/keep.txt"), "Kept")
        XCTAssertEqual(try String(contentsOf: work, encoding: .utf8), "New revision")
    }

    func testAnotherDirectoryAtTheOriginalPathCannotBeRolledBack() async throws {
        let a = try await interrupted()
        let notice = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        let other = root.appendingPathComponent("old-project")
        try fm.moveItem(at: a.b.source, to: other)
        try fm.copyItem(at: other, to: a.b.source)
        XCTAssertThrowsError(try a.flows.recoverWrite(notice))
        XCTAssertFalse(try XCTUnwrap(a.flows.pendingWrite(a.b.id)).canRecover)
        XCTAssertEqual(a.b.text("kept/keep.txt"), "A1")
        XCTAssertTrue(exists(a.journal))
    }

    func testChangedNoticeAndReadOnlyStateBlockRecovery() async throws {
        let a = try await interrupted()
        let notice = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        a.host.storageAvailable = false
        XCTAssertThrowsError(try a.flows.recoverWrite(notice))
        a.host.storageAvailable = true
        activity.flowRunning = true
        XCTAssertThrowsError(try a.flows.recoverWrite(notice))
        activity.flowRunning = false
        activity.roomRunning = true
        XCTAssertThrowsError(try a.flows.recoverWrite(notice))
        activity.roomRunning = false
        let data = try Data(contentsOf: a.journal)
        try (data + Data("\n".utf8)).write(to: a.journal, options: .atomic)
        XCTAssertThrowsError(try a.flows.recoverWrite(notice))
        XCTAssertThrowsError(try a.flows.finishManualWrite(notice))
        XCTAssertTrue(moves.isEmpty)
        XCTAssertEqual(a.b.text("sample.txt"), "B1")
        XCTAssertTrue(exists(a.journal))
    }

    func testCleanupRetryDoesNotRevertALaterEdit() async throws {
        let a = try await interrupted()
        rejectJournal = true
        XCTAssertThrowsError(try a.flows.recoverWrite(XCTUnwrap(a.flows.pendingWrite(a.b.id))))
        XCTAssertEqual(a.b.text("kept/keep.txt"), "Kept")
        XCTAssertTrue(exists(a.journal))
        try write("Owner", to: a.b.source.appendingPathComponent("sample.txt"))
        rejectJournal = false
        try a.flows.recoverWrite(XCTUnwrap(a.flows.pendingWrite(a.b.id)))
        XCTAssertEqual(a.b.text("sample.txt"), "Owner")
        XCTAssertNil(a.flows.pendingWrite(a.b.id))
    }

    func testLegacyJournalRequiresExplicitManualConfirmationAndMatchingRevision() async throws {
        let b = try await atAcceptance()
        let store = try XCTUnwrap(b.state.persistence)
        try store.save(b.state.archive)
        let a = try restart(store, b)
        let old: [String: Any] = ["destination": b.source.path, "edits": [
            ["path":"sample.txt","before":a.stage.appendingPathComponent("baseline/sample.txt").path,
             "after":a.stage.appendingPathComponent("work/sample.txt").path]]]
        let data = try JSONSerialization.data(withJSONObject: old)
        try data.write(to: a.journal)
        let seen = try XCTUnwrap(a.flows.pendingWrite(b.id))
        XCTAssertFalse(seen.canRecover)
        XCTAssertTrue(seen.canFinishManually)
        XCTAssertThrowsError(try a.flows.recoverWrite(seen))
        try (data + Data("\n".utf8)).write(to: a.journal, options: .atomic)
        XCTAssertThrowsError(try a.flows.finishManualWrite(seen))
        XCTAssertTrue(moves.isEmpty)
        try a.flows.finishManualWrite(XCTUnwrap(a.flows.pendingWrite(b.id)))
        XCTAssertNil(a.flows.pendingWrite(b.id))
        XCTAssertEqual(b.text("sample.txt"), "Original fixture")
        XCTAssertTrue(exists(a.stage.appendingPathComponent("work/sample.txt")))
        XCTAssertEqual(moves.count, 1)
        XCTAssertFalse(exists(a.journal))
    }

    func testRetryAfterARollbackInterruptedBetweenFiles() async throws {
        let a = try await interrupted()
        try write("Original fixture", to: a.b.source.appendingPathComponent("sample.txt"))
        let relaunched = try restart(a.store, a.b)
        try relaunched.flows.recoverWrite(XCTUnwrap(relaunched.flows.pendingWrite(a.b.id)))
        XCTAssertEqual(a.b.text("kept/keep.txt"), "Kept")
        XCTAssertEqual(a.b.text("sample.txt"), "Original fixture")
        XCTAssertFalse(exists(a.journal))
    }

    private func interruptedAdditionAndDeletion() async throws -> Attempt {
        let b = try await atAcceptance { work in
            try FileManager.default.removeItem(at: work.appendingPathComponent("sample.txt"))
            try Data("fresh".utf8).write(to: work.appendingPathComponent("new.txt"))
        }
        let store = try XCTUnwrap(b.state.persistence)
        try store.save(b.state.archive)
        let folder = try roundCopy(b).deletingLastPathComponent()
        let failure = HalfwayRemoval()
        failure.fails = true
        let writer = try WorkspaceStaging(storage: folder, copies: WorkspaceCopies(manager: failure), shortNames: true)
        try write("owner", to: b.source.appendingPathComponent("extra.txt"))
        XCTAssertThrowsError(try interruptCleanup(writer, round: XCTUnwrap(b.flow.activeRound?.id), source: b.source))
        XCTAssertNil(b.text("sample.txt"))
        XCTAssertEqual(b.text("new.txt"), "fresh")
        return try restart(store, b)
    }

    func testAddAndDeletionReverseOnlyRecordedPaths() async throws {
        let a = try await interruptedAdditionAndDeletion(), b = a.b
        try a.flows.recoverWrite(XCTUnwrap(a.flows.pendingWrite(b.id)))
        XCTAssertEqual(b.text("sample.txt"), "Original fixture")
        XCTAssertNil(b.text("new.txt"))
        XCTAssertEqual(b.text("extra.txt"), "owner")
    }

    func testInitialComparisonIncludesNewAndDeletedFilesButNeverUnrelatedFiles() async throws {
        let a = try await interruptedAdditionAndDeletion(), b = a.b
        try fm.moveItem(at: a.stage.appendingPathComponent("written"), to: root.appendingPathComponent("held"))
        try fm.moveItem(at: folder(a), to: root.appendingPathComponent("lost"))
        let seen = try XCTUnwrap(a.flows.pendingWrite(b.id))
        XCTAssertEqual(seen.manualAction, .compareFirstWrite)
        XCTAssertEqual(seen.paths.sorted(), ["new.txt", "sample.txt"])
        try write("Owner", to: b.source.appendingPathComponent("sample.txt"))
        XCTAssertThrowsError(try a.flows.finishManualWrite(seen))
        XCTAssertTrue(moves.isEmpty)
        try fm.removeItem(at: b.source.appendingPathComponent("sample.txt"))
        try a.flows.finishManualWrite(XCTUnwrap(a.flows.pendingWrite(b.id)))
        let ws = try ProjectWorkspace(root: a.store.root, flowID: b.id)
        let round = try XCTUnwrap(b.flow.activeRound)
        XCTAssertTrue(try ws.reopenRound(round.id, original: b.source.path, reported: round.changes))
        try write("Revised", to: ws.rounds.workingDirectory(round.id).appendingPathComponent("new.txt"))
        try ws.acceptRound(round.id, original: b.source.path, reported: round.changes)
        XCTAssertEqual(b.text("new.txt"), "Revised")
        XCTAssertNil(b.text("sample.txt"))
        XCTAssertEqual(b.text("extra.txt"), "owner")
    }

    private func folder(_ a: Attempt) throws -> URL {
        let record = try JSONDecoder().decode(DeskRecovery.Record.self, from: Data(contentsOf: a.journal))
        return a.stage.appendingPathComponent("transaction-\(record.id.uuidString)")
    }

    private func refuseDamage(_ a: Attempt, prior: Bool = false, change: (URL) throws -> Void) throws {
        let seen = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        let bytes = try Data(contentsOf: a.journal)
        let receipt = a.stage.appendingPathComponent("written")
        let oldReceipt = root.appendingPathComponent("receipt-copy")
        try fm.copyItem(at: receipt, to: oldReceipt)
        XCTAssertTrue(seen.canRecover)
        try change(folder(a))
        let notice = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertFalse(notice.canRecover)
        XCTAssertTrue(notice.canFinishManually)
        XCTAssertThrowsError(try a.flows.recoverWrite(seen))
        XCTAssertThrowsError(try a.flows.recoverWrite(notice))
        // Direct recovery must also refuse corruption when a host does not consult the UI.
        let direct = DeskRecovery(folder: a.b.source, journal: a.journal, targets: [.written: receipt])
        XCTAssertThrowsError(try direct.recover { url in XCTFail("Moved \(url)"); return url })
        XCTAssertEqual(a.b.text("kept/keep.txt"), prior ? "A2" : "A1")
        XCTAssertEqual(a.b.text("sample.txt"), prior ? "B2" : "B1")
        XCTAssertTrue(try WorkspaceCopies().snapshots.sameTree(receipt, oldReceipt))
        XCTAssertEqual(try Data(contentsOf: a.journal), bytes)
        XCTAssertTrue(moves.isEmpty)
    }

    func testADamagedSnapshotIsNotWrittenIntoTheProject() async throws {
        try refuseDamage(await interrupted()) { try Data().write(to: $0.appendingPathComponent("before-0")) }
    }

    func testChangedReplacementOfSameLengthIsNotProofOfAnEarlierWrite() async throws {
        try refuseDamage(await interrupted()) { try Data("AA".utf8).write(to: $0.appendingPathComponent("after-0")) }
    }

    func testDamagedPriorReceiptIsRejectedBeforeRestoringAnyFile() async throws {
        try refuseDamage(await interrupted(prior: true), prior: true) { tx in
            // Use a short, private path for the injected change even on Windows.
            let saved = tx.appendingPathComponent("written-before")
            let temp = root.appendingPathComponent("damaged")
            try fm.moveItem(at: saved, to: temp)
            let receipt = temp.appendingPathComponent("files.json")
            try Data("[]".utf8).write(to: receipt)
            try fm.moveItem(at: temp, to: saved)
        }
    }

    func testAnIncompleteManifestCannotDisableOneCheck() async throws {
        let a = try await interrupted()
        var record = try JSONDecoder().decode(DeskRecovery.Record.self, from: Data(contentsOf: a.journal))
        XCTAssertNotNil(record.digests?.removeValue(forKey: "before-0"))
        try JSONEncoder().encode(record).write(to: a.journal)
        let notice = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertFalse(notice.canRecover)
        XCTAssertThrowsError(try a.flows.recoverWrite(notice))
        XCTAssertTrue(exists(a.journal))
        XCTAssertEqual(a.b.text("sample.txt"), "B1")
    }

    func testPreviousSnapshotJournalWithoutDigestsStillRecovers() async throws {
        let a = try await interrupted()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: a.journal)) as? [String: Any])
        XCTAssertNotNil(object.removeValue(forKey: "digests"))
        var project = try XCTUnwrap(object["project"] as? [String: Any])
        project.removeValue(forKey: "volumeUUID")
        object["project"] = project
        try JSONSerialization.data(withJSONObject: object).write(to: a.journal)
        try a.flows.recoverWrite(XCTUnwrap(a.flows.pendingWrite(a.b.id)))
        XCTAssertEqual(a.b.text("kept/keep.txt"), "Kept")
        XCTAssertEqual(a.b.text("sample.txt"), "Original fixture")
        XCTAssertFalse(exists(a.journal))
    }

    func testRemountRequiresTheOriginalDirectoryAndVolumeEvidence() async throws {
        let a = try await interrupted()
        let identity = try ProjectWriteIdentity(a.b.source, round: XCTUnwrap(a.b.flow.activeRound?.id))
        let base = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(identity)) as? [String: Any])
        func altered(_ changes: (inout [String: Any]) -> Void) throws -> ProjectWriteIdentity {
            var value = base
            changes(&value)
            return try JSONDecoder().decode(ProjectWriteIdentity.self, from: JSONSerialization.data(withJSONObject: value))
        }
        func validate(_ changed: ProjectWriteIdentity) throws {
            try changed.validate(a.b.source, journal: a.journal)
        }
        let otherVolume = try XCTUnwrap(base["volume"] as? NSNumber).uint64Value ^ 1
        let remounted = try altered { $0["volume"] = otherVolume }
        #if os(Windows)
        XCTAssertThrowsError(try validate(remounted))
        #else
        if let seconds = base["birthSeconds"] as? NSNumber, seconds.intValue != 0 {
            try validate(remounted)
        } else {
            XCTAssertThrowsError(try validate(remounted))
        }
        #endif
        XCTAssertThrowsError(try validate(altered {
            $0["volume"] = otherVolume
            $0.removeValue(forKey: "birthSeconds")
            $0.removeValue(forKey: "birthNanoseconds")
        }))
        XCTAssertThrowsError(try validate(altered { $0["upper"] = 42 }))
        XCTAssertThrowsError(try validate(altered { $0["birthSeconds"] = -1 }))
        XCTAssertThrowsError(try validate(altered { $0["volumeUUID"] = UUID().uuidString }))
        XCTAssertThrowsError(try validate(altered { $0["round"] = UUID().uuidString }))
    }

    func testWriteCheckTracksOnlyTheDisplayedJournalAndRound() async throws {
        let a = try await interrupted(), id = a.b.id
        XCTAssertTrue(a.flows.hasPendingWrite(id))
        XCTAssertFalse(a.flows.hasPendingWrite(UUID()))
        let first = try XCTUnwrap(a.flows.writeCheck(id))
        let seen = first.verifiedNotice()
        XCTAssertTrue(seen.canRecover)
        XCTAssertEqual(seen, a.flows.pendingWrite(id))
        a.host.archive.projectFlows[0].title = "Renamed"
        XCTAssertEqual(first, a.flows.writeCheck(id))
        a.host.archive.projectFlows[0].plan?.rounds[0].status = .accepted
        let accepted = try XCTUnwrap(a.flows.writeCheck(id))
        XCTAssertNotEqual(first, accepted)
        XCTAssertFalse(accepted.verifiedNotice().canRecover)
        a.host.archive.projectFlows[0].plan?.rounds[0].status = .awaitingAcceptance
        XCTAssertEqual(first, a.flows.writeCheck(id))
        let original = a.host.archive.projectFlows[0].folder
        a.host.archive.projectFlows[0].folder = root.appendingPathComponent("other").path
        XCTAssertNotEqual(first, a.flows.writeCheck(id))
        a.host.archive.projectFlows[0].folder = original
        let data = try Data(contentsOf: a.journal)
        try (data + Data("\n".utf8)).write(to: a.journal)
        XCTAssertNotEqual(first, a.flows.writeCheck(id), "In-place edit of a journal")
        try data.write(to: a.journal, options: .atomic)
        XCTAssertNotEqual(first, a.flows.writeCheck(id), "Replacement with identical bytes")
        XCTAssertThrowsError(try a.flows.recoverWrite(seen))
        XCTAssertTrue(moves.isEmpty)
        try a.flows.recoverWrite(XCTUnwrap(a.flows.writeCheck(id)).verifiedNotice())
        XCTAssertFalse(a.flows.hasPendingWrite(id))
        XCTAssertNil(a.flows.writeCheck(id))
    }

    func testCachedWriteCheckCannotAuthorizeRecoveryOrManualCleanup() async throws {
        let a = try await interrupted(), id = a.b.id
        let first = try XCTUnwrap(a.flows.writeCheck(id))
        let cached = first.verifiedNotice()
        XCTAssertTrue(cached.canRecover)
        let before = try folder(a).appendingPathComponent("before-0")
        try Data().write(to: before)
        XCTAssertEqual(first, a.flows.writeCheck(id), "The display key must not re-read snapshots")
        XCTAssertFalse(first.verifiedNotice().canRecover)
        XCTAssertThrowsError(try a.flows.recoverWrite(cached))
        XCTAssertThrowsError(try a.flows.finishManualWrite(cached))
        XCTAssertEqual(a.b.text("kept/keep.txt"), "A1")
        XCTAssertEqual(a.b.text("sample.txt"), "B1")
        XCTAssertTrue(moves.isEmpty)
        XCTAssertTrue(exists(a.journal))
    }

    func testInjectedScanFailureDoesNotReportAClearProject() async throws {
        let a = try await interrupted()
        let recovery = ProjectWriteRecovery(root: a.store.root, flow: a.b.flow, files: FailedRoundScan())
        XCTAssertTrue(recovery.hasPendingWrite)
        let notice = try XCTUnwrap(recovery.notice())
        XCTAssertFalse(notice.canRecover)
        XCTAssertFalse(notice.canFinishManually)
        XCTAssertEqual(notice.journal.path, a.stage.deletingLastPathComponent().path)
        XCTAssertThrowsError(try recovery.requireClear())
        XCTAssertTrue(exists(a.journal))
    }

    func testInterruptedReceiptRestorationKeepsTheJournalForRetry() async throws {
        let a = try await interrupted(prior: true)
        try checkReceiptRetry(a, failure: FailedReceiptRestore())
    }

    #if os(Windows)
    func testRetryIfReceiptWasDisplacedButReplacementNotInstalled() async throws {
        let a = try await interrupted(prior: true)
        let failure = FailedReceiptRestore()
        failure.afterDisplacement = true
        try checkReceiptRetry(a, failure: failure)
    }
    #endif

    private func checkReceiptRetry(_ a: Attempt, failure: FailedReceiptRestore) throws {
        let recovery = ProjectWriteRecovery(root: a.store.root, flow: a.b.flow, copies: WorkspaceCopies(manager: failure))
        let seen = try XCTUnwrap(recovery.notice())
        XCTAssertThrowsError(try recovery.resolve(seen, manual: false) { _ in XCTFail("Unexpected cleanup") })
        XCTAssertTrue(failure.attempted)
        XCTAssertTrue(exists(a.journal))
        XCTAssertEqual(a.b.text("kept/keep.txt"), "A1")
        XCTAssertEqual(a.b.text("sample.txt"), "B1")
        let relaunched = try restart(a.store, a.b)
        try relaunched.flows.recoverWrite(XCTUnwrap(relaunched.flows.pendingWrite(a.b.id)))
        XCTAssertTrue(try WorkspaceCopies().snapshots.sameTree(a.stage.appendingPathComponent("written"), root.appendingPathComponent("prior")))
        XCTAssertFalse(exists(a.journal))
    }

    func testInterruptedManualReceiptInstallCanResumeOnlyWithMatchingDisplacedReceipt() async throws {
        let a = try await staleReceipt()
        let record = try JSONDecoder().decode(DeskRecovery.Record.self, from: Data(contentsOf: a.journal))
        let transaction = a.stage.appendingPathComponent("transaction-\(record.id.uuidString)")
        let displaced = transaction.appendingPathComponent("written-displaced")
        // Reconstruct the point just before the first receipt swap.
        try fm.moveItem(at: displaced, to: root.appendingPathComponent("earlier"))
        let failure = FailedReceiptRestore()
        #if os(Windows)
        // Fail the install, not the move of the old receipt out of the way.
        failure.afterDisplacement = true
        #endif
        let recovery = ProjectWriteRecovery(root: a.store.root, flow: a.b.flow, copies: WorkspaceCopies(manager: failure))
        let notice = try XCTUnwrap(recovery.notice())
        XCTAssertTrue(notice.canRecordCompletedWrite)
        XCTAssertThrowsError(try recovery.resolve(notice, manual: true) { _ in XCTFail("Unexpected cleanup") })
        XCTAssertTrue(failure.attempted && exists(a.journal) && exists(displaced))
        XCTAssertFalse(exists(a.stage.appendingPathComponent("written")))
        let held = root.appendingPathComponent("expectation")
        try fm.moveItem(at: displaced, to: held)
        XCTAssertFalse(try XCTUnwrap(a.flows.pendingWrite(a.b.id)).canRecordCompletedWrite)
        XCTAssertThrowsError(try a.flows.finishManualWrite(notice))
        try fm.moveItem(at: held, to: displaced)
        let next = try restart(a.store, a.b)
        let fresh = try XCTUnwrap(next.flows.pendingWrite(a.b.id))
        XCTAssertTrue(fresh.canRecordCompletedWrite)
        try next.flows.finishManualWrite(fresh)
        XCTAssertFalse(exists(a.journal))
        XCTAssertEqual(a.b.text("kept/keep.txt"), "A2")
        XCTAssertTrue(try WorkspaceCopies().snapshots.sameTree(a.stage.appendingPathComponent("written"),
                                                               root.appendingPathComponent("held")))
    }

    func testManualReceiptCleanupRetryDoesNotAdoptALaterEdit() async throws {
        let a = try await staleReceipt()
        let notice = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        rejectJournal = true
        XCTAssertThrowsError(try a.flows.finishManualWrite(notice))
        XCTAssertTrue(exists(a.journal))
        try write("Owner", to: a.b.source.appendingPathComponent("kept/keep.txt"))
        rejectJournal = false
        let retry = try XCTUnwrap(a.flows.pendingWrite(a.b.id))
        XCTAssertFalse(retry.canRecordCompletedWrite)
        try a.flows.finishManualWrite(retry)
        XCTAssertFalse(exists(a.journal))
        try assertRevisionConflicts(a, original: "Owner")
    }

    private func staged(_ files: [String: String]) throws -> (WorkspaceStaging, UUID, URL, URL) {
        let project = root.appendingPathComponent("p"), id = UUID()
        try fm.createDirectory(at: project, withIntermediateDirectories: false)
        for (path, text) in files { try write(text, to: project.appendingPathComponent(path)) }
        let staging = try WorkspaceStaging(storage: root.appendingPathComponent("rounds"))
        return (staging, id, project, try staging.prepare(id: id, source: project))
    }

    func testAFoundReceiptSurvivesTheNextAcceptance() async throws {
        let (staging, id, project, work) = try staged(["a": "orig", "b": "orig"])
        try write("V1", to: work.appendingPathComponent("a"))
        try write("V1", to: project.appendingPathComponent("a"))
        try staging.rememberFound(id: id, original: project)
        try write("orig", to: work.appendingPathComponent("a"))
        try write("V2", to: work.appendingPathComponent("b"))
        try staging.writeBack(id: id, original: project, remembers: true)
        try write("V3", to: work.appendingPathComponent("a"))
        try staging.writeBack(id: id, original: project, remembers: true)
        XCTAssertEqual(try String(contentsOf: project.appendingPathComponent("a"), encoding: .utf8), "V3")
    }

    #if !os(Windows)
    func testPermissionsTheOwnerChangedAreKept() async throws {
        let (staging, id, project, work) = try staged(["a": "old"])
        let file = project.appendingPathComponent("a")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        let handle = try FileHandle(forWritingTo: work.appendingPathComponent("a"))
        try handle.write(contentsOf: Data("new".utf8))
        try handle.close()
        try staging.writeBack(id: id, original: project, remembers: true)
        XCTAssertEqual(try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o755)
        let written = staging.stageDirectory(id).appendingPathComponent("written")
        let version = try XCTUnwrap(fm.contentsOfDirectory(atPath: written.path).first { $0 != "files.json" })
        XCTAssertEqual(try fm.attributesOfItem(atPath: written.appendingPathComponent(version).path)[.posixPermissions] as? Int, 0o755)
    }
    #endif
}

private struct FailedRoundScan: ProjectWriteFiles {
    func entry(at url: URL) throws -> TransactionFiles.Entry? {
        try TransactionFiles().entry(at: url)
    }

    func children(of directory: URL) throws -> [URL] {
        throw CocoaError(.fileReadNoPermission)
    }
}

private final class FailedReceiptRestore: FileManager, @unchecked Sendable {
    var attempted = false
    #if os(Windows)
    // Native copying bypasses FileManager, but publishing the new receipt uses moveItem.
    var afterDisplacement = false
    override func moveItem(at source: URL, to destination: URL) throws {
        let replacing = source.lastPathComponent == "written"
        let installing = source.lastPathComponent.hasPrefix("install-") && destination.lastPathComponent == "written"
        if afterDisplacement ? installing : replacing {
            attempted = true
            throw CocoaError(.fileWriteOutOfSpace)
        }
        try super.moveItem(at: source, to: destination)
    }
    #else
    override func moveItem(at source: URL, to destination: URL) throws {
        if source.lastPathComponent.hasPrefix("install-"), destination.lastPathComponent == "written" {
            attempted = true
            throw CocoaError(.fileWriteOutOfSpace)
        }
        try super.moveItem(at: source, to: destination)
    }
    override func copyItem(at source: URL, to destination: URL) throws {
        if source.lastPathComponent == "written-before" {
            attempted = true
            throw CocoaError(.fileWriteOutOfSpace)
        }
        try super.copyItem(at: source, to: destination)
    }
    #endif
}
