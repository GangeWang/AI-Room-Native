import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

@MainActor
final class ProjectMergeLimitTests: ProjectFlowBenchCase {
    private struct Copies {
        let workspace: ProjectWorkspace
        let round, first, second: UUID
        let owner, work, a, b: URL
    }

    private func put(_ text: String, _ name: String, in folder: URL) throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(name))
    }

    /// Both tasks start from the same original. Tiny budgets keep the
    /// exact-boundary tests fast on all three supported filesystems.
    private func copies(files: Int = 3, bytes: Int64 = 10) throws -> Copies {
        let owner = try makeSource()
        try put("ab", "sample.txt", in: owner)
        func staging(_ name: String) throws -> WorkspaceStaging {
            try WorkspaceStaging(storage: root.appendingPathComponent(name, isDirectory: true), maximumFiles: files, maximumBytes: bytes)
        }
        let space = try ProjectWorkspace(rounds: staging("rounds"), tasks: staging("tasks"))
        let round = UUID(), first = UUID(), second = UUID()
        let work = try space.roundFolder(round, original: owner.path)
        return try Copies(workspace: space, round: round, first: first, second: second, owner: owner, work: work,
                          a: space.taskFolder(first, round: round), b: space.taskFolder(second, round: round))
    }

    private func expectLimit<T>(_ operation: @autoclosure () throws -> T, line: UInt = #line) {
        XCTAssertThrowsError(try operation(), line: line) { error in
            guard case WorkspaceError.exceedsLimit = error else { return XCTFail("Unexpected refusal: \(error)", line: line) }
        }
    }

    func testCountStopsBeforeTheSecondTaskWritesAndTheFirstCanBeAccepted() async throws {
        let c = try copies(), ws = c.workspace
        try put("1", "one.txt", in: c.a)
        try put("2", "two.txt", in: c.a)
        try put("3", "three.txt", in: c.b)
        try put("xx", "sample.txt", in: c.b)
        XCTAssertEqual(try ws.tasks.changes(id: c.second).count, 2)
        let first = try ws.mergeTask(c.first, round: c.round)
        XCTAssertEqual(first.count, 2)
        let file = c.work.appendingPathComponent("sample.txt")
        let identity = try XCTUnwrap(TransactionFiles().entry(at: file))
        for _ in 0..<2 {
            expectLimit(try ws.mergeTask(c.second, round: c.round))
            XCTAssertEqual(try TransactionFiles().entry(at: file), identity)
            XCTAssertEqual(try Data(contentsOf: file), Data("ab".utf8))
            XCTAssertEqual(try ws.roundChanges(c.round), first)
            XCTAssertEqual(try ws.merged(c.first, round: c.round), 0)
            XCTAssertNil(try ws.merged(c.second, round: c.round))
            XCTAssertNotNil(ws.existingTaskFolder(c.second))
            XCTAssertFalse(ws.tasks.wasInterrupted(c.second))
            XCTAssertFalse(exists(c.owner.appendingPathComponent("one.txt")))
        }
        try ws.acceptRound(c.round, original: c.owner.path, reported: first)
        XCTAssertEqual(try Data(contentsOf: c.owner.appendingPathComponent("one.txt")), Data("1".utf8))
        XCTAssertEqual(try Data(contentsOf: c.owner.appendingPathComponent("two.txt")), Data("2".utf8))
        XCTAssertFalse(exists(c.owner.appendingPathComponent("three.txt")))
        XCTAssertTrue(exists(c.b.appendingPathComponent("three.txt")))
    }

    func testBytesChargeTheReplacementAndRetryAtTheExactLimit() async throws {
        let c = try copies(), ws = c.workspace
        try put("12345", "first.txt", in: c.a)
        try put("中文", "sample.txt", in: c.b)
        try ws.mergeTask(c.first, round: c.round)
        expectLimit(try ws.mergeTask(c.second, round: c.round))
        XCTAssertEqual(try ws.roundChanges(c.round).map(\.path), ["first.txt"])
        XCTAssertEqual(try Data(contentsOf: c.b.appendingPathComponent("sample.txt")), Data("中文".utf8))
        try put("abcde", "sample.txt", in: c.b)
        try ws.mergeTask(c.second, round: c.round)
        XCTAssertEqual(try ws.roundChanges(c.round).map(\.path), ["first.txt", "sample.txt"])
        XCTAssertNil(ws.existingTaskFolder(c.second))
    }

    func testDeletionGivesBackBothBudgetsAndGeneratedFilesDoNotCount() async throws {
        let c = try copies(files: 2, bytes: 5), ws = c.workspace
        try put("123", "first.txt", in: c.a)
        try ws.mergeTask(c.first, round: c.round)
        try FileManager.default.removeItem(at: c.b.appendingPathComponent("sample.txt"))
        // The addition sorts before the deletion.
        try put("xy", "added.txt", in: c.b)
        let generated = c.work.appendingPathComponent(".build")
        try FileManager.default.createDirectory(at: generated, withIntermediateDirectories: false)
        try put("this is generated", "ignored.txt", in: generated)
        try ws.mergeTask(c.second, round: c.round)
        let changes = try ws.roundChanges(c.round)
        XCTAssertEqual(changes.map(\.path), ["added.txt", "first.txt", "sample.txt"])
        XCTAssertEqual(changes.last?.kind, .deleted)
    }

    func testAnInterruptedMergeCannotBypassTheBudgetOrWriteAReceipt() async throws {
        let c = try copies(files: 2), ws = c.workspace
        try put("1", "first.txt", in: c.a)
        try put("2", "second.txt", in: c.b)
        try ws.mergeTask(c.first, round: c.round)
        let stage = ws.tasks.stageDirectory(c.second)
        try put("{}", "write-back.json", in: stage)
        expectLimit(try ws.merged(c.second, round: c.round))
        XCTAssertTrue(ws.tasks.wasInterrupted(c.second))
        XCTAssertEqual(try ws.roundChanges(c.round).map(\.path), ["first.txt"])
        XCTAssertTrue(exists(c.b.appendingPathComponent("second.txt")))
        try FileManager.default.removeItem(at: c.b.appendingPathComponent("second.txt"))
        try put("X", "sample.txt", in: c.b)
        XCTAssertEqual(try ws.merged(c.second, round: c.round), 0)
        XCTAssertEqual(try ws.roundChanges(c.round).map(\.path), ["first.txt", "sample.txt"])
        XCTAssertFalse(ws.tasks.wasInterrupted(c.second))
    }

    func testAnOldOversizedCopyHasNoReadableListEvenForAnEmptyTask() async throws {
        let c = try copies(files: 1), ws = c.workspace
        XCTAssertTrue(try ws.roundChanges(c.round).isEmpty)
        try put("x", "other.txt", in: c.work)
        expectLimit(try ws.roundChanges(c.round))
        expectLimit(try ws.mergeTask(c.second, round: c.round))
        XCTAssertNil(try ws.merged(c.second, round: c.round))
        XCTAssertNotNil(ws.existingTaskFolder(c.second))
        try FileManager.default.removeItem(at: c.work.appendingPathComponent("other.txt"))
        XCTAssertTrue(try ws.roundChanges(c.round).isEmpty)
        XCTAssertTrue(try ws.mergeTask(c.second, round: c.round).isEmpty)
    }

    func testOnlyASafePartialCopyCanBeReplacedAndItsReportCannotAuthorizeWriting() async throws {
        let c = try copies(), ws = c.workspace
        let stage = ws.rounds.stageDirectory(c.round)
        let baseline = ws.rounds.baselineDirectory(c.round)
        var report = FlowRound(id: c.round, key: "one", title: "Review", goal: "Edit")
        report.status = .awaitingAcceptance
        report.changes = [FileChange(path: "sample.txt", kind: .modified)]
        func prepare() throws {
            try ws.rounds.prepareForReopening(id: c.round, source: c.owner) { _ in XCTFail("Not eligible for replacement") }
        }
        try put("C", "sample.txt", in: c.work)
        XCTAssertThrowsError(try prepare())
        try FileManager.default.removeItem(at: baseline)
        XCTAssertEqual(try ws.changesForReview(report), report.changes)
        XCTAssertThrowsError(try ws.acceptRound(c.round, original: c.owner.path, reported: report.changes))
        XCTAssertEqual(try Data(contentsOf: c.owner.appendingPathComponent("sample.txt")), Data("ab".utf8))
        try put("bad", "baseline", in: stage)
        XCTAssertThrowsError(try ws.changesForReview(report))
        XCTAssertThrowsError(try prepare())
        XCTAssertEqual(try Data(contentsOf: baseline), Data("bad".utf8))
        try FileManager.default.removeItem(at: baseline)
        try put("pending", "write-back.json", in: stage)
        XCTAssertThrowsError(try ws.changesForReview(report)) { error in
            guard case WorkspaceError.recoveryRequired = error else { return XCTFail("Expected write recovery") }
        }
        XCTAssertThrowsError(try prepare())
        XCTAssertEqual(try Data(contentsOf: stage.appendingPathComponent("write-back.json")), Data("pending".utf8))
        XCTAssertEqual(try Data(contentsOf: c.work.appendingPathComponent("sample.txt")), Data("C".utf8))
    }

    func testTransactionRemnantsAloneCannotStandInForAnEmptyReport() async throws {
        let c = try copies(), ws = c.workspace
        let stage = ws.rounds.stageDirectory(c.round)
        var report = FlowRound(id: c.round, key: "one", title: "Review", goal: "Edit")
        report.status = .awaitingAcceptance
        try FileManager.default.removeItem(at: ws.rounds.baselineDirectory(c.round))
        try FileManager.default.removeItem(at: c.work)
        try put("pending", "next", in: stage)
        XCTAssertThrowsError(try ws.changesForReview(report)) { error in
            guard case WorkspaceError.missing = error else { return XCTFail("Expected missing round") }
        }
        XCTAssertThrowsError(try ws.rounds.prepareForReopening(id: c.round, source: c.owner) { _ in
            XCTFail("Unidentified remnants must not be replaced")
        })
        XCTAssertEqual(try Data(contentsOf: stage.appendingPathComponent("next")), Data("pending".utf8))
        try put("", "preparing", in: stage)
        XCTAssertEqual(try ws.changesForReview(report), [])
    }

    func testAnUnfinishedReplacementKeepsTheReportForRetryButCannotBeWritten() async throws {
        let c = try copies(), ws = c.workspace
        var report = FlowRound(id: c.round, key: "one", title: "Original edit", goal: "Edit")
        report.status = .awaitingAcceptance
        report.changes = [FileChange(path: "sample.txt", kind: .modified)]
        let directory = ws.rounds.stageDirectory(c.round)
        try put("", "preparing", in: directory)
        XCTAssertEqual(try ws.changesForReview(report), report.changes)
        XCTAssertThrowsError(try ws.roundChanges(c.round))
        XCTAssertThrowsError(try ws.acceptRound(c.round, original: c.owner.path, reported: report.changes))
        XCTAssertEqual(try Data(contentsOf: c.owner.appendingPathComponent("sample.txt")), Data("ab".utf8))
        report.status = .executing
        XCTAssertThrowsError(try ws.changesForReview(report))
        report.status = .awaitingAcceptance
        let saved = report.changes
        report.changes = []
        XCTAssertEqual(try ws.changesForReview(report), [])
        report.changes = saved
        try put("{}", "write-back.json", in: directory)
        XCTAssertThrowsError(try ws.changesForReview(report)) { error in
            guard case WorkspaceError.recoveryRequired = error else { return XCTFail("Expected write recovery") }
        }
    }

    #if os(macOS)
    /// Change a different file once, immediately after the task's new file
    /// appears. The transaction must roll back only the task it owns.
    private final class GrowingRound: FileManager {
        var onRead: ((URL) throws -> Void)?

        override func contentsOfDirectory(at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?,
                                          options mask: DirectoryEnumerationOptions = []) throws -> [URL] {
            try onRead?(url)
            return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
        }
    }

    func testAnExternalChangeAfterPreflightRollsBackJustThisTask() async throws {
        let manager = GrowingRound()
        let rounds = try WorkspaceStaging(storage: root.appendingPathComponent("rounds", isDirectory: true),
                                          maximumBytes: 4, copies: WorkspaceCopies(manager: manager))
        let ws = try ProjectWorkspace(rounds: rounds, tasks: WorkspaceStaging(storage: root.appendingPathComponent("tasks", isDirectory: true)))
        let owner = try makeSource(), id = UUID(), task = UUID()
        try put("ab", "sample.txt", in: owner)
        let work = try ws.roundFolder(id, original: owner.path)
        let pending = try ws.taskFolder(task, round: id)
        try put("x", "new.txt", in: pending)
        let added = work.appendingPathComponent("new.txt")
        let edited = work.appendingPathComponent("sample.txt")
        var grew = false
        manager.onRead = { folder in
            if folder.path == work.path, !grew, FileManager.default.fileExists(atPath: added.path) {
                grew = true
                try Data("1234".utf8).write(to: edited)
            }
        }
        expectLimit(try ws.mergeTask(task, round: id))
        XCTAssertTrue(grew)
        XCTAssertFalse(exists(added))
        XCTAssertEqual(try Data(contentsOf: edited), Data("1234".utf8))
        XCTAssertTrue(exists(pending.appendingPathComponent("new.txt")))
        XCTAssertNil(try ws.merged(task, round: id))
        XCTAssertFalse(ws.tasks.wasInterrupted(task))
    }
    #endif

    func testSupplementAfterAnOversizedMergeContinuesOnTheRetainedTaskCopy() async throws {
        let bench = try await atAcceptance()
        let ws = try limitedWorkspace(bench, files: 3)
        var flow = bench.flow
        flow.step = .executing
        flow.plan?.rounds[0].status = .executing
        let round = try XCTUnwrap(flow.activeRound)
        var extra = FlowTask(key: "extra", roundKey: round.key, title: "Extra", member: .codex, goal: "Add a note")
        extra.status = .fixing
        flow.plan?.tasks.append(extra)
        bench.state.archive.projectFlows[0] = flow
        let stage = try ws.taskFolder(extra.id, round: round.id)
        try put("Earlier", "first.txt", in: ws.rounds.workingDirectory(round.id))
        let earlier = bench.runner.script
        bench.runner.script = { request in
            guard request.access == .stagedWrite else { return try await earlier(request) }
            let task = URL(fileURLWithPath: request.settings.workspacePath)
            let file = task.appendingPathComponent("extra.txt")
            if request.prompt.contains("Reduce fixture 478") {
                XCTAssertEqual(try Data(contentsOf: file), Data("Pending".utf8))
                try FileManager.default.removeItem(at: file)
                try Data("Narrowed".utf8).write(to: task.appendingPathComponent("sample.txt"))
            } else {
                try Data("Pending".utf8).write(to: file)
            }
            return "Updated the fixture."
        }
        let services = ProjectFlowServices(runner: bench.runner, workspace: root, quotaWaits: RecordingQuotaWaits(), activity: activity)
        let runner = FlowTaskRunner(context: ProjectFlowContext(state: bench.state, services: services))
        do {
            try await runner.run(bench.id, taskID: extra.id, round: round, workspace: ws)
            XCTFail("The other task took the last slot.")
        } catch {
            XCTAssertEqual(error.localizedDescription, FailureNote.roundTooLarge.text())
        }
        let paused = try XCTUnwrap(bench.flow.plan?.tasks.last)
        XCTAssertEqual(paused.status, .failed)
        XCTAssertEqual(paused.failedAt, .fixing)
        XCTAssertTrue(exists(stage.appendingPathComponent("extra.txt")))
        XCTAssertEqual(bench.flow.plan?.tasks.first?.status, .done)
        XCTAssertTrue(bench.flows.supplementTask(bench.id, member: .codex, text: "Reduce fixture 478"))
        bench.flows.resume(bench.id)
        try await waitUntil { !running && bench.flow.step == .acceptance }
        XCTAssertEqual(bench.runner.requests.filter { $0.access == .stagedWrite }.count, 3)
        try await acceptAll(bench)
        XCTAssertEqual(bench.text("first.txt"), "Earlier")
        XCTAssertEqual(bench.text("sample.txt"), "Narrowed")
        XCTAssertNil(bench.text("extra.txt"))
    }
}
