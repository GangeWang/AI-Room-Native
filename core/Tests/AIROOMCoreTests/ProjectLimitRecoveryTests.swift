import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

final class ProjectLimitRecoveryTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private let project = UUID(), round = UUID(), task = UUID()
    private var owner: URL { root.appendingPathComponent("owner") }
    private var location: URL { root.appendingPathComponent("new") }
    private var original: URL { root.appendingPathComponent("old") }
    private typealias Row = [String: String]

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: owner, withIntermediateDirectories: true)
        try put("a", "a", owner)
    }

    override func tearDownWithError() throws { if let root { try fm.removeItem(at: root) } }

    private func put(_ text: String, _ name: String, _ folder: URL) throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(name))
    }

    private func read(_ url: URL, _ name: String) throws -> String {
        try String(contentsOf: url.appendingPathComponent(name), encoding: .utf8)
    }

    private func space(_ directory: URL, files: Int = 3, bytes: Int64 = 500) throws -> ProjectWorkspace {
        let base = directory.appendingPathComponent("flows/\(project.uuidString)")
        func stage(_ name: String) throws -> WorkspaceStaging {
            try WorkspaceStaging(storage: base.appendingPathComponent(name), maximumFiles: files, maximumBytes: bytes)
        }
        return try ProjectWorkspace(rounds: stage("rounds"), tasks: stage("tasks"))
    }

    private func write(_ journal: URL, target: URL, rows: [Row]) throws {
        let value: [String: Any] = ["destination": target.path, "edits": rows]
        try JSONSerialization.data(withJSONObject: value).write(to: journal)
    }

    /// The task and its sibling both fit, but together exceed three files.
    private func moved(twice: Bool = false, adjust: (inout URL, inout [Row]) -> Void = { _, _ in }) throws -> ProjectWorkspace {
        let old = try space(original)
        var target = try old.roundFolder(round, original: owner.path)
        let b = try old.taskFolder(task, round: round)
        let a = old.tasks.baselineDirectory(task)
        try put("sibling", "prior", target)
        for path in ["a", "b", "c"] { try put(path + "+", path, b) }
        for path in ["a", "b"] { try put(path + "+", path, target) }
        var rows = ["a", "b", "c"].map {
            ["path": $0, "before": $0 == "a" ? a.appendingPathComponent($0).path : "", "after": b.appendingPathComponent($0).path]
        }
        adjust(&target, &rows)
        try write(old.tasks.stageDirectory(task).appendingPathComponent(twice ? "interrupted.json" : "write-back.json"),
                  target: target, rows: rows)
        try fm.moveItem(at: original, to: location)
        let ws = try space(location)
        if twice {
            let after = ws.tasks.workingDirectory(task)
            let edits = ["b", "c"].map { ["path": $0, "before": "", "after": after.appendingPathComponent($0).path] }
            try write(ws.tasks.stageDirectory(task).appendingPathComponent("write-back.json"),
                      target: ws.rounds.workingDirectory(round), rows: edits)
        }
        return ws
    }

    private func limit(_ ws: ProjectWorkspace) {
        XCTAssertThrowsError(try ws.merged(task, round: round)) {
            guard case WorkspaceError.exceedsLimit = $0 else { return XCTFail("Unexpected \($0)") }
        }
    }

    private func unwind(_ ws: ProjectWorkspace) throws {
        _ = try ws.tasks.unwindInterruptedMerge(task, round: ws.rounds, roundID: round)
    }

    private func verifyMoved(twice: Bool) throws {
        let ws = try moved(twice: twice)
        let target = ws.rounds.workingDirectory(round)
        limit(ws)
        try unwind(ws)
        try unwind(ws)
        XCTAssertEqual(try read(target, "a"), "a")
        XCTAssertEqual(try read(target, "prior"), "sibling")
        XCTAssertFalse(fm.fileExists(atPath: target.appendingPathComponent("b").path))
        XCTAssertEqual(try read(ws.tasks.workingDirectory(task), "b"), "b+")
        XCTAssertEqual(try read(owner, "a"), "a")
        XCTAssertFalse(fm.fileExists(atPath: original.path))
    }

    func testMovedPartialMergeRestoresOnlyItsOwnEdits() throws { try verifyMoved(twice: false) }
    func testMovesBetweenAttemptsReconcileTheSameSources() throws { try verifyMoved(twice: true) }

    func testMovedEvidenceRequiresTheEntireProjectAndSourceIdentity() throws {
        for part in [project.uuidString, round.uuidString, task.uuidString, "flows", "tasks", "rounds", "baseline", "/work/b", "/old/flows/"] {
            let ws = try moved { target, rows in
                let fake = UUID().uuidString
                if part != "/old/flows/" {
                    target = URL(fileURLWithPath: target.path.replacingOccurrences(of: part, with: fake))
                }
                rows = rows.map { $0.mapValues { $0.replacingOccurrences(of: part, with: fake) } }
            }
            limit(ws)
            XCTAssertThrowsError(try unwind(ws), part)
            XCTAssertEqual(try read(ws.rounds.workingDirectory(round), "a"), "a+")
            XCTAssertEqual(try read(ws.rounds.workingDirectory(round), "b"), "b+")
            try fm.removeItem(at: location)
        }
    }

    func testMovedOtherContentBlocksTheWholeUndo() throws {
        let ws = try moved()
        try put("other", "a", ws.rounds.workingDirectory(round))
        limit(ws)
        XCTAssertThrowsError(try unwind(ws))
        XCTAssertEqual(try read(ws.rounds.workingDirectory(round), "b"), "b+")
    }

    func testDuplicateJournalBeforeAnyWriteStillWaitsForInput() throws {
        let ws = try moved { _, rows in rows.append(rows[0]) }
        let target = ws.rounds.workingDirectory(round)
        try put("a", "a", target)
        try fm.removeItem(at: target.appendingPathComponent("b"))
        let pending = ws.tasks.stageDirectory(task).appendingPathComponent("write-back.json")
        let data = try Data(contentsOf: pending)
        try Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "old", with: "new").utf8).write(to: pending)
        limit(ws)
        try unwind(ws)
        XCTAssertEqual(try read(target, "prior"), "sibling")
    }
}

extension ProjectLimitRecoveryTests {
    private func flow(_ status: FlowTaskStatus = .running) -> ProjectFlow {
        var p = ProjectFlow(id: project, title: "Old", folder: owner.path, members: [.claude, .codex])
        p.lead = .claude
        p.paused = true
        p.step = .executing
        var r = FlowRound(key: "r", title: "r", goal: "goal")
        r.id = round
        r.status = .executing
        var t = FlowTask(id: task, key: "t", roundKey: "r", title: "t", member: .codex, goal: "task")
        t.status = status
        p.plan = FlowPlan(objective: "QA", scope: "", deliverables: [], acceptance: [], rounds: [r], tasks: [t])
        return p
    }

    private func handler(_ ws: ProjectWorkspace, _ status: FlowTaskStatus = .running) -> ProjectLimitRecovery {
        ProjectLimitRecovery(flow: flow(status), workspace: ws, root: location)
    }

