import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

@MainActor
final class ProjectLimitGuardTests: ProjectFlowBenchCase {
    private struct Attempt {
        let bench: Bench
        let workspace: ProjectWorkspace
        let round, task: UUID
        let work, mark, journal: URL
    }

    /// A finished sibling is present. The second member already has a private copy.
    private func attempt() async throws -> Attempt {
        let b = try await atAcceptance()
        var flow = b.flow
        flow.step = .executing
        flow.paused = true
        flow.plan?.rounds[0].status = .executing
        let round = try XCTUnwrap(flow.activeRound)
        var task = FlowTask(key: "add", roundKey: round.key, title: "Add", member: .codex, goal: "Add a note")
        task.status = .fixing
        flow.plan?.tasks.append(task)
        b.state.archive.projectFlows[0] = flow
        let ws = try limitedWorkspace(b)
        let work = try ws.taskFolder(task.id, round: round.id)
        try Data("Note".utf8).write(to: work.appendingPathComponent("new.txt"))
        return Attempt(bench: b, workspace: ws, round: round.id, task: task.id, work: work,
                       mark: ws.mergeMark(task.id, round: round.id),
                       journal: ws.tasks.stageDirectory(task.id).appendingPathComponent("write-back.json"))
    }

    private func recover(_ contents: String) async throws {
        let a = try await attempt(), b = a.bench
        try Data().write(to: a.journal)
        try Data(contents.utf8).write(to: a.mark)
        let writes = b.runner.requests.filter { $0.access == .stagedWrite }.count
        XCTAssertNil(try b.flows.reviewRoundLimit(b.id))
        XCTAssertEqual(try Data(contentsOf: a.mark), Data(contents.utf8))
        XCTAssertTrue(exists(a.journal))
        b.flows.resume(b.id)
        try await waitUntil { !running }
        XCTAssertEqual(b.flow.step, .acceptance)
        XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, writes)
        XCTAssertEqual(try a.workspace.merged(a.task, round: a.round), 0)
        XCTAssertNil(b.text("new.txt"))
        try await acceptAll(b)
        XCTAssertEqual(b.text("new.txt"), "Note")
        XCTAssertEqual(b.text("sample.txt"), "Changed")
    }

    func testEmptyReceiptRechecksTheCopyThroughAcceptance() async throws { try await recover("") }
    func testTruncatedReceiptRechecksTheCopyThroughAcceptance() async throws { try await recover("{") }
    func testMalformedCountRechecksTheCopyThroughAcceptance() async throws { try await recover("\n0") }

    func testUnreadableReceiptRemainsAnError() async throws {
        let a = try await attempt()
        try Data().write(to: a.journal)
        try FileManager.default.createDirectory(at: a.mark, withIntermediateDirectories: false)
        XCTAssertThrowsError(try a.bench.flows.reviewRoundLimit(a.bench.id))
        XCTAssertTrue(exists(a.journal))
        XCTAssertTrue(exists(a.mark))
        XCTAssertTrue(exists(a.work.appendingPathComponent("new.txt")))
        XCTAssertNil(a.bench.text("new.txt"))
    }

    func testInvalidReceiptCannotBypassTheOwnersReduction() async throws {
        let a = try await attempt(), ws = try limitedWorkspace(a.bench, files: 3)
        let work = ws.rounds.workingDirectory(a.round)
        try Data("Note".utf8).write(to: work.appendingPathComponent("new.txt"))
        try Data("Other".utf8).write(to: work.appendingPathComponent("prior.txt"))
        try Data("{".utf8).write(to: a.mark)
        try Data().write(to: a.journal)
        let recovery = ProjectLimitRecovery(flow: a.bench.flow, workspace: ws, root: root)
        let keep = try XCTUnwrap(recovery.review())
        XCTAssertTrue(keep.uncertain)
        try recovery.resolve(keep, action: .keep, indices: [])
        let shrink = try XCTUnwrap(recovery.review())
        let index = try XCTUnwrap(shrink.items.firstIndex { $0.path == "new.txt" })
        try recovery.resolve(shrink, action: .reduce, indices: [index])
        var plan = try XCTUnwrap(a.bench.flow.plan)
        plan.tasks[1].addSupplement("Keep the earlier work")
        let resumed = try FlowMergeRecovery(workspace: ws, round: plan.rounds[0]).restore(&plan, whole: true)
        XCTAssertEqual(resumed.count, 1)
        for marker in resumed { try marker.finish(in: ws.tasks) }
        try ws.mergeTask(a.task, round: a.round, supplements: 1)
        try ws.acceptRound(a.round, original: a.bench.source.path, reported: ws.roundChanges(a.round))
        XCTAssertNil(a.bench.text("new.txt"))
        XCTAssertEqual(a.bench.text("prior.txt"), "Other")
        XCTAssertEqual(try Data(contentsOf: shrink.backup.appendingPathComponent("before-0")), Data("Note".utf8))
    }

    func testDirectResumeCannotDispatchOnAnOversizedRound() async throws {
        let a = try await attempt(), b = a.bench
        let extra = a.workspace.rounds.workingDirectory(a.round).appendingPathComponent("large.bin")
        try Data([0]).write(to: extra)
        let file = try FileHandle(forWritingTo: extra)
        try file.truncate(atOffset: UInt64(a.workspace.rounds.maximumBytes))
        try file.close()
        let writes = b.runner.requests.filter { $0.access == .stagedWrite }.count
        b.flows.resume(b.id)  // Deliberately skip the desktop's question.
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, writes)
        XCTAssertEqual(b.flow.step, .executing)
        XCTAssertTrue(b.flow.paused)
        XCTAssertTrue(exists(extra))
        XCTAssertTrue(exists(a.work.appendingPathComponent("new.txt")))
        XCTAssertNil(b.text("new.txt"))
        XCTAssertNil(b.text("large.bin"))
        try FileManager.default.removeItem(at: extra)
        b.flows.resume(b.id)
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, writes + 1)
        XCTAssertEqual(b.flow.step, .acceptance)
    }

    private func oversized(_ a: Attempt) throws -> (ProjectWorkspace, URL) {
        let ws = try limitedWorkspace(a.bench, files: 3)
        let work = ws.rounds.workingDirectory(a.round)
        for name in ["one", "two"] { try Data(name.utf8).write(to: work.appendingPathComponent(name)) }
        return (ws, work)
    }

    func testReductionRechecksUnselectedFilesAfterBackup() async throws {
        let a = try await attempt()
        let (ws, work) = try oversized(a)
        let other = work.appendingPathComponent("two")
        let recovery = ProjectLimitRecovery(flow: a.bench.flow, workspace: ws, root: root) {
            // The selected file is unchanged. Preflighting only that file cannot detect this.
            try Data("new".utf8).write(to: other)
        }
        let review = try XCTUnwrap(recovery.review())
        let index = try XCTUnwrap(review.items.firstIndex { $0.path == "one" })
        XCTAssertThrowsError(try recovery.resolve(review, action: .reduce, indices: [index])) {
            guard case WorkspaceError.invalidPhase = $0 else { return XCTFail("Unexpected \($0)") }
        }
        XCTAssertTrue(exists(review.backup.appendingPathComponent("complete")))
        XCTAssertEqual(try Data(contentsOf: other), Data("new".utf8))
        XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("one")), Data("one".utf8))
        XCTAssertNil(a.bench.text("one"))
    }

    func testReplacingThePendingJournalBlocksSettlement() async throws {
        let a = try await attempt()
        let work = a.workspace.rounds.workingDirectory(a.round)
        let file = work.appendingPathComponent("new.txt")
        try Data("Note".utf8).write(to: file)
        let stage = a.workspace.tasks.stageDirectory(a.task)
        try Data().write(to: a.journal)
        let pending = try XCTUnwrap(InterruptedTaskMerge.Pending.inspect(
            stage: stage, work: work, undo: [.init(path: "new.txt", before: file, after: nil)]))
        XCTAssertFalse(pending.automatic)
        try Data("later".utf8).write(to: a.journal, options: .atomic)
        XCTAssertThrowsError(try pending.settle(copies: a.workspace.tasks.copies, keeping: nil) {
            XCTFail("An answer to the older question reached the write step")
        }) {
            guard case WorkspaceError.invalidPhase = $0 else { return XCTFail("Unexpected \($0)") }
        }
        XCTAssertEqual(try Data(contentsOf: a.journal), Data("later".utf8))
        XCTAssertFalse(exists(stage.appendingPathComponent("interrupted.json")))
        XCTAssertEqual(try Data(contentsOf: file), Data("Note".utf8))
    }

    func testRoundWithPendingWriteBackCannotBeReduced() async throws {
        let a = try await attempt()
        let (ws, work) = try oversized(a)
        let recovery = ProjectLimitRecovery(flow: a.bench.flow, workspace: ws, root: root)
        let review = try XCTUnwrap(recovery.review())
        let journal = ws.rounds.stageDirectory(a.round).appendingPathComponent("write-back.json")
        try Data("Pending".utf8).write(to: journal)
        XCTAssertThrowsError(try recovery.review()) {
            guard case WorkspaceError.recoveryRequired = $0 else { return XCTFail("Unexpected \($0)") }
        }
        XCTAssertThrowsError(try recovery.resolve(review, action: .reduce, indices: [0]))
        XCTAssertFalse(exists(review.backup))
        XCTAssertEqual(try Data(contentsOf: journal), Data("Pending".utf8))
        XCTAssertTrue(exists(work.appendingPathComponent("one")))
    }

    func testOtherRoundWriteBackBlocksTheCoordinator() async throws {
        let a = try await attempt(), b = a.bench
        let other = UUID()
        _ = try a.workspace.roundFolder(other, original: b.source.path)
        let journal = a.workspace.rounds.stageDirectory(other).appendingPathComponent("write-back.json")
        try Data("other round".utf8).write(to: journal)
        XCTAssertThrowsError(try b.flows.reviewRoundLimit(b.id)) {
            guard case WorkspaceError.recoveryRequired = $0 else { return XCTFail("Unexpected \($0)") }
        }
        XCTAssertEqual(try Data(contentsOf: journal), Data("other round".utf8))
    }

    func testRunningProjectOrRoomBlocksLimitReview() async throws {
        let b = try await attempt().bench
        XCTAssertNil(try b.flows.reviewRoundLimit(b.id))
        activity.flowRunning = true
        XCTAssertThrowsError(try b.flows.reviewRoundLimit(b.id))
        activity.flowRunning = false
        activity.roomRunning = true
        XCTAssertThrowsError(try b.flows.reviewRoundLimit(b.id))
        activity.roomRunning = false
        XCTAssertNil(try b.flows.reviewRoundLimit(b.id))
    }

    func testReportingRoundCanStillReduceItsCopy() async throws {
        let a = try await attempt()
        let (ws, work) = try oversized(a)
        var flow = a.bench.flow
        flow.plan?.rounds[0].status = .checking
        flow.plan?.tasks.removeLast()
        let recovery = ProjectLimitRecovery(flow: flow, workspace: ws, root: root)
        let review = try XCTUnwrap(recovery.review())
        let index = try XCTUnwrap(review.items.firstIndex { $0.path == "two" })
        try recovery.resolve(review, action: .reduce, indices: [index])
        XCTAssertNil(try recovery.review())
        XCTAssertTrue(exists(work.appendingPathComponent("one")))
        XCTAssertFalse(exists(work.appendingPathComponent("two")))
        XCTAssertEqual(try Data(contentsOf: review.backup.appendingPathComponent("before-0")), Data("two".utf8))
        XCTAssertNil(a.bench.text("one"))
    }
}
