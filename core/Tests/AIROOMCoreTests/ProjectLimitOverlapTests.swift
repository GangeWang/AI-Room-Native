import Foundation
import XCTest
@testable import AIROOMCore

@MainActor
final class ProjectLimitOverlapTests: ProjectFlowBenchCase {
    private let fm = FileManager.default
    private let prompt = "Keep the restored file and the current round."
    private let path = "z-overlap.txt"

    private struct Case {
        let bench: Bench
        let workspace: ProjectWorkspace
        let round: FlowRound
        let task: UUID
        let backups: URL
        var marker: URL { workspace.tasks.stageDirectory(task).appendingPathComponent("interrupted.json") }
    }

    /// The original and both copies fit four bytes after the owner's reduction.
    /// Rebasing the three kept bytes on top of the old three-byte deletion does not.
    private func overlap(previousTask: Bool = false) throws -> Case {
        let source = try makeSource()
        try write("", to: source.appendingPathComponent("sample.txt"))
        try write("", to: source.appendingPathComponent("pending.txt"))
        try write("z", to: source.appendingPathComponent(path))
        let state = try FailingState(root: root.appendingPathComponent("state", isDirectory: true))
        let store = try XCTUnwrap(state.persistence)
        var flow = ProjectFlow(title: "Overlapping deletion", folder: source.path, members: [.claude, .codex])
        flow.step = .executing
        flow.lead = .claude
        flow.paused = true
        var round = FlowRound(key: "r", title: "Round", goal: "Edit")
        round.status = .executing
        var earlier = FlowTask(key: "first", roundKey: "r", title: "First", member: .claude, goal: "Expand")
        earlier.status = .done
        var task = FlowTask(key: "edit", roundKey: "r", title: "Edit", member: .codex, goal: "Revise")
        task.status = .running
        task.addSupplement(prompt)
        flow.plan = FlowPlan(objective: "QA", scope: "", deliverables: [], acceptance: [],
                             rounds: [round], tasks: previousTask ? [earlier, task] : [task])
        state.archive.projectFlows = [flow]
        let runner = ScriptedRunner()
        let b = Bench(id: flow.id, state: state, runner: runner, flows: coordinator(state, runner), source: source)
        let ws = try limitedWorkspace(b, files: 5, bytes: 4)
        let work = try ws.roundFolder(round.id, original: source.path)
        try write("zzz", to: work.appendingPathComponent(path))
        let draft = try ws.taskFolder(task.id, round: round.id)
        try fm.removeItem(at: draft.appendingPathComponent(path))
        try write("p", to: draft.appendingPathComponent("pending.txt"))
        for folder in [draft, work] { try write("aaa", to: folder.appendingPathComponent("a")) }
        try write("pp", to: work.appendingPathComponent("prior"))
        try write("{", to: ws.tasks.stageDirectory(task.id).appendingPathComponent("write-back.json"))

        let recovery = ProjectLimitRecovery(flow: flow, workspace: ws, root: store.root)
        let keep = try XCTUnwrap(recovery.review())
        XCTAssertTrue(keep.uncertain)
        XCTAssertEqual(keep.items.map(\.path), ["a"])
        try recovery.resolve(keep, action: .keep, indices: [])
        let shrink = try XCTUnwrap(recovery.review())
        XCTAssertEqual(shrink.items.map(\.path), ["a", "prior", path])
        try recovery.resolve(shrink, action: .reduce, indices: [1, 2])
        XCTAssertNil(try recovery.review())
        return Case(bench: b, workspace: ws, round: round, task: task.id,
                    backups: store.root.appendingPathComponent("round-recovery", isDirectory: true))
    }

    /// Exercise the coordinator's recovery checkpoint with the four-byte workspace.
    /// The next real Continue below opens the same directories with ordinary limits.
    private func checkpoint(_ c: Case) throws -> InterruptedTaskMerge {
        let b = c.bench
        var plan = try XCTUnwrap(b.flow.plan)
        let merges = try FlowMergeRecovery(workspace: c.workspace, round: c.round).restore(&plan, whole: true)
        XCTAssertEqual(merges.count, 1)
        XCTAssertEqual(plan.tasks.last?.status, .fixing)
        XCTAssertEqual(plan.tasks.last?.unsentSupplements, [prompt])
        b.state.archive.projectFlows[0].plan = plan
        XCTAssertTrue(b.state.persistConfirmed())
        return try XCTUnwrap(merges.first)
    }