    private func legacy(bytes: Bool = false, stale: Bool = false) throws -> ProjectWorkspace {
        let ws = try space(location, files: 3, bytes: bytes ? 4 : 500)
        let target = try ws.roundFolder(round, original: owner.path)
        let pending = try ws.taskFolder(task, round: round)
        try put("b", "b", pending)
        try ws.mergeTask(task, round: round)
        try put("c", "c", target)
        if bytes { try put("abc", "a", target) } else { try put("d", "d", target) }
        if stale {
            let folder = ws.tasks.stageDirectory(task)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try put("broken", "write-back.json", folder)
        }
        return ws
    }

    func testCompletedReceiptWithStaleJournalDoesNotBecomeAnInterruptedTask() throws {
        let ws = try legacy(stale: true), recovery = handler(ws)
        let report = try XCTUnwrap(recovery.review())
        XCTAssertFalse(report.uncertain)
        XCTAssertEqual(report.items.map(\.path), ["b", "c", "d"])
        XCTAssertEqual(report.fileCount, 4)
        XCTAssertThrowsError(try ws.roundChanges(round))
        try recovery.resolve(report, action: .reduce, indices: [1])
        XCTAssertNil(try recovery.review())
        XCTAssertEqual(try read(report.backup, "before-0"), "c")
        XCTAssertTrue(try read(report.backup, "files.json").contains("\"c\""))
        XCTAssertEqual(try read(ws.tasks.stageDirectory(task), "write-back.json"), "broken")
        var saved = try XCTUnwrap(flow().plan)
        saved.tasks[0].addSupplement("new instruction")
        let check = FlowMergeRecovery(workspace: ws, round: saved.rounds[0])
        for _ in 0..<2 { XCTAssertTrue(try check.restore(&saved, whole: true).isEmpty) }
        XCTAssertEqual(saved.tasks.map(\.status), [.done, .pending])
        XCTAssertEqual(saved.tasks.last?.goal, "new instruction")
        XCTAssertEqual(try ws.merged(task, round: round), 0)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: owner.path), ["a"])
        try ws.acceptRound(round, original: owner.path, reported: ws.roundChanges(round))
        XCTAssertEqual(try read(owner, "d"), "d")
        XCTAssertEqual(try read(owner, "b"), "b")
        XCTAssertFalse(fm.fileExists(atPath: owner.appendingPathComponent("c").path))
        XCTAssertEqual(try read(report.backup, "before-0"), "c")
    }

    func testLargerReplacementRestoresBaselineInsteadOfDeletingOriginal() throws {
        let ws = try legacy(bytes: true), recovery = handler(ws, .done)
        let card = try XCTUnwrap(recovery.review())
        XCTAssertEqual(card.bytes, 5)
        XCTAssertEqual(card.items.first?.replacement, 1)
        try recovery.resolve(card, action: .reduce, indices: [0])
        XCTAssertEqual(try read(card.backup, "before-0"), "abc")
        XCTAssertEqual(try read(ws.rounds.workingDirectory(round), "a"), "a")
        XCTAssertEqual(try read(owner, "a"), "a")
        XCTAssertEqual(try ws.merged(task, round: round), 0)
        XCTAssertNil(try recovery.review())
    }

    func testAtBothLimitsDoesNotAskOrCreateBackup() throws {
        let ws = try legacy(bytes: true)
        try put("ab", "a", ws.rounds.workingDirectory(round))
        XCTAssertNil(try handler(ws).review())
        XCTAssertFalse(fm.fileExists(atPath: location.appendingPathComponent("round-recovery").path))
    }

    func testStaleSelectionCannotRemoveANewerVersionOrAnotherProject() throws {
        let ws = try legacy(), recovery = handler(ws)
        let review = try XCTUnwrap(recovery.review())
        for indices in [[], [-1], [3], [1, 1]] {
            XCTAssertThrowsError(try recovery.resolve(review, action: .reduce, indices: indices))
        }
        XCTAssertThrowsError(try recovery.resolve(review, action: .withdraw, indices: []))
        XCTAssertThrowsError(try recovery.resolve(review, action: .withdraw, indices: [1]))
        XCTAssertThrowsError(try recovery.resolve(review, action: .keep, indices: [1]))
        var other = flow()
        other.id = UUID()
        XCTAssertThrowsError(try ProjectLimitRecovery(flow: other, workspace: ws, root: location)
            .resolve(review, action: .reduce, indices: [1]))
        let target = ws.rounds.workingDirectory(round)
        try put("C", "c", target)
        XCTAssertThrowsError(try recovery.resolve(review, action: .reduce, indices: [1]))
        XCTAssertEqual(try read(target, "c"), "C")
        XCTAssertEqual(try read(target, "d"), "d")
    }

    func testBackupCreationFailureDoesNotPermitShrinking() throws {
        let ws = try legacy(), recovery = handler(ws)
        let review = try XCTUnwrap(recovery.review())
        try put("blocked", "round-recovery", location)
        XCTAssertThrowsError(try recovery.resolve(review, action: .reduce, indices: [0]))
        XCTAssertEqual(try read(ws.rounds.workingDirectory(round), "b"), "b")
        XCTAssertEqual(try read(location, "round-recovery"), "blocked")
    }

    func testReadFailureWhileMeasuringDoesNotBecomeAnEmptyList() throws {
        let ws = try legacy()
        // The breadth-first walk must encounter the four top-level files
        // before this error, regardless of native enumeration order.
        let later = ws.rounds.workingDirectory(round).appendingPathComponent("later")
        try fm.createDirectory(at: later, withIntermediateDirectories: false)
        try put("data", ".env", later)
        XCTAssertThrowsError(try handler(ws).review())
        XCTAssertEqual(try read(later, ".env"), "data")
    }
}

extension ProjectLimitRecoveryTests {
    func testUnknownOwnershipHasABackupBeforeChoiceAndCanKeepThenShrink() throws {
        let ws = try moved(), recovery = handler(ws)
        let work = ws.rounds.workingDirectory(round)
        try put("", "write-back.json", ws.tasks.stageDirectory(task))
        try put("d", "d", work)
        let review = try XCTUnwrap(recovery.review())
        XCTAssertTrue(review.uncertain)
        XCTAssertEqual(review.items.map(\.path), ["a", "b"])
        XCTAssertEqual(try read(review.backup, "before-1"), "b+")
        XCTAssertEqual(try read(work, "a"), "a+")
        XCTAssertThrowsError(try recovery.resolve(review, action: .reduce, indices: [1]))
        try recovery.resolve(review, action: .keep, indices: [])
        XCTAssertEqual(try read(work, "b"), "b+")
        XCTAssertThrowsError(try recovery.resolve(review, action: .withdraw, indices: []))
        let reopened = handler(try space(location))
        let smaller = try XCTUnwrap(reopened.review())
        XCTAssertFalse(smaller.uncertain)
        try reopened.resolve(smaller, action: .reduce, indices: [try XCTUnwrap(smaller.items.firstIndex { $0.path == "d" })])
        XCTAssertNil(try recovery.review())
        XCTAssertEqual(try read(work, "b"), "b+")
        XCTAssertEqual(try read(work, "prior"), "sibling")
        XCTAssertEqual(try read(owner, "a"), "a")
        var saved = try XCTUnwrap(flow().plan)
        let check = FlowMergeRecovery(workspace: ws, round: saved.rounds[0])
        let waiting = try check.restore(&saved, whole: true)
        XCTAssertEqual(waiting.count, 1)
        try XCTUnwrap(waiting.first).finish(in: ws.tasks)
        XCTAssertTrue(try check.restore(&saved, whole: true).isEmpty)
        XCTAssertEqual(saved.tasks[0].status, .failed)
        XCTAssertTrue(ws.tasks.wasInterrupted(task))
        XCTAssertEqual(try read(ws.tasks.baselineDirectory(task), "a"), "a+")
        XCTAssertEqual(try read(ws.tasks.baselineDirectory(task), "b"), "b+")
    }

    func testUnknownEvidenceCannotBeAcceptedAfterBackupOrJournalChanges() throws {
        let ws = try moved(), recovery = handler(ws)
        let stage = ws.tasks.stageDirectory(task)
        try put("{", "write-back.json", stage)
        let review = try XCTUnwrap(recovery.review())
        try put("x", "before-1", review.backup)
        XCTAssertThrowsError(try recovery.resolve(review, action: .withdraw, indices: []))
        // Target preflight alone catches changes to before-1. It cannot
        // vouch for the proposed replacement read from after-0.
        let replacement = try XCTUnwrap(recovery.review())
        try put("z", "after-0", replacement.backup)
        XCTAssertThrowsError(try recovery.resolve(replacement, action: .withdraw, indices: []))
        XCTAssertEqual(try read(ws.rounds.workingDirectory(round), "a"), "a+")
        let next = try XCTUnwrap(recovery.review())
        try put("{}", "write-back.json", stage)
        XCTAssertThrowsError(try recovery.resolve(next, action: .withdraw, indices: []))
        XCTAssertEqual(try read(ws.rounds.workingDirectory(round), "b"), "b+")
        XCTAssertEqual(try read(ws.rounds.workingDirectory(round), "a"), "a+")
    }

    func testRestartDuringOwnerWithdrawalRetainsBackupAndOnlyAsksAboutRemainder() throws {
        let ws = try moved(twice: true), recovery = handler(ws)
        let stage = ws.tasks.stageDirectory(task)
        try put("not a record", "write-back.json", stage)
        let review = try XCTUnwrap(recovery.review())
        XCTAssertTrue(review.uncertain)
        XCTAssertThrowsError(try recovery.resolve(review, action: .withdraw, indices: []) { throw WorkspaceError.invalidPhase })
        let target = ws.rounds.workingDirectory(round)
        XCTAssertEqual(try read(target, "a"), "a")
        XCTAssertEqual(try read(target, "b"), "b+")
        let reopened = handler(try space(location))
        let next = try XCTUnwrap(reopened.review())
        XCTAssertEqual(next.items.map(\.path), ["b"])
        try reopened.resolve(next, action: .withdraw, indices: [])
        XCTAssertNil(try reopened.review())
        XCTAssertEqual(try read(review.backup, "before-0"), "a+")
        XCTAssertEqual(try read(review.backup, "before-1"), "b+")
        XCTAssertFalse(fm.fileExists(atPath: target.appendingPathComponent("b").path))
        XCTAssertEqual(try read(target, "prior"), "sibling")
        XCTAssertEqual(try read(owner, "a"), "a")
        limit(ws)
    }

    func testTrustedInterruptionNeverOpensTheManualChoice() throws {
        let ws = try moved(twice: true)
        XCTAssertNil(try handler(ws).review())
        XCTAssertFalse(fm.fileExists(atPath: location.appendingPathComponent("round-recovery").path))
    }
}

extension ProjectLimitRecoveryTests {
    func testHistoricMacSourceSpellingWithTwoAttempts() throws {
        let ws = try moved(twice: true)
        let first = ws.tasks.stageDirectory(task).appendingPathComponent("interrupted.json")
        let state = "/var/test/flows/\(project.uuidString)"
        let old = "/private" + state + "/tasks/\(task.uuidString)"
        let rows = ["a", "b", "c"].map { path in
            ["path": path, "before": path == "a" ? old + "/baseline/a" : "", "after": old + "/work/" + path]
        }
        let map: [String: Any] = ["destination": state + "/rounds/\(round.uuidString)/work", "edits": rows]
        try JSONSerialization.data(withJSONObject: map).write(to: first)
        XCTAssertNil(try handler(ws).review())
        limit(ws)
        try unwind(ws)
        XCTAssertEqual(try read(ws.rounds.workingDirectory(round), "a"), "a")
    }

    func testDuplicateWithoutInstalledChangesIsNotAnUndoAuthorization() throws {
        let ws = try moved()
        let journal = ws.tasks.stageDirectory(task).appendingPathComponent("write-back.json")
        let target = ws.rounds.workingDirectory(round)
        try put("a", "a", target)
        try fm.removeItem(at: target.appendingPathComponent("b"))
        let edit = ["path":"b","before":"","after":ws.tasks.workingDirectory(task).appendingPathComponent("b").path]
        try write(journal, target: target, rows: [edit, edit])
        limit(ws)
        try unwind(ws)
        XCTAssertEqual(try read(target, "prior"), "sibling")
    }

    func testCancelledQuestionReusesOnlyAnIntactBackup() throws {
        let ws = try moved(), recovery = handler(ws)
        let stage = ws.tasks.stageDirectory(task)
        try put("{}", "write-back.json", stage)
        let first = try XCTUnwrap(recovery.review())
        let repeated = try XCTUnwrap(recovery.review(reusing: first))
        XCTAssertEqual(first.backup, repeated.backup)
        try put("bad", "before-0", first.backup)
        let refreshed = try XCTUnwrap(recovery.review(reusing: repeated))
        XCTAssertNotEqual(refreshed.backup, first.backup)
        XCTAssertEqual(try read(refreshed.backup, "before-0"), "a+")
        XCTAssertEqual(try read(ws.rounds.workingDirectory(round), "a"), "a+")
    }

    func testSelectingPartOfTheExcessRequiresAnotherReviewAndPreservesBothCopies() throws {
        let ws = try legacy(), recovery = handler(ws)
        let folder = ws.rounds.workingDirectory(round)
        try put("extra", "extra", folder)
        let card = try XCTUnwrap(recovery.review())
        try recovery.resolve(card, action: .reduce, indices: [2])
        XCTAssertThrowsError(try ws.roundChanges(round))
        let next = try XCTUnwrap(recovery.review())
        XCTAssertEqual(next.fileCount, 4)
        try recovery.resolve(next, action: .reduce, indices: [2])
        XCTAssertNil(try recovery.review())
        XCTAssertEqual(try read(card.backup, "before-0"), "d")
        XCTAssertEqual(try read(next.backup, "before-0"), "extra")
        XCTAssertEqual(try read(folder, "a"), "a")
    }