    private func finish(_ c: Case, merge: InterruptedTaskMerge, stopAfterSave: Bool = false) throws {
        let b = c.bench
        var calls = 0
        defer { XCTAssertEqual(calls, 1) }
        try merge.finish(in: c.workspace.tasks, onOverlap: { [self] task, files in
            calls += 1
            XCTAssertEqual(task, c.task)
            XCTAssertEqual(files, [path])
            XCTAssertTrue(exists(c.marker))
            try b.flows.preserveOverlappingTask(b.id, round: c.round.id, task: task, files: files, in: c.workspace)
            XCTAssertEqual(b.state.saves.last?.projectFlows.first?.plan?.tasks.last?.status, .failed)
            XCTAssertTrue(exists(c.marker), "The decision must reach storage before removing the marker")
            if stopAfterSave { throw CancellationError() }
        })
    }

    private func checkCopies(_ c: Case) throws {
        let draft = c.workspace.tasks.workingDirectory(c.task)
        let base = c.workspace.tasks.baselineDirectory(c.task)
        let work = c.workspace.rounds.workingDirectory(c.round.id)
        XCTAssertEqual(try Data(contentsOf: base.appendingPathComponent(path)), Data("zzz".utf8))
        XCTAssertFalse(exists(base.appendingPathComponent("a")))
        XCTAssertFalse(exists(draft.appendingPathComponent(path)))
        XCTAssertEqual(try Data(contentsOf: draft.appendingPathComponent("a")), Data("aaa".utf8))
        XCTAssertEqual(try Data(contentsOf: draft.appendingPathComponent("pending.txt")), Data("p".utf8))
        XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent(path)), Data("z".utf8))
        XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("a")), Data("aaa".utf8))
        XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("pending.txt")), Data())
        XCTAssertEqual(c.bench.text(path), "z")
        XCTAssertNil(c.bench.text("a"))
        XCTAssertTrue(c.bench.runner.requests.isEmpty)
    }

    private struct Index: Decodable {
        struct Row: Decodable {
            let path: String
            let saved, replacement: String?
        }
        let project, round, task: UUID
        let files: [Row]
    }

    private func checkBackup(_ folder: URL, for c: Case) throws {
        let data = try Data(contentsOf: folder.appendingPathComponent("files.json"))
        let index = try JSONDecoder().decode(Index.self, from: data)
        XCTAssertEqual(index.project, c.bench.id)
        XCTAssertEqual(index.round, c.round.id)
        XCTAssertEqual(index.task, c.task)
        XCTAssertTrue(exists(folder.appendingPathComponent("complete")))
        XCTAssertEqual(index.files.map(\.path).sorted(), ["a", "pending.txt", "sample.txt", path])
        let draft = ["a": "aaa", "pending.txt": "p", "sample.txt": ""]
        let baseline = ["pending.txt": "", path: "zzz"]
        for (i, item) in index.files.enumerated() {
            XCTAssertEqual(item.saved, draft[item.path] == nil ? nil : "before-\(i)")
            XCTAssertEqual(item.replacement, baseline[item.path] == nil ? nil : "after-\(i)")
            if let value = draft[item.path] {
                XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("before-\(i)")), Data(value.utf8))
            }
            if let value = baseline[item.path] {
                XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("after-\(i)")), Data(value.utf8))
            }
        }
    }

    private func reopen(_ b: Bench) throws -> ProjectFlowCoordinator {
        let store = try XCTUnwrap(b.state.persistence)
        try store.save(XCTUnwrap(b.state.saves.last))
        b.state.archive = try store.load()
        return coordinator(b.state, b.runner)
    }

    private func stopBeforeUnlink(_ c: Case) throws {
        let merge = try checkpoint(c)
        XCTAssertThrowsError(try finish(c, merge: merge, stopAfterSave: true)) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertTrue(exists(c.marker))
    }

    private func retry(_ c: Case, stopAfterSave: Bool = false, rejectingSave: Bool = false) async throws {
        let b = c.bench
        let old = Set(try fm.contentsOfDirectory(atPath: c.backups.path))
        if rejectingSave { try refuse(c, save: true) }
        if stopAfterSave { try stopBeforeUnlink(c) }
        else { try finish(c, merge: checkpoint(c)) }
        try checkCopies(c)
        XCTAssertEqual(c.workspace.tasks.wasInterrupted(c.task), stopAfterSave)
        let added = Set(try fm.contentsOfDirectory(atPath: c.backups.path)).subtracting(old)
        XCTAssertEqual(added.count, 1)
        let folder = c.backups.appendingPathComponent(try XCTUnwrap(added.first), isDirectory: true)
        try checkBackup(folder, for: c)
        let flows = try reopen(b)
        let saved = try XCTUnwrap(b.flow.plan?.tasks.last)
        XCTAssertEqual(saved.status, .failed)
        XCTAssertNil(saved.failedAt)
        XCTAssertNotNil(saved.retryOnCurrentRound)
        if stopAfterSave {
            XCTAssertEqual(saved.retryOnCurrentRound, try DeskRecovery.journalSnapshot(c.marker).revision.digest)
        }
        XCTAssertEqual(saved.unsentSupplements, [prompt])
        let message = try XCTUnwrap(saved.error)
        XCTAssertTrue(message.contains(path))
        XCTAssertTrue(message.contains(folder.path))
        XCTAssertTrue(b.runner.requests.isEmpty)
        let restored = path
        b.runner.script = { request in
            guard request.access == .stagedWrite else { return "FIXTURE-REPORT" }
            XCTAssertEqual(request.agent, .codex)
            let fresh = URL(fileURLWithPath: request.settings.workspacePath)
            XCTAssertEqual(try Data(contentsOf: fresh.appendingPathComponent(restored)), Data("z".utf8))
            XCTAssertEqual(try Data(contentsOf: fresh.appendingPathComponent("a")), Data("aaa".utf8))
            XCTAssertEqual(try Data(contentsOf: fresh.appendingPathComponent("pending.txt")), Data())
            return "Keep the round unchanged."
        }
        flows.resume(b.id)
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, 1)
        XCTAssertEqual(writes(b, prompt), 1)
        XCTAssertEqual(b.flow.step, .acceptance)
        XCTAssertNil(b.flow.plan?.tasks.last?.retryOnCurrentRound)
        XCTAssertFalse(c.workspace.tasks.wasInterrupted(c.task))
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: c.backups.path)), old.union(added))
        XCTAssertEqual(try flows.roundChanges(b.id), [FileChange(path: "a", kind: .added)])
        XCTAssertNil(b.text("a"))
        try await acceptAll(b, flows)
        XCTAssertEqual(b.text("a"), "aaa")
        XCTAssertEqual(b.text(path), "z")
        XCTAssertEqual(b.text("pending.txt"), "")
        try checkBackup(folder, for: c)
    }

    func testSingleTaskReopensOnKeptRoundOnlyAfterAnotherContinue() async throws {
        try await retry(overlap())
    }

    func testRetryWithCompletedSiblingNeverReappliesThePendingDeletion() async throws {
        try await retry(overlap(previousTask: true))
    }

    func testRestartAfterSaveBeforeUnlinkDoesNotBackupOrReuseTheOldDraftAgain() async throws {
        try await retry(overlap(), stopAfterSave: true)
    }

    func testNewCopyDisownsPriorReceiptBeforeTheMemberReplies() async throws {
        let c = try overlap()
        try stopBeforeUnlink(c)
        let b = c.bench
        let flows = try reopen(b)
        let old = try DeskRecovery.journalSnapshot(c.marker).revision.digest
        XCTAssertFalse(old.isEmpty)
        XCTAssertEqual(b.flow.plan?.tasks.last?.retryOnCurrentRound, old)
        let state = b.state
        b.runner.script = { request in
            guard request.access == .stagedWrite else { return "FIXTURE-REPORT" }
            // Successful completion clears the field again, hiding a stale
            // receipt if the check is made only after the task finishes.
            let receipt = await MainActor.run { state.archive.projectFlows.first?.plan?.tasks.last?.retryOnCurrentRound }
            XCTAssertEqual(receipt, Data())
            throw CocoaError(.fileWriteUnknown)
        }
        flows.resume(b.id)
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, 1)
        XCTAssertFalse(exists(c.marker))
        let saved = try XCTUnwrap(state.saves.last?.projectFlows.first?.plan?.tasks.last)
        XCTAssertEqual(saved.status, .failed)
        XCTAssertEqual(saved.retryOnCurrentRound, Data())
    }

    func testSavedRetryDoesNotRetireAnotherMarker() async throws {
        let c = try overlap()
        try stopBeforeUnlink(c)
        let b = c.bench
        _ = try reopen(b)
        // A distinct, well-formed journal with the same paths is still a different decision.
        var other = try Data(contentsOf: c.marker)
        other.append(0x20)
        try other.write(to: c.marker)
        var plan = try XCTUnwrap(b.flow.plan)
        XCTAssertNotEqual(plan.tasks[0].retryOnCurrentRound, try DeskRecovery.journalSnapshot(c.marker).revision.digest)
        FlowMergeRecovery.resume(&plan.tasks[0], in: c.workspace)
        let recovery = FlowMergeRecovery(workspace: c.workspace, round: c.round)
        let merges = try recovery.restore(&plan, whole: true)
        XCTAssertEqual(plan.tasks[0].status, .fixing)
        let merge = try XCTUnwrap(merges.first)
        XCTAssertThrowsError(try merge.finish(in: c.workspace.tasks, onOverlap: { task, files in
            XCTAssertEqual(task, c.task)
            XCTAssertEqual(files, [self.path])
            throw CancellationError()
        })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try Data(contentsOf: c.marker), other)
        try checkCopies(c)
    }

    private func refuse(_ c: Case, save: Bool) throws {
        let b = c.bench
        let merge = try checkpoint(c)
        let previous = b.flow
        let marker = try Data(contentsOf: c.marker)
        let moved = root.appendingPathComponent("earlier-backups")
        let blocker = c.backups.deletingLastPathComponent().appendingPathComponent("round-recovery", isDirectory: false)
        if save {
            b.state.failsToSave = true
        } else {
            try fm.moveItem(at: c.backups, to: moved)
            try Data("occupied".utf8).write(to: blocker, options: .withoutOverwriting)
        }
        XCTAssertThrowsError(try finish(c, merge: merge))
        if save {
            b.state.failsToSave = false
        } else {
            XCTAssertEqual(try Data(contentsOf: blocker), Data("occupied".utf8))
            try fm.removeItem(at: blocker)
            try fm.moveItem(at: moved, to: c.backups)
        }
        XCTAssertEqual(b.flow, previous)
        XCTAssertEqual(b.state.saves.last?.projectFlows.first, previous)
        XCTAssertEqual(try Data(contentsOf: c.marker), marker)
        try checkCopies(c)
        _ = try reopen(b)
        XCTAssertEqual(b.flow.plan?.tasks.last?.status, .fixing)
        XCTAssertEqual(try Data(contentsOf: c.marker), marker)
        try checkCopies(c)
    }

    func testBackupFailureLeavesOriginalDraftAndDecisionRetryable() async throws {
        let c = try overlap()
        try refuse(c, save: false)
        try await retry(c)
    }

    func testRejectedCheckpointLeavesOriginalDraftAndDecisionRetryable() async throws {
        try await retry(overlap(), rejectingSave: true)
    }

    /// B shrinks a kept file and restores z to the size it had when A
    /// started. The draft and round fit, but rebasing A would require six
    /// bytes. There is no untouched decrease left to carry into both copies.
    private func siblingShrankKeptFile() throws -> Case {
        let c = try overlap(previousTask: true)
        let work = c.workspace.rounds.workingDirectory(c.round.id)
        try write("a", to: work.appendingPathComponent("a"))
        try write("zzz", to: work.appendingPathComponent(path))
        XCTAssertEqual(try c.workspace.rounds.inventory(work).count, 4)
        return c
    }

    func testOversizedConfirmedStartingPointWaitsWithoutBlockingSibling() async throws {
        let c = try siblingShrankKeptFile()
        let merge = try checkpoint(c)
        let waiting = try XCTUnwrap(merge.awaitingSupplement)
        let marker = try Data(contentsOf: c.marker)
        try waiting.finish(in: c.workspace.tasks, onOverlap: { _, _ in XCTFail("No new input") })
        XCTAssertEqual(try Data(contentsOf: c.marker), marker)
        XCTAssertFalse(exists(c.workspace.tasks.baselineDirectory(c.task).appendingPathComponent("a")))
        XCTAssertTrue(c.bench.runner.requests.isEmpty)
    }

    func testOversizedConfirmedStartingPointProtectsDraftAndRestartsOnlyAfterContinue() async throws {
        let c = try siblingShrankKeptFile()
        let b = c.bench
        let merge = try checkpoint(c)
        let work = c.workspace.rounds.workingDirectory(c.round.id)
        let old = Set(try fm.contentsOfDirectory(atPath: c.backups.path))
        try merge.finish(in: c.workspace.tasks, onOverlap: { task, paths in
            XCTAssertEqual(paths, ["a"])
            try b.flows.preserveOverlappingTask(b.id, round: c.round.id, task: task, files: paths, in: c.workspace)
        })
        XCTAssertEqual(b.flow.plan?.tasks.last?.status, .failed)
        XCTAssertEqual(b.flow.plan?.tasks.last?.unsentSupplements, [prompt])
        XCTAssertTrue(b.runner.requests.isEmpty)
        let added = Set(try fm.contentsOfDirectory(atPath: c.backups.path)).subtracting(old)
        XCTAssertEqual(added.count, 1)
        try checkBackup(c.backups.appendingPathComponent(XCTUnwrap(added.first)), for: c)
        let flows = try reopen(b)
        let key = path
        b.runner.script = { request in
            guard request.access == .stagedWrite else { return "FIXTURE-REPORT" }
            let fresh = URL(fileURLWithPath: request.settings.workspacePath)
            XCTAssertEqual(try Data(contentsOf: fresh.appendingPathComponent("a")), Data("a".utf8))
            XCTAssertEqual(try Data(contentsOf: fresh.appendingPathComponent(key)), Data("zzz".utf8))
            try Data("new".utf8).write(to: fresh.appendingPathComponent("pending.txt"))
            return "New edit"
        }
        flows.resume(b.id)
        try await waitUntil { !running }
        XCTAssertEqual(writes(b, prompt), 1)
        XCTAssertEqual(b.flow.step, .acceptance)
        XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("pending.txt")), Data("new".utf8))
        XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent(path)), Data("zzz".utf8))
        XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("a")), Data("a".utf8))
        XCTAssertNil(b.text("a"))
        XCTAssertEqual(b.text(path), "z")
    }

    func testSavingTheSameConflictAfterARejectedCheckpointDoesNotDuplicateBackups() async throws {
        let c = try overlap()
        try refuse(c, save: true)
        let old = Set(try fm.contentsOfDirectory(atPath: c.backups.path))
        try finish(c, merge: checkpoint(c))
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: c.backups.path)), old)
        XCTAssertFalse(exists(c.marker))
        XCTAssertEqual(c.bench.flow.plan?.tasks.last?.status, .failed)
    }

    private func backupAfterRejection(_ c: Case) throws -> URL {
        let old = Set(try fm.contentsOfDirectory(atPath: c.backups.path))
        try refuse(c, save: true)
        let added = Set(try fm.contentsOfDirectory(atPath: c.backups.path)).subtracting(old)
        XCTAssertEqual(added.count, 1)
        let folder = c.backups.appendingPathComponent(try XCTUnwrap(added.first), isDirectory: true)
        try checkBackup(folder, for: c)
        return folder
    }

    func testDamagedTaskArchiveCannotReplaceTheLiveDraft() async throws {
        let c = try overlap()
        let retained = try backupAfterRejection(c)
        let file = retained.appendingPathComponent("before-1")
        try write("q", to: file)
        try await retry(c)
        XCTAssertEqual(try Data(contentsOf: file), Data("q".utf8))
    }

    func testMissingCompletionMarkerRequiresAnotherFullBackup() async throws {
        let c = try overlap()
        let retained = try backupAfterRejection(c)
        let marker = retained.appendingPathComponent("complete")
        try fm.removeItem(at: marker)
        try await retry(c)
        XCTAssertFalse(exists(marker))
    }

    func testSameLengthDraftEditAfterRejectionRequiresFreshBackup() async throws {
        let c = try overlap()
        let retained = try backupAfterRejection(c)
        try write("q", to: c.workspace.tasks.workingDirectory(c.task).appendingPathComponent("pending.txt"))
        let old = Set(try fm.contentsOfDirectory(atPath: c.backups.path))
        try finish(c, merge: checkpoint(c))
        let added = Set(try fm.contentsOfDirectory(atPath: c.backups.path)).subtracting(old)
        XCTAssertEqual(added.count, 1)
        let fresh = c.backups.appendingPathComponent(try XCTUnwrap(added.first), isDirectory: true)
        XCTAssertEqual(try Data(contentsOf: fresh.appendingPathComponent("before-1")), Data("q".utf8))
        try checkBackup(retained, for: c)
    }

    func testWrongTaskInIndexDoesNotCountAsBackup() async throws {
        let c = try overlap()
        let retained = try backupAfterRejection(c)
        let index = retained.appendingPathComponent("files.json")
        let old = try String(contentsOf: index, encoding: .utf8)
        let other = old.replacingOccurrences(of: c.task.uuidString, with: UUID().uuidString)
        XCTAssertNotEqual(old, other)
        try write(other, to: index)
        try await retry(c)
        XCTAssertEqual(try String(contentsOf: index, encoding: .utf8), other)
    }
}