    func testInterruptedSnapshotLeavesTheIndexAndDoesNotModifyTheRound() throws {
        let ws = try legacy()
        let dest = location.appendingPathComponent("round-recovery/interrupted")
        let work = ws.rounds.workingDirectory(round)
        let edits = ["a", "b"].map { WorkspaceDirectory.Edit(path: $0, before: work.appendingPathComponent($0),
            after: $0 == "b" ? location.appendingPathComponent("missing") : nil) }
        XCTAssertThrowsError(try RoundFileArchive(location: dest, project: project, round: round, task: nil,
                                                 work: work, edits: edits, copies: ws.rounds.copies))
        XCTAssertTrue(try read(dest, "files.json").contains("before-0"))
        XCTAssertFalse(fm.fileExists(atPath: dest.appendingPathComponent("complete").path))
        XCTAssertEqual(try read(dest, "before-0"), "a")
        XCTAssertEqual(try read(work, "a"), "a")
        XCTAssertEqual(try read(work, "b"), "b")
        XCTAssertNotNil(try handler(ws).review())
    }

    func testBackupCannotBeInsideTheOriginal() throws {
        let ws = try legacy()
        var active = flow()
        active.folder = location.path
        XCTAssertThrowsError(try ProjectLimitRecovery(flow: active, workspace: ws, root: location).review())
        XCTAssertFalse(fm.fileExists(atPath: location.appendingPathComponent("round-recovery").path))
    }
}

extension ProjectLimitRecoveryTests {
    private func kept() throws -> ProjectWorkspace {
        let ws = try moved(), recovery = handler(ws)
        try put("{", "write-back.json", ws.tasks.stageDirectory(task))
        let card = try XCTUnwrap(recovery.review())
        try recovery.resolve(card, action: .keep, indices: [])
        var plan = try XCTUnwrap(flow().plan)
        plan.tasks[0].addSupplement("Only keep a and b")
        let merges = try FlowMergeRecovery(workspace: ws, round: plan.rounds[0]).restore(&plan, whole: true)
        XCTAssertEqual(merges.count, 1)
        for marker in merges { try marker.finish(in: ws.tasks) }
        try fm.removeItem(at: ws.tasks.workingDirectory(task).appendingPathComponent("c"))
        return ws
    }

    func testConfirmedBytesAreNotReappliedByTheRevisedTask() throws {
        _ = try kept()
        let ws = try space(location)
        let target = ws.rounds.workingDirectory(round)
        let previous = try TransactionFiles().entry(at: target.appendingPathComponent("b"))
        try ws.mergeTask(task, round: round, supplements: 1)
        XCTAssertEqual(try ws.merged(task, round: round), 1)
        XCTAssertEqual(try read(target, "a"), "a+")
        XCTAssertEqual(try read(target, "b"), "b+")
        XCTAssertEqual(try TransactionFiles().entry(at: target.appendingPathComponent("b")), previous)
        XCTAssertEqual(try read(owner, "a"), "a")
    }

    func testKeptPathsLeaveLaterSiblingEditsAlone() throws {
        let ws = try kept()
        let target = ws.rounds.workingDirectory(round)
        try put("B+", "b", target)
        try ws.mergeTask(task, round: round, supplements: 1)
        XCTAssertEqual(try ws.merged(task, round: round), 1)
        XCTAssertEqual(try read(target, "b"), "B+")
    }

    func testEqualButUnconfirmedNewContentStillConflicts() throws {
        let ws = try kept()
        for folder in [ws.tasks.workingDirectory(task), ws.rounds.workingDirectory(round)] {
            try put("B+", "b", folder)
        }
        XCTAssertThrowsError(try ws.mergeTask(task, round: round)) {
            guard case WorkspaceError.conflict = $0 else { return XCTFail("Expected a conflict") }
        }
        XCTAssertNil(try ws.merged(task, round: round))
    }
}

extension ProjectLimitRecoveryTests {
    /// Make room for one new file, so even a silent re-add of b can succeed.
    private func keptThenReducedB(includingC: Bool = false) throws -> ProjectWorkspace {
        let ws = try moved(), recovery = handler(ws)
        let work = ws.rounds.workingDirectory(round)
        try put("{", "write-back.json", ws.tasks.stageDirectory(task))
        try put("extra", "d", work)
        let uncertain = try XCTUnwrap(recovery.review())
        try recovery.resolve(uncertain, action: .keep, indices: [])
        let smaller = try XCTUnwrap(recovery.review())
        let indices = try ["b", "d"].map { path in
            try XCTUnwrap(smaller.items.firstIndex { $0.path == path })
        }
        try recovery.resolve(smaller, action: .reduce, indices: indices)
        XCTAssertFalse(fm.fileExists(atPath: work.appendingPathComponent("b").path))
        XCTAssertEqual(try read(work, "prior"), "sibling")
        XCTAssertNil(try recovery.review())

        var plan = try XCTUnwrap(flow().plan)
        plan.tasks[0].addSupplement(includingC ? "Finish c" : "Drop c")
        let merges = try FlowMergeRecovery(workspace: ws, round: plan.rounds[0]).restore(&plan, whole: true)
        XCTAssertEqual(merges.count, 1)
        for marker in merges { try marker.finish(in: ws.tasks) }
        if !includingC { try fm.removeItem(at: ws.tasks.workingDirectory(task).appendingPathComponent("c")) }
        return try space(location)
    }

    func testKeptAdditionSetAsideStaysOutOnUnchangedProposal() throws {
        let ws = try keptThenReducedB()
        let work = ws.rounds.workingDirectory(round)
        try ws.mergeTask(task, round: round, supplements: 1)
        XCTAssertEqual(try ws.merged(task, round: round), 1)
        XCTAssertFalse(fm.fileExists(atPath: work.appendingPathComponent("b").path))
        XCTAssertEqual(try read(work, "a"), "a+")
        XCTAssertEqual(try read(work, "prior"), "sibling")
        XCTAssertEqual(try read(owner, "a"), "a")
    }

    func testKeptEditRevertedToOriginalBySiblingRemainsOriginal() throws {
        let ws = try kept()
        let work = ws.rounds.workingDirectory(round)
        try put("a", "a", work)
        try ws.mergeTask(task, round: round, supplements: 1)
        XCTAssertEqual(try ws.merged(task, round: round), 1)
        XCTAssertEqual(try read(work, "a"), "a")
        XCTAssertEqual(try read(work, "b"), "b+")
        XCTAssertFalse(ws.tasks.isComplete(task))
    }

    func testSetAsideAdditionCanBeReplacedWithNewProposal() throws {
        let ws = try keptThenReducedB()
        let work = ws.rounds.workingDirectory(round)
        try put("revised", "b", ws.tasks.workingDirectory(task))
        try ws.mergeTask(task, round: round, supplements: 1)
        XCTAssertEqual(try ws.merged(task, round: round), 1)
        XCTAssertEqual(try read(work, "b"), "revised")
        XCTAssertEqual(try read(work, "prior"), "sibling")
        XCTAssertFalse(fm.fileExists(atPath: owner.appendingPathComponent("b").path))
    }

    func testInterruptedOtherWriteCannotReinstallSetAsideAddition() throws {
        let ws = try keptThenReducedB(includingC: true)
        let work = ws.rounds.workingDirectory(round)
        let draft = ws.tasks.workingDirectory(task)
        try put("revised", "c", draft)
        // Stop after installing c, before the round records the completed merge.
        try write(ws.tasks.stageDirectory(task).appendingPathComponent("write-back.json"), target: work,
                  rows: [["path": "c", "before": "", "after": draft.appendingPathComponent("c").path]])
        try put("revised", "c", work)
        for _ in 0..<2 {
            let reopened = try space(location)
            XCTAssertNotNil(try reopened.merged(task, round: round))
            XCTAssertEqual(try read(work, "c"), "revised")
            XCTAssertFalse(fm.fileExists(atPath: work.appendingPathComponent("b").path))
            XCTAssertEqual(try read(work, "prior"), "sibling")
            XCTAssertEqual(try read(owner, "a"), "a")
        }
    }
}

extension ProjectLimitRecoveryTests {
    private enum Revision { case unchanged, removeAddition, revertEdit, putBack, changeAgain }

    /// The task and the earlier work fit individually. An unfinished addition
    /// would exceed the budget. Only the installed paths were approved.
    private func completeKeptTask(_ revision: Revision) throws {
        try fm.createDirectory(at: owner.appendingPathComponent("kept"), withIntermediateDirectories: true)
        try put("original", "kept/keep.txt", owner)
        let ws = try space(location, files: 3)
        let destination = try ws.roundFolder(round, original: owner.path)
        let draft = try ws.taskFolder(task, round: round)
        for folder in [draft, destination] {
            try put("first", "a", folder)
            try put("added", "a.txt", folder)
            try fm.removeItem(at: folder.appendingPathComponent("kept/keep.txt"))
        }
        try put("sibling", "prior", destination)
        try put("uninstalled", "pending", draft)
        try put("{", "write-back.json", ws.tasks.stageDirectory(task))
        let recovery = handler(ws)
        let card = try XCTUnwrap(recovery.review())
        XCTAssertTrue(card.uncertain)
        XCTAssertEqual(Set(card.items.map(\.path)), ["a", "a.txt", "kept/keep.txt"])
        try recovery.resolve(card, action: .keep, indices: [])
        var plan = try XCTUnwrap(flow().plan)
        plan.tasks[0].addSupplement("Drop pending and revise")
        let merges = try FlowMergeRecovery(workspace: ws, round: plan.rounds[0]).restore(&plan, whole: true)
        XCTAssertEqual(merges.count, 1)
        for marker in merges { try marker.finish(in: ws.tasks) }
        XCTAssertEqual(try read(draft, "pending"), "uninstalled")
        try fm.removeItem(at: draft.appendingPathComponent("pending"))
        switch revision {
        case .unchanged: break
        case .removeAddition: try fm.removeItem(at: draft.appendingPathComponent("a.txt"))
        case .revertEdit: try put("a", "a", draft)
        case .putBack:
            // Make room for the restored file. Its directory may still exist.
            try fm.removeItem(at: draft.appendingPathComponent("a.txt"))
            try fm.createDirectory(at: draft.appendingPathComponent("kept"), withIntermediateDirectories: true)
            try put("original", "kept/keep.txt", draft)
        case .changeAgain: try put("new", "a.txt", draft)
        }
        try ws.mergeTask(task, round: round, supplements: 1)
        XCTAssertEqual(try ws.merged(task, round: round), 1)
        XCTAssertEqual(try read(owner, "a"), "a")
        XCTAssertEqual(try read(owner, "kept/keep.txt"), "original")
        XCTAssertFalse(fm.fileExists(atPath: owner.appendingPathComponent("a.txt").path))
        func verify(_ folder: URL) throws {
            XCTAssertEqual(try read(folder, "a"), revision == .revertEdit ? "a" : "first")
            XCTAssertEqual(try read(folder, "prior"), "sibling")
            XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("pending").path))
            if revision == .putBack || revision == .removeAddition {
                XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("a.txt").path))
            } else {
                XCTAssertEqual(try read(folder, "a.txt"), revision == .changeAgain ? "new" : "added")
            }
            if revision == .putBack { XCTAssertEqual(try read(folder, "kept/keep.txt"), "original") }
            else { XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("kept/keep.txt").path)) }
        }
        try verify(destination)
        try ws.acceptRound(round, original: owner.path, reported: ws.roundChanges(round))
        try verify(owner)
    }

    func testKeptUnchangedSurvivesAcceptance() throws { try completeKeptTask(.unchanged) }
    func testKeptAdditionDeletedBeforeAcceptance() throws { try completeKeptTask(.removeAddition) }
    func testKeptChangeRevertedBeforeAcceptance() throws { try completeKeptTask(.revertEdit) }
    func testKeptDeletionPutBackBeforeAcceptance() throws { try completeKeptTask(.putBack) }
    func testKeptAdditionEditedAgainBeforeAcceptance() throws { try completeKeptTask(.changeAgain) }

    func testRemovingKeptLargeFileCreditsCapacityBeforeInstallingTheRemainingFile() throws {
        // Scale MiB to bytes without changing the relative thresholds.
        try fm.removeItem(at: owner.appendingPathComponent("a"))
        let ws = try space(location, files: 5, bytes: 256)
        let target = try ws.roundFolder(round, original: owner.path)
        let draft = try ws.taskFolder(task, round: round)
        for folder in [draft, target] { try put(String(repeating: "A", count: 100), "a", folder) }
        try put(String(repeating: "B", count: 100), "b", draft)
        try put(String(repeating: "C", count: 100), "prior", target)
        try put("{", "write-back.json", ws.tasks.stageDirectory(task))
        let recovery = handler(ws)
        try recovery.resolve(XCTUnwrap(recovery.review()), action: .keep, indices: [])
        XCTAssertNil(try recovery.review())
        var plan = try XCTUnwrap(flow().plan)
        plan.tasks[0].addSupplement("Remove the first 100")
        let pending = try FlowMergeRecovery(workspace: ws, round: plan.rounds[0]).restore(&plan, whole: true)
        try XCTUnwrap(pending.first).finish(in: ws.tasks)
        try fm.removeItem(at: draft.appendingPathComponent("a"))
        try ws.mergeTask(task, round: round, supplements: 1)
        XCTAssertEqual(try ws.merged(task, round: round), 1)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: owner.path).isEmpty)
        try ws.acceptRound(round, original: owner.path, reported: ws.roundChanges(round))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: owner.path).sorted(), ["b", "prior"])
        XCTAssertEqual(try read(owner, "b"), String(repeating: "B", count: 100))
        XCTAssertEqual(try read(owner, "prior"), String(repeating: "C", count: 100))
    }
}

extension ProjectLimitRecoveryTests {
    func testBothTasksEditedKeptFileStillConflicts() throws {
        let ws = try kept()
        let target = ws.rounds.workingDirectory(round)
        let draft = ws.tasks.workingDirectory(task)
        try put("member revision", "b", draft)
        try put("sibling revision", "b", target)
        XCTAssertThrowsError(try ws.mergeTask(task, round: round)) {
            guard case WorkspaceError.conflict = $0 else { return XCTFail("Expected a conflict") }
        }
        XCTAssertNil(try ws.merged(task, round: round))
        XCTAssertEqual(try read(target, "b"), "sibling revision")
        XCTAssertEqual(try read(draft, "b"), "member revision")
    }

    func testConcurrentRevertDoesNotAuthorizeAnotherEdit() throws {
        let ws = try kept()
        let target = ws.rounds.workingDirectory(round)
        try put("different", "a", ws.tasks.workingDirectory(task))
        try put("a", "a", target)
        XCTAssertThrowsError(try ws.mergeTask(task, round: round)) {
            guard case WorkspaceError.conflict = $0 else { return XCTFail("Lost concurrent revert") }
        }
        XCTAssertNil(try ws.merged(task, round: round))
        XCTAssertEqual(try read(target, "a"), "a")
    }

    private func pendingReduction() throws -> (ProjectWorkspace, InterruptedTaskMerge) {
        let ws = try moved(), recovery = handler(ws)
        let work = ws.rounds.workingDirectory(round)
        try put("{", "write-back.json", ws.tasks.stageDirectory(task))
        try put("extra", "d", work)
        try recovery.resolve(XCTUnwrap(recovery.review()), action: .keep, indices: [])
        let smaller = try XCTUnwrap(recovery.review())
        let indices = try ["b", "d"].map { path in
            try XCTUnwrap(smaller.items.firstIndex { $0.path == path })
        }
        try recovery.resolve(smaller, action: .reduce, indices: indices)
        return (ws, try resume(ws))
    }

    private func resume(_ ws: ProjectWorkspace) throws -> InterruptedTaskMerge {
        var p = try XCTUnwrap(flow().plan)
        p.tasks[0].addSupplement("Finish c")
        let merges = try FlowMergeRecovery(workspace: ws, round: p.rounds[0]).restore(&p, whole: true)
        return try XCTUnwrap(merges.first)
    }

    private func restartAlignment(_ point: InterruptedTaskMerge.Alignment) throws {
        let (ws, merge) = try pendingReduction()
        var stopped = false
        XCTAssertThrowsError(try merge.finish(in: ws.tasks) { step in
            if point == step { stopped = true; throw CancellationError() }
        })
        XCTAssertTrue(stopped)
        XCTAssertTrue(ws.tasks.wasInterrupted(task))
        XCTAssertEqual(try read(ws.tasks.baselineDirectory(task), "a"), "a+")
        let draft = ws.tasks.workingDirectory(task)
        XCTAssertEqual(fm.fileExists(atPath: draft.appendingPathComponent("b").path), point == .baselineSaved)
        XCTAssertEqual(try read(draft, "c"), "c+")
        let reopened = try space(location)
        try resume(reopened).finish(in: reopened.tasks)
        XCTAssertFalse(reopened.tasks.wasInterrupted(task))
        XCTAssertEqual(try reopened.tasks.changes(id: task), [FileChange(path: "c", kind: .added)])
        try reopened.mergeTask(task, round: round, supplements: 1)
        try reopened.acceptRound(round, original: owner.path, reported: reopened.roundChanges(round))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: owner.path).sorted(), ["a", "c", "prior"])
    }

    func testRestartAfterBaselineBeforeDraft() throws { try restartAlignment(.baselineSaved) }
    func testRestartAfterDraftBeforeRetiringMarker() throws { try restartAlignment(.workSaved) }

    func testMarkerReplacementDuringAlignmentStopsBeforeUnlink() throws {
        let (ws, merge) = try pendingReduction()
        let folder = ws.tasks.stageDirectory(task)
        XCTAssertThrowsError(try merge.finish(in: ws.tasks) { step in
            if step == .workSaved { try put("other", "interrupted.json", folder) }
        })
        XCTAssertEqual(try read(folder, "interrupted.json"), "other")
    }

    func testAlignmentCannotRetireANewWriteBack() throws {
        let (ws, merge) = try pendingReduction()
        let folder = ws.tasks.stageDirectory(task)
        XCTAssertThrowsError(try merge.finish(in: ws.tasks) { step in
            if step == .workSaved { try put("other", "write-back.json", folder) }
        })
        XCTAssertEqual(try read(folder, "write-back.json"), "other")
        XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent("interrupted.json").path))
    }

    func testAlignmentUsesConfirmedDraftWhenSiblingHasAlreadyChangedTheRound() throws {
        let (ws, merge) = try pendingReduction()
        let work = ws.rounds.workingDirectory(round)
        try put("sibling", "a", work)
        try merge.finish(in: ws.tasks)
        XCTAssertFalse(ws.tasks.wasInterrupted(task))
        XCTAssertEqual(try read(ws.tasks.baselineDirectory(task), "a"), "a+")
        XCTAssertEqual(try read(ws.tasks.workingDirectory(task), "a"), "a+")
        XCTAssertEqual(try ws.tasks.changes(id: task), [FileChange(path: "c", kind: .added)])
        try ws.mergeTask(task, round: round, supplements: 1)
        XCTAssertEqual(try read(work, "a"), "sibling")
        XCTAssertEqual(try read(owner, "a"), "a")
        try ws.acceptRound(round, original: owner.path, reported: ws.roundChanges(round))
        XCTAssertEqual(try read(owner, "a"), "sibling")
    }

    func testKeptEmptyFileDeletedBySiblingOverflowsFileCountOnly() throws {
        let ws = try space(location, files: 1)
        let work = try ws.roundFolder(round, original: owner.path)
        let draft = try ws.taskFolder(task, round: round)
        try fm.removeItem(at: draft.appendingPathComponent("a"))
        try put("", "empty", draft)
        let file = draft.appendingPathComponent("empty")
        let kept = KeptTaskChanges(ws.tasks.stageDirectory(task), copies: ws.tasks.copies)
        let note = try kept.confirmation([.init(path: "empty", before: file, after: nil)])
        // A had kept "empty". B removed it and restored the original "a".
        // Both inventories fit, but using both in the baseline does not.
        XCTAssertThrowsError(try kept.align(note, task: task, tasks: ws.tasks, round: work,
                                              expand: { _ in XCTFail("No new decision") },
                                              checkpoint: { _ in XCTFail("Must not start writing") })) {
            guard let overlap = $0 as? KeptTaskChanges.Overlap else { return XCTFail("Expected a copy conflict") }
            XCTAssertEqual(overlap.paths, ["empty"])
            guard case .exceedsLimit = overlap.cause else { return XCTFail("Expected a file limit") }
        }
        XCTAssertEqual(try read(draft, "empty"), "")
        XCTAssertEqual(try read(ws.tasks.baselineDirectory(task), "a"), "a")
        XCTAssertEqual(try read(work, "a"), "a")
        XCTAssertEqual(try read(owner, "a"), "a")
    }

    func testAlignmentRefusesUnconfirmedMemberWhenSiblingChangedTheRound() throws {
        let ws = try space(location)
        let work = try ws.roundFolder(round, original: owner.path)
        let draft = try ws.taskFolder(task, round: round)
        let kept = KeptTaskChanges(ws.tasks.stageDirectory(task), copies: ws.tasks.copies)
        try put("saved", "a", draft)
        try put("kept", "b", draft)
        try put("kept", "b", work)
        let note = try kept.confirmation(["a", "b"].map {
            .init(path: $0, before: draft.appendingPathComponent($0), after: nil)
        })
        // The member reverts a to its starting bytes. There is no replacement for
        // a, so a later snapshot check cannot catch the stale approval. Without
        // the member check, b would be rebased and the marker could be retired.
        try put("other", "a", work)
        try put("a", "a", draft)
        XCTAssertThrowsError(try kept.align(note, task: task, tasks: ws.tasks, round: work,
                                            expand: { _ in XCTFail("No new decision") },
                                            checkpoint: { _ in XCTFail("Must not begin alignment") })) {
            guard case WorkspaceError.conflict(let paths) = $0 else { return XCTFail("Unexpected error: \($0)") }
            XCTAssertEqual(paths, ["a"])
        }
        XCTAssertEqual(try read(ws.tasks.baselineDirectory(task), "a"), "a")
        XCTAssertEqual(try read(work, "a"), "other")
        XCTAssertEqual(try read(draft, "a"), "a")
        XCTAssertFalse(fm.fileExists(atPath: ws.tasks.baselineDirectory(task).appendingPathComponent("b").path))
        XCTAssertEqual(try read(work, "b"), "kept")
        XCTAssertEqual(try read(draft, "b"), "kept")
        XCTAssertEqual(try read(owner, "a"), "a")
    }

    func testAlignmentRejectsTwoUnconfirmedVersionsBeforeRebasing() throws {
        let (ws, merge) = try pendingReduction()
        try put("sibling", "a", ws.rounds.workingDirectory(round))
        try put("not the approved draft", "a", ws.tasks.workingDirectory(task))
        XCTAssertThrowsError(try merge.finish(in: ws.tasks))
        XCTAssertTrue(ws.tasks.wasInterrupted(task))
        XCTAssertEqual(try read(ws.tasks.baselineDirectory(task), "a"), "a")
        XCTAssertEqual(try read(ws.rounds.workingDirectory(round), "a"), "sibling")
        XCTAssertEqual(try read(owner, "a"), "a")
    }

    func testSiblingCanReintroduceASetAsidePathWithoutAnOldAnswerOverwritingIt() throws {
        let (ws, merge) = try pendingReduction()
        let work = ws.rounds.workingDirectory(round)
        try put("new b", "b", work)
        try merge.finish(in: ws.tasks)
        try fm.removeItem(at: ws.tasks.workingDirectory(task).appendingPathComponent("c"))
        try ws.mergeTask(task, round: round, supplements: 1)
        XCTAssertEqual(try read(work, "b"), "new b")
        XCTAssertFalse(fm.fileExists(atPath: owner.appendingPathComponent("b").path))
        try ws.acceptRound(round, original: owner.path, reported: ws.roundChanges(round))
        XCTAssertEqual(try read(owner, "b"), "new b")
    }

    func testARecreatedSetAsideFileDoesNotFillTheOldBaselineAgain() throws {
        try fm.removeItem(at: owner.appendingPathComponent("a"))
        try put("zzz", "z", owner)
        let ws = try space(location, files: 5, bytes: 4)
        let work = try ws.roundFolder(round, original: owner.path)
        let draft = try ws.taskFolder(task, round: round)
        try fm.removeItem(at: draft.appendingPathComponent("z"))
        for folder in [draft, work] { try put("aaa", "a", folder) }
        // Even after the proposed deletion of z, the untouched sibling
        // and the new a would require five bytes.
        try put("pp", "prior", work)
        try put("{", "write-back.json", ws.tasks.stageDirectory(task))
        let recovery = handler(ws)
        let keep = try XCTUnwrap(recovery.review())
        XCTAssertTrue(keep.uncertain)
        try recovery.resolve(keep, action: .keep, indices: [])
        let shrink = try XCTUnwrap(recovery.review())
        XCTAssertEqual(shrink.items.map(\.path), ["a", "prior"])
        try recovery.resolve(shrink, action: .reduce, indices: [0, 1])
        try put("x", "a", work)
        let next = try space(location, files: 5, bytes: 4)
        try resume(next).finish(in: next.tasks)
        XCTAssertEqual(try next.tasks.changes(id: task), [FileChange(path: "z", kind: .deleted)])
        try next.mergeTask(task, round: round, supplements: 1)
        XCTAssertEqual(try read(work, "a"), "x")
        XCTAssertEqual(try read(owner, "z"), "zzz")
        XCTAssertEqual(try read(shrink.backup, "before-0"), "aaa")
        try next.acceptRound(round, original: owner.path, reported: next.roundChanges(round))
        XCTAssertEqual(try read(owner, "a"), "x")
        XCTAssertFalse(fm.fileExists(atPath: owner.appendingPathComponent("z").path))
    }

    func testAConfirmedDeletionDoesNotEraseTheFileRecreatedByAnotherTask() throws {
        let ws = try moved(), recovery = handler(ws)
        let draft = ws.tasks.workingDirectory(task)
        let target = ws.rounds.workingDirectory(round)
        for folder in [draft, target] { try fm.removeItem(at: folder.appendingPathComponent("a")) }
        try put("y", "y", target)
        try put("{", "write-back.json", ws.tasks.stageDirectory(task))
        let review = try XCTUnwrap(recovery.review())
        try recovery.resolve(review, action: .keep, indices: [])
        try fm.removeItem(at: target.appendingPathComponent("y"))
        try put("new a", "a", target)
        try resume(ws).finish(in: ws.tasks)
        XCTAssertFalse(fm.fileExists(atPath: ws.tasks.baselineDirectory(task).appendingPathComponent("a").path))
        try fm.removeItem(at: draft.appendingPathComponent("c"))
        try ws.mergeTask(task, round: round, supplements: 1)
        XCTAssertEqual(try read(target, "a"), "new a")
        XCTAssertEqual(try read(owner, "a"), "a")
    }

    func testReductionDoesNotReplaceRevisedDraft() throws {
        let (ws, merge) = try pendingReduction()
        try put("new", "b", ws.tasks.workingDirectory(task))
        try merge.finish(in: ws.tasks)
        XCTAssertEqual(try read(ws.tasks.workingDirectory(task), "b"), "new")
        XCTAssertFalse(fm.fileExists(atPath: ws.tasks.baselineDirectory(task).appendingPathComponent("b").path))
    }

    func testChangingDraftDuringAlignmentPreventsRemoval() throws {
        let (ws, merge) = try pendingReduction()
        let draft = ws.tasks.workingDirectory(task)
        XCTAssertThrowsError(try merge.finish(in: ws.tasks) { step in
            if step == .baselineSaved { try put("new", "b", draft) }
        })
        XCTAssertEqual(try read(draft, "b"), "new")
        XCTAssertTrue(ws.tasks.wasInterrupted(task))
        try resume(ws).finish(in: ws.tasks)
        XCTAssertEqual(try read(draft, "b"), "new")
    }
}

extension ProjectLimitRecoveryTests {
    /// Both tasks started with y and z. B freed space before A installed a.
    /// The owner sets aside b, not a. A still intends to remove z.
    private func siblingFreedRoom(smallerFile: Bool = false) throws -> ProjectWorkspace {
        try fm.removeItem(at: owner.appendingPathComponent("a"))
        try put("yyy", "y", owner)
        try put("z", "z", owner)
        let ws = try space(location, files: smallerFile ? 5 : 2, bytes: smallerFile ? 4 : 500)
        let target = try ws.roundFolder(round, original: owner.path)
        let draft = try ws.taskFolder(task, round: round)
        if smallerFile { try put("y", "y", target) }
        else { try fm.removeItem(at: target.appendingPathComponent("y")) }
        try put(smallerFile ? "bb" : "b", "b", target)
        try fm.removeItem(at: draft.appendingPathComponent("z"))
        for folder in [draft, target] { try put("a", "a", folder) }
        try put("{", "write-back.json", ws.tasks.stageDirectory(task))
        let recovery = handler(ws)
        let card = try XCTUnwrap(recovery.review())
        XCTAssertEqual(card.items.map(\.path), ["a"])
        try recovery.resolve(card, action: .keep, indices: [])
        let next = try XCTUnwrap(recovery.review())
        let index = try XCTUnwrap(next.items.firstIndex { $0.path == "b" })
        try recovery.resolve(next, action: .reduce, indices: [index])
        XCTAssertNil(try recovery.review())
        return ws
    }

    func testKeptAdditionFitsAfterSiblingFreedAnUntouchedFile() throws {
        let ws = try siblingFreedRoom()
        try resume(ws).finish(in: ws.tasks)
        XCTAssertEqual(try ws.tasks.changes(id: task), [FileChange(path: "z", kind: .deleted)])
        try ws.mergeTask(task, round: round, supplements: 1)
        XCTAssertEqual(try read(owner, "y"), "yyy")
        XCTAssertEqual(try read(owner, "z"), "z")
        try ws.acceptRound(round, original: owner.path, reported: ws.roundChanges(round))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: owner.path), ["a"])
        XCTAssertEqual(try read(owner, "a"), "a")
    }

    func testSiblingReductionCanRestartBetweenBaselineAndDraft() throws {
        let ws = try siblingFreedRoom(smallerFile: true)
        var stopped = false
        XCTAssertThrowsError(try resume(ws).finish(in: ws.tasks) { phase in
            if phase == .baselineSaved { stopped = true; throw CancellationError() }
        })
        XCTAssertTrue(stopped)
        XCTAssertEqual(try read(ws.tasks.baselineDirectory(task), "y"), "y")
        XCTAssertEqual(try read(ws.tasks.workingDirectory(task), "y"), "yyy")
        let reopened = try space(location, files: 5, bytes: 4)
        try resume(reopened).finish(in: reopened.tasks)
        XCTAssertEqual(try reopened.tasks.changes(id: task), [FileChange(path: "z", kind: .deleted)])
        try reopened.mergeTask(task, round: round, supplements: 1)
        try reopened.acceptRound(round, original: owner.path, reported: reopened.roundChanges(round))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: owner.path).sorted(), ["a", "y"])
        XCTAssertEqual(try read(owner, "y"), "y")
    }

    func testCapacityDoesNotAuthorizeRemovingANewDraft() throws {
        let ws = try siblingFreedRoom()
        let draft = ws.tasks.workingDirectory(task)
        try put("edited", "y", draft)
        XCTAssertThrowsError(try resume(ws).finish(in: ws.tasks))
        XCTAssertTrue(ws.tasks.wasInterrupted(task))
        XCTAssertEqual(try read(ws.tasks.baselineDirectory(task), "y"), "yyy")
        XCTAssertEqual(try read(draft, "y"), "edited")
        XCTAssertEqual(try read(owner, "y"), "yyy")
    }

    func testRestartBetweenDecreasesAndIncreasesNeverSeesAnOversizedBaseline() throws {
        let ws = try siblingFreedRoom(smallerFile: true)
        let base = ws.tasks.baselineDirectory(task)
        var interrupted = false
        XCTAssertThrowsError(try resume(ws).finish(in: ws.tasks) { step in
            guard step == .baselineReduced else { return }
            interrupted = true
            XCTAssertEqual(try self.read(base, "y"), "y")
            XCTAssertFalse(self.fm.fileExists(atPath: base.appendingPathComponent("a").path))
            XCTAssertNoThrow(try ws.tasks.inventory(base))
            throw CancellationError()
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertTrue(interrupted)
        XCTAssertTrue(ws.tasks.wasInterrupted(task))
        let reopened = try space(location, files: 5, bytes: 4)
        try resume(reopened).finish(in: reopened.tasks)
        XCTAssertEqual(try reopened.tasks.changes(id: task), [FileChange(path: "z", kind: .deleted)])
        try reopened.mergeTask(task, round: round, supplements: 1)
        XCTAssertEqual(try read(owner, "y"), "yyy")
        try reopened.acceptRound(round, original: owner.path, reported: reopened.roundChanges(round))
        XCTAssertEqual(try read(owner, "y"), "y")
        XCTAssertEqual(try read(owner, "a"), "a")
    }
}

extension ProjectLimitRecoveryTests {
    private func reducedOverlappingDeletion() throws -> ProjectWorkspace {
        try fm.removeItem(at: owner.appendingPathComponent("a"))
        try put("z", "z", owner)
        let ws = try space(location, files: 5, bytes: 4)
        let work = try ws.roundFolder(round, original: owner.path)
        try put("zzz", "z", work)
        let draft = try ws.taskFolder(task, round: round)
        try fm.removeItem(at: draft.appendingPathComponent("z"))
        for folder in [work, draft] { try put("aaa", "a", folder) }
        try put("pp", "prior", work)
        try put("{", "write-back.json", ws.tasks.stageDirectory(task))
        let recovery = handler(ws)
        let keep = try XCTUnwrap(recovery.review())
        XCTAssertTrue(keep.uncertain)
        try recovery.resolve(keep, action: .keep, indices: [])
        let shrink = try XCTUnwrap(recovery.review())
        XCTAssertEqual(shrink.items.map(\.path), ["a", "prior", "z"])
        try recovery.resolve(shrink, action: .reduce, indices: [1, 2])
        XCTAssertNil(try recovery.review())
        return ws
    }

    func testOtherTasksCanStartWhileAnOverlappingDeletionIsWaiting() throws {
        let ws = try reducedOverlappingDeletion()
        var p = try XCTUnwrap(flow().plan)
        let active = FlowMergeRecovery(workspace: ws, round: p.rounds[0])
        let waiting = try active.restore(&p, whole: true)
        for item in waiting { try item.finish(in: ws.tasks) }
        XCTAssertTrue(ws.tasks.wasInterrupted(task))
        XCTAssertEqual(p.tasks[0].status, .failed)
        XCTAssertEqual(try read(ws.tasks.baselineDirectory(task), "z"), "zzz")
        XCTAssertFalse(fm.fileExists(atPath: ws.tasks.workingDirectory(task).appendingPathComponent("z").path))
        XCTAssertEqual(try read(ws.rounds.workingDirectory(round), "z"), "z")
        XCTAssertEqual(try read(owner, "z"), "z")
    }
}
