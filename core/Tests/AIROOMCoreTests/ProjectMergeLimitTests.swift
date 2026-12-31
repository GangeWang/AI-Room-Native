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

    /// Resume through the public coordinator so B really is dispatched after A has failed.
    /// A keeps its original task copy while the shared round changes under it.
    private func overlappingTasks(sameChange: Bool, installed: Bool = true) async throws {
        let b = try await atAcceptance()
        let space = try limitedWorkspace(b)
        var flow = b.flow
        flow.step = .executing
        flow.paused = true
        flow.plan?.rounds[0].status = .executing
        let round = try XCTUnwrap(flow.activeRound)
        var a = FlowTask(key: "A", roundKey: round.key, title: "First", member: .codex, goal: "Apply A")
        var later = FlowTask(key: "B", roundKey: round.key, title: "Second", member: .codex, goal: "Apply B")
        a.status = .running
        a.files = ["sample.txt", "shared.txt", "kept/keep.txt"]
        later.files = a.files
        flow.plan?.tasks.append(contentsOf: [a, later])
        b.state.archive.projectFlows[0] = flow
        let work = try space.taskFolder(a.id, round: round.id)
        let target = space.rounds.workingDirectory(round.id)
        let stage = space.tasks.stageDirectory(a.id), baseline = space.tasks.baselineDirectory(a.id)
        let large = work.appendingPathComponent("oversize.bin")
        for (file, size) in [(large, 255), (target.appendingPathComponent("prior.bin"), 2)] {
            try Data([65]).write(to: file)
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: UInt64(size) * 1024 * 1024)
            try handle.close()
        }
        let paths = sameChange ? ["shared.txt", "kept/keep.txt"] : ["sample.txt"]
        for folder in installed ? [work, target] : [work] {
            if sameChange {
                try put("Same", "shared.txt", in: folder)
                try FileManager.default.removeItem(at: folder.appendingPathComponent("kept/keep.txt"))
            } else {
                try put("A", "sample.txt", in: folder)
            }
        }
        let edits = (paths + ["oversize.bin"]).map {
            ["path": $0, "before": exists(baseline.appendingPathComponent($0)) ? baseline.appendingPathComponent($0).path : "",
             "after": exists(work.appendingPathComponent($0)) ? work.appendingPathComponent($0).path : ""]
        }
        try JSONSerialization.data(withJSONObject: ["destination": target.path, "edits": edits])
            .write(to: stage.appendingPathComponent("write-back.json"))
        let previous = b.runner.script, prompt = "Narrow A only"
        let initial = b.runner.requests.filter { $0.access == .stagedWrite }.count
        b.runner.script = { request in
            guard request.access == .stagedWrite else { return try await previous(request) }
            let folder = URL(fileURLWithPath: request.settings.workspacePath)
            if request.prompt.contains(prompt) {
                XCTAssertTrue(FileManager.default.fileExists(atPath: large.path))
                try Data("Small".utf8).write(to: folder.appendingPathComponent("oversize.bin"))
                if sameChange {
                    try FileManager.default.removeItem(at: folder.appendingPathComponent("shared.txt"))
                    try Data("Kept".utf8).write(to: folder.appendingPathComponent("kept/keep.txt"))
                } else {
                    try Data("Changed".utf8).write(to: folder.appendingPathComponent("sample.txt"))
                }
            } else if sameChange {
                try Data("Same".utf8).write(to: folder.appendingPathComponent("shared.txt"))
                try FileManager.default.removeItem(at: folder.appendingPathComponent("kept/keep.txt"))
            } else {
                try Data("B".utf8).write(to: folder.appendingPathComponent("sample.txt"))
            }
            return "Updated the fixture."
        }
        func verifyB(line: UInt = #line) throws {
            XCTAssertEqual(b.flow.plan?.tasks.last?.status, .done, line: line)
            if sameChange {
                XCTAssertTrue(exists(target.appendingPathComponent("shared.txt")), line: line)
                XCTAssertFalse(exists(target.appendingPathComponent("kept/keep.txt")), line: line)
            } else {
                XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("sample.txt")), Data("B".utf8), line: line)
            }
            XCTAssertEqual(b.text("sample.txt"), "Original fixture", line: line)
            XCTAssertEqual(b.text("kept/keep.txt"), "Kept", line: line)
            XCTAssertNil(b.text("shared.txt"), line: line)
        }
        for _ in 0..<2 {
            let resumed = coordinator(b.state, b.runner)
            resumed.resume(b.id)
            try await waitUntil { !running }
            try verifyB()
            XCTAssertEqual(b.flow.plan?.tasks.first(where: { $0.id == a.id })?.status, .failed)
            XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, initial + 1)
            let saved = try XCTUnwrap(b.state.saves.last)
            b.state.archive = try JSONDecoder().decode(SavedState.self, from: JSONEncoder().encode(saved))
        }
        XCTAssertTrue(b.flows.supplementTask(b.id, member: .codex, text: prompt))
        b.flows.resume(b.id)
        try await waitUntil { !running }
        try verifyB()
        XCTAssertEqual(writes(b, prompt), 1)
        XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, initial + 2)
        XCTAssertEqual(b.flow.step, .acceptance)
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("oversize.bin")), Data("Small".utf8))
        guard b.flow.step == .acceptance else { return }
        try await acceptAll(b)
        XCTAssertEqual(b.text("sample.txt"), sameChange ? "Changed" : "B")
        XCTAssertEqual(b.text("shared.txt"), sameChange ? "Same" : nil)
        XCTAssertEqual(b.text("kept/keep.txt"), sameChange ? nil : "Kept")
    }

    func testAnotherTasksDifferentEditCannotBlockTheSupplementAfterRestart() async throws {
        try await overlappingTasks(sameChange: false)
    }

    func testAnotherTasksIdenticalAdditionAndDeletionSurviveRepeatedContinue() async throws {
        try await overlappingTasks(sameChange: true)
    }

    func testEvenAnInterruptionBeforeTheFirstWriteCannotUndoTheNextTask() async throws {
        try await overlappingTasks(sameChange: true, installed: false)
    }

    private typealias Entry = [String: String]

    private func writeLog(_ url: URL, to destination: URL, _ edits: [Entry]) throws {
        try JSONSerialization.data(withJSONObject: ["destination": destination.path, "edits": edits]).write(to: url)
    }

    /// Replace either file with identical bytes but a new identity. A digest alone
    /// must not authorize overwriting the replacement or unlinking the newer log.
    private func interruptedPublication(at point: InterruptedTaskMerge.Checkpoint, failWrite: Bool = false,
                                        replacePublished: Bool = false) throws {
        let c = try copies(), stage = c.workspace.tasks.stageDirectory(c.second)
        let marker = stage.appendingPathComponent("interrupted.json")
        let next = stage.appendingPathComponent("write-back.json")
        let edits = ["one", "two"].map { ["path": $0, "before": "", "after": c.b.appendingPathComponent($0).path] }
        try writeLog(marker, to: c.work, [edits[0]])
        try writeLog(next, to: c.work, [edits[1]])
        let first = try Data(contentsOf: marker), second = try Data(contentsOf: next)
        let names = try FileManager.default.contentsOfDirectory(atPath: stage.path).sorted()
        var observed = false
        var replacement: DeskRecovery.JournalRevision?
        let change = point == .combined || (point == .verified && !replacePublished) ? next : marker
        XCTAssertThrowsError(try InterruptedTaskMerge.prepareRetry(in: stage, destination: c.work, copies: WorkspaceCopies()) { step in
            guard step == point else { return }
            observed = true
            if failWrite { throw CocoaError(.fileWriteNoPermission) }
            let alternate = stage.appendingPathComponent("alternate")
            try WorkspaceDirectory.writeJournal(Data(contentsOf: change), to: alternate)
            try FilePublication.publish(alternate, to: change)
            replacement = try DeskRecovery.journalSnapshot(change).revision
        }) { error in
            if failWrite {
                XCTAssertEqual((error as? CocoaError)?.code, .fileWriteNoPermission)
            } else if case WorkspaceError.recoveryRequired = error {
                return
            } else {
                XCTFail("Unexpected refusal: \(error)")
            }
        }
        XCTAssertTrue(observed)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: stage.path).sorted(), names)
        if let replacement { XCTAssertEqual(try DeskRecovery.journalSnapshot(change).revision, replacement) }
        XCTAssertEqual(try Data(contentsOf: next), second)
        if point == .combined || point == .staged {
            XCTAssertEqual(try Data(contentsOf: marker), first)
        } else {
            let log = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: marker)) as? [String: Any])
            XCTAssertEqual(log["edits"] as? [Entry], edits)
        }
        try InterruptedTaskMerge.prepareRetry(in: stage, destination: c.work, copies: WorkspaceCopies())
        XCTAssertFalse(exists(next))
        let log = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: marker)) as? [String: Any])
        XCTAssertEqual(log["edits"] as? [Entry], edits)
    }

    func testReplacedNewerLogStopsPublicationBeforeWriting() async throws {
        try interruptedPublication(at: .combined)
    }

    func testReplacedMarkerStopsPublicationOfStagedUnion() async throws {
        try interruptedPublication(at: .staged)
    }

    func testReplacementImmediatelyAfterPublicationKeepsNewerLog() async throws {
        try interruptedPublication(at: .published)
    }

    func testReplacedNewerLogSurvivesVerifiedPublication() async throws {
        try interruptedPublication(at: .verified)
    }

    func testVerifiedMarkerCannotBeSwappedBeforeUnlinkingNewerLog() async throws {
        try interruptedPublication(at: .verified, replacePublished: true)
    }

    func testFailedPublicationRemovesOnlyThePrivateTemporaryFile() async throws {
        try interruptedPublication(at: .staged, failWrite: true)
    }

    func testUnreadableAndUnsafeEntriesAreNotMistakenForTruncatedJSON() async throws {
        let c = try copies(), ws = c.workspace
        try put("new", "sample.txt", in: c.b)
        let stage = ws.tasks.stageDirectory(c.second)
        let pending = stage.appendingPathComponent("write-back.json")
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: false)
        XCTAssertThrowsError(try ws.merged(c.second, round: c.round))
        XCTAssertTrue(exists(pending))
        XCTAssertEqual(try Data(contentsOf: c.work.appendingPathComponent("sample.txt")), Data("ab".utf8))
    }

    func testIncompatibleSourcesSurviveRepeatedCommitFailuresThenResume() async throws {
        let c = try copies(), ws = c.workspace
        let stage = ws.tasks.stageDirectory(c.second)
        let first = stage.appendingPathComponent("interrupted.json"), next = stage.appendingPathComponent("write-back.json")
        let source = c.b.appendingPathComponent("pending"), target = c.work.appendingPathComponent("pending")
        try put("new", "pending", in: c.b)
        try writeLog(first, to: c.work, [["path": "pending", "before": "", "after": source.path]])
        var retained = [try Data(contentsOf: first)]
        struct Stop: Error {}
        for value in ["one", "two"] {
            try writeLog(next, to: c.work, [["path": "pending", "before": "", "after": value]])
            retained.append(try Data(contentsOf: next))
            XCTAssertThrowsError(try ws.tasks.finishWriteBack(id: c.second, original: c.work, mergingInto: ws.rounds) {
                XCTAssertEqual(try Data(contentsOf: target), Data("new".utf8))
                throw Stop()
            }) { XCTAssertTrue($0 is Stop) }
            XCTAssertFalse(exists(target))
            let files = try FileManager.default.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil)
            let saved = files.compactMap { try? Data(contentsOf: $0) }
            for data in retained { XCTAssertTrue(saved.contains(data)) }
        }
        XCTAssertEqual(try ws.merged(c.second, round: c.round), 0)
        XCTAssertEqual(try Data(contentsOf: target), Data("new".utf8))
        XCTAssertFalse(exists(c.owner.appendingPathComponent("pending")))
    }

    func testOversizedIncompatibleLogsBeforeFirstWriteCanStillWait() async throws {
        let c = try copies(files: 2), ws = c.workspace
        let stage = ws.tasks.stageDirectory(c.second)
        try put("A", "added", in: c.b)
        try put("B", "prior", in: c.work)
        try put("{", "interrupted.json", in: stage)
        try put("", "write-back.json", in: stage)
        expectLimit(try ws.merged(c.second, round: c.round))
        let pending = try ws.tasks.unwindInterruptedMerge(c.second, round: ws.rounds, roundID: c.round)
        XCTAssertFalse(exists(c.work.appendingPathComponent("added")))
        XCTAssertEqual(try Data(contentsOf: c.work.appendingPathComponent("prior")), Data("B".utf8))
        try pending.finish(in: ws.tasks)
    }

    private func movedRound(twice: Bool) throws {
        let c = try copies(files: 5, bytes: 100), fm = FileManager.default
        let stage = c.workspace.tasks.stageDirectory(c.second)
        let baseline = c.workspace.tasks.baselineDirectory(c.second)
        for folder in [c.b, c.work] { try put("started", "sample.txt", in: folder) }
        try put("next", "pending.txt", in: c.b)
        let edits = [
            ["path": "sample.txt", "before": baseline.appendingPathComponent("sample.txt").path,
             "after": c.b.appendingPathComponent("sample.txt").path],
            ["path": "pending.txt", "before": "", "after": c.b.appendingPathComponent("pending.txt").path]
        ]
        try writeLog(stage.appendingPathComponent(twice ? "interrupted.json" : "write-back.json"), to: c.work, edits)
        let dest = root.appendingPathComponent("moved")
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        for name in ["rounds", "tasks"] {
            try fm.moveItem(at: root.appendingPathComponent(name), to: dest.appendingPathComponent(name))
        }
        let ws = try ProjectWorkspace(rounds: WorkspaceStaging(storage: dest.appendingPathComponent("rounds")),
                                      tasks: WorkspaceStaging(storage: dest.appendingPathComponent("tasks")))
        let target = ws.rounds.workingDirectory(c.round)
        if twice {
            let after = ws.tasks.workingDirectory(c.second).appendingPathComponent("pending.txt")
            try writeLog(ws.tasks.stageDirectory(c.second).appendingPathComponent("write-back.json"), to: target,
                         [["path": "pending.txt", "before": "", "after": after.path]])
        }
        for _ in 0..<2 { XCTAssertEqual(try ws.merged(c.second, round: c.round), 0) }
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("sample.txt")), Data("started".utf8))
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("pending.txt")), Data("next".utf8))
        XCTAssertFalse(exists(c.work))
        XCTAssertEqual(try Data(contentsOf: c.owner.appendingPathComponent("sample.txt")), Data("ab".utf8))
    }

    func testMovedTaskResumesFromTheCurrentCopies() async throws { try movedRound(twice: false) }
    func testMoveBetweenTwoInterruptionsAllowsForwardProgress() async throws { try movedRound(twice: true) }

    private func damagedLog(_ text: String) throws {
        let c = try copies(), ws = c.workspace
        try put("new", "sample.txt", in: c.b)
        try put(text, "write-back.json", in: ws.tasks.stageDirectory(c.second))
        XCTAssertEqual(try ws.merged(c.second, round: c.round), 0)
        XCTAssertEqual(try Data(contentsOf: c.work.appendingPathComponent("sample.txt")), Data("new".utf8))
        XCTAssertEqual(try Data(contentsOf: c.owner.appendingPathComponent("sample.txt")), Data("ab".utf8))
    }

    func testZeroByteJournalDoesNotBlockForwardProgress() async throws { try damagedLog("") }
    func testTruncatedJournalDoesNotBlockForwardProgress() async throws { try damagedLog("{\"destination\":") }

    func testDamagedLogCannotOverrideANewerChangeOrAuthorizeUndo() async throws {
        let c = try copies(), ws = c.workspace
        try put("new", "sample.txt", in: c.b)
        try put("other", "sample.txt", in: c.work)
        let stage = ws.tasks.stageDirectory(c.second)
        try put("{", "write-back.json", in: stage)
        XCTAssertNil(try ws.merged(c.second, round: c.round))
        XCTAssertEqual(try Data(contentsOf: c.work.appendingPathComponent("sample.txt")), Data("other".utf8))
        try put("new", "sample.txt", in: c.work)
        XCTAssertThrowsError(try ws.tasks.unwindInterruptedMerge(c.second, round: ws.rounds, roundID: c.round))
        XCTAssertEqual(try Data(contentsOf: c.work.appendingPathComponent("sample.txt")), Data("new".utf8))
        XCTAssertEqual(try Data(contentsOf: stage.appendingPathComponent("interrupted.json")), Data("{".utf8))
    }

    func testOversizedBeforeFirstWriteCanWaitEvenWithUnusableEvidence() async throws {
        let c = try copies(files: 2), ws = c.workspace
        try put("p", "prior", in: c.work)
        try put("a", "added", in: c.b)
        let stage = ws.tasks.stageDirectory(c.second), marker = stage.appendingPathComponent("interrupted.json")
        let next = stage.appendingPathComponent("write-back.json")
        for moved in [true, false] {
            if moved {
                try writeLog(next, to: c.owner, [["path": "added", "before": "", "after": "elsewhere"]])
            } else {
                try Data("{".utf8).write(to: next)
            }
            expectLimit(try ws.merged(c.second, round: c.round))
            let waiting = try ws.tasks.unwindInterruptedMerge(c.second, round: ws.rounds, roundID: c.round)
            XCTAssertTrue(exists(marker))
            XCTAssertFalse(exists(c.work.appendingPathComponent("added")))
            try waiting.finish(in: ws.tasks)
        }
    }

    func testMovingARetiredMarkerCannotReapplyOrUndoTheTask() async throws {
        let c = try copies(), ws = c.workspace
        let marker = ws.tasks.stageDirectory(c.second).appendingPathComponent("interrupted.json")
        try put("a", "addition", in: c.b)
        try writeLog(marker, to: c.owner, [])
        expectLimit(try ws.merged(c.second, round: c.round))
        XCTAssertFalse(exists(c.work.appendingPathComponent("addition")))
        try put("a", "addition", in: c.work)
        let waiting = try ws.tasks.unwindInterruptedMerge(c.second, round: ws.rounds, roundID: c.round)
        XCTAssertTrue(exists(c.work.appendingPathComponent("addition")))
        try waiting.finish(in: ws.tasks)
    }

    /// First attempt changed sample.txt. The second can be interrupted before
    /// writing any remaining file, between writes or before recording success.
    private func oldRetry(written: Int) throws {
        let c = try copies(files: 4, bytes: 100), ws = c.workspace
        let stage = ws.tasks.stageDirectory(c.second), baseline = ws.tasks.baselineDirectory(c.second)
        let mark = stage.appendingPathComponent("interrupted.json")
        let journal = stage.appendingPathComponent("write-back.json")
        try put("prior", "prior.txt", in: c.work)
        let names = ["sample.txt", "x", "y", "z"]
        let edits = names.map {
            ["path": $0, "before": $0 == "sample.txt" ? baseline.appendingPathComponent($0).path : "",
             "after": c.b.appendingPathComponent($0).path]
        }
        for name in names { try put(name, name, in: c.b) }
        for name in names.prefix(written + 1) { try put(name, name, in: c.work) }
        try writeLog(mark, to: c.work, edits)
        let remaining = Array(edits.dropFirst())
        for _ in 0..<2 {
            // Also simulate stopping between publishing the union and retiring the second record.
            try writeLog(journal, to: c.work, remaining)
            expectLimit(try ws.merged(c.second, round: c.round))
            XCTAssertFalse(exists(journal))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: mark)) as? [String: Any])
            XCTAssertEqual(object["edits"] as? [Entry], edits)
        }
        _ = try ws.tasks.unwindInterruptedMerge(c.second, round: ws.rounds, roundID: c.round)
        XCTAssertEqual(try ws.roundChanges(c.round).map(\.path), ["prior.txt"])
        XCTAssertEqual(try Data(contentsOf: c.work.appendingPathComponent("sample.txt")), Data("ab".utf8))
        XCTAssertTrue(exists(c.b.appendingPathComponent("x")))
    }

    func testOldRetryBeforeRemainingWrites() async throws { try oldRetry(written: 0) }
    func testOldRetryAfterOneRemainingWrite() async throws { try oldRetry(written: 1) }
    func testOldRetryAfterTwoRemainingWrites() async throws { try oldRetry(written: 2) }
    func testOldRetryAfterAllWritesBeforeReceipt() async throws { try oldRetry(written: 3) }

    func testConflictingRecordsCannotReplaceEachOtherAndDisjointRecordsAreCombined() async throws {
        let c = try copies(files: 3, bytes: 100), ws = c.workspace
        let stage = ws.tasks.stageDirectory(c.second)
        let mark = stage.appendingPathComponent("interrupted.json"), next = stage.appendingPathComponent("write-back.json")
        try put("P", "prior", in: c.work)
        let edits = ["added", "later"].map { ["path": $0, "before": "", "after": c.b.appendingPathComponent($0).path] }
        for name in ["added", "later"] { try put(name, name, in: c.b) }
        try put("added", "added", in: c.work)
        try writeLog(mark, to: c.work, [edits[0]])
        let first = try Data(contentsOf: mark)
        var conflict = edits[0]
        conflict["after"] = c.owner.path
        var falseBase = edits[0]
        falseBase["before"] = c.owner.path
        let invalid = [(c.owner, [edits[1]]), (c.work, [conflict]), (c.work, [falseBase]), (c.work, [edits[1], edits[1]])]
        let saved = stage.appendingPathComponent("unmerged.json")
        for (target, entries) in invalid {
            try writeLog(next, to: target, entries)
            let second = try Data(contentsOf: next)
            // Forward preflight is permitted. The oversized merge would require
            // undoing "added", so neither record alone is sufficient.
            for _ in 0..<2 {
                expectLimit(try ws.merged(c.second, round: c.round))
                XCTAssertThrowsError(try ws.tasks.unwindInterruptedMerge(c.second, round: ws.rounds, roundID: c.round)) {
                    guard case WorkspaceError.recoveryRequired = $0 else { return XCTFail("Expected inconsistent journals.") }
                }
                XCTAssertEqual(try Data(contentsOf: mark), first)
                XCTAssertEqual(try Data(contentsOf: saved), second)
                XCTAssertEqual(try Data(contentsOf: c.work.appendingPathComponent("added")), Data("added".utf8))
            }
            try FileManager.default.removeItem(at: saved)
        }
        try writeLog(next, to: c.work, [edits[1]])
        expectLimit(try ws.merged(c.second, round: c.round))
        let combined = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: mark)) as? [String: Any])
        XCTAssertEqual(combined["edits"] as? [Entry], edits)
        _ = try ws.tasks.unwindInterruptedMerge(c.second, round: ws.rounds, roundID: c.round)
        XCTAssertFalse(exists(c.work.appendingPathComponent("added")))
    }

    func testWaitingTaskDoesNotMergeItselfWhenSpaceBecomesAvailable() async throws {
        let c = try copies(files: 2), ws = c.workspace
        let stage = ws.tasks.stageDirectory(c.second), prior = c.work.appendingPathComponent("prior")
        try put("P", "prior", in: c.work)
        try put("A", "addition", in: c.b)
        try writeLog(stage.appendingPathComponent("interrupted.json"), to: c.work,
                     [["path": "addition", "before": "", "after": c.b.appendingPathComponent("addition").path]])
        expectLimit(try ws.merged(c.second, round: c.round))
        _ = try ws.tasks.unwindInterruptedMerge(c.second, round: ws.rounds, roundID: c.round)
        try FileManager.default.removeItem(at: prior)
        expectLimit(try ws.merged(c.second, round: c.round))
        XCTAssertFalse(exists(c.work.appendingPathComponent("addition")))
        XCTAssertTrue(ws.tasks.wasInterrupted(c.second))
    }

    func testReversingAShorterReplacementMustRecheckTheRoundBudget() async throws {
        let c = try copies(), ws = c.workspace
        let mark = ws.tasks.stageDirectory(c.second).appendingPathComponent("interrupted.json")
        try put("123456789", "prior", in: c.work)
        for folder in [c.work, c.b] { try put("A", "sample.txt", in: folder) }
        let before = ws.tasks.baselineDirectory(c.second).appendingPathComponent("sample.txt")
        try writeLog(mark, to: c.work, [["path": "sample.txt", "before": before.path, "after": c.b.appendingPathComponent("sample.txt").path]])
        // Restoring "ab" adds a byte. After a restart it must still block dispatch.
        for _ in 0..<2 {
            expectLimit(try ws.tasks.unwindInterruptedMerge(c.second, round: ws.rounds, roundID: c.round))
            XCTAssertEqual(try Data(contentsOf: c.work.appendingPathComponent("sample.txt")), Data("ab".utf8))
            XCTAssertTrue(exists(mark))
        }
    }

    func testAnAdditionMustNotClaimAPreviousFile() async throws {
        let c = try copies(), ws = c.workspace
        let mark = ws.tasks.stageDirectory(c.second).appendingPathComponent("interrupted.json")
        for folder in [c.work, c.b] { try put("A", "added", in: folder) }
        let before = ws.tasks.baselineDirectory(c.second).appendingPathComponent("added")
        try writeLog(mark, to: c.work, [["path": "added", "before": before.path, "after": c.b.appendingPathComponent("added").path]])
        let unchanged = try Data(contentsOf: mark)
        XCTAssertThrowsError(try ws.tasks.unwindInterruptedMerge(c.second, round: ws.rounds, roundID: c.round))
        XCTAssertEqual(try Data(contentsOf: c.work.appendingPathComponent("added")), Data("A".utf8))
        XCTAssertEqual(try Data(contentsOf: mark), unchanged)
    }

    func testJournalReplacedDuringComparisonCannotAuthorizeAnyUndo() async throws {
        let c = try copies(), ws = c.workspace
        let mark = ws.tasks.stageDirectory(c.second).appendingPathComponent("interrupted.json")
        let file = c.b.appendingPathComponent("added")
        for folder in [c.work, c.b] { try put("A", "added", in: folder) }
        try writeLog(mark, to: c.work, [["path": "added", "before": "", "after": file.path]])
        XCTAssertThrowsError(try InterruptedTaskMerge.unwind(task: c.second, marker: mark, destination: c.work) {
            try Data("changed".utf8).write(to: mark, options: .atomic)
            return (try WorkspaceDirectory(c.work), [.init(path: "added", before: nil, after: file)])
        })
        XCTAssertTrue(exists(c.work.appendingPathComponent("added")))
        XCTAssertEqual(try Data(contentsOf: mark), Data("changed".utf8))
    }

    func testAnotherWriteCannotReactivateARetiredMarker() async throws {
        let c = try copies(), ws = c.workspace
        let stage = ws.tasks.stageDirectory(c.second)
        let marker = stage.appendingPathComponent("interrupted.json"), journal = stage.appendingPathComponent("write-back.json")
        try writeLog(marker, to: c.work, [])
        try put("A", "new", in: c.b)
        try writeLog(journal, to: c.work, [["path": "new", "before": "", "after": c.b.appendingPathComponent("new").path]])
        let first = try Data(contentsOf: marker), second = try Data(contentsOf: journal)
        XCTAssertThrowsError(try ws.merged(c.second, round: c.round))
        XCTAssertEqual(try Data(contentsOf: marker), first)
        XCTAssertEqual(try Data(contentsOf: journal), second)
        XCTAssertFalse(exists(c.work.appendingPathComponent("new")))
    }

    private enum Delivery { case immediately, afterPause, afterFailedSave }

    private func interruptedRound(_ delivery: Delivery, partial: Bool = false) async throws {
        let b = try await atAcceptance()
        let space = try ProjectWorkspace(root: XCTUnwrap(b.state.persistence).root, flowID: b.id)
        var flow = b.flow
        flow.step = .executing
        flow.paused = true
        flow.plan?.rounds[0].status = .executing
        let round = try XCTUnwrap(flow.activeRound)
        var task = FlowTask(key: "pending", roundKey: round.key, title: "Revise", member: .codex, goal: "Add a note")
        task.status = .running
        task.addSupplement("Already handled")
        flow.plan?.tasks.append(task)
        b.state.archive.projectFlows[0] = flow
        let work = try space.taskFolder(task.id, round: round.id)
        let merged = space.rounds.workingDirectory(round.id)
        // Both copies fit separately. The existing sample and keep file
        // push the combined size over the production 256 MiB budget.
        for file in [work.appendingPathComponent("second.bin"), merged.appendingPathComponent("earlier.bin")] {
            try Data([65]).write(to: file)
            let h = try FileHandle(forWritingTo: file)
            try h.truncate(atOffset: 128 * 1024 * 1024)
            try h.close()
        }
        let stage = space.tasks.stageDirectory(task.id)
        try FlowMergeReceipt(task: task).encoded().write(to: stage.appendingPathComponent("supplements"))
        let shared = "applied.txt"
        let pending = work.appendingPathComponent(shared), applied = merged.appendingPathComponent(shared)
        if partial {
            try put("Old addition", shared, in: work)
            try put("Old addition", shared, in: merged)
            let edits = [shared, "second.bin"].map {
                ["path": $0, "before": "", "after": work.appendingPathComponent($0).path]
            }
            let data = try JSONSerialization.data(withJSONObject: ["destination": merged.path, "edits": edits])
            try data.write(to: stage.appendingPathComponent("write-back.json"))
        } else {
            // A marker with no edit list cannot authorize changing any file.
            try put("{}", "write-back.json", in: stage)
        }
        let prev = b.runner.script
        let prompt = "Reduce this task 520"
        b.runner.script = { request in
            guard request.access == .stagedWrite else { return try await prev(request) }
            let folder = URL(fileURLWithPath: request.settings.workspacePath)
            let input = folder.appendingPathComponent("second.bin")
            XCTAssertEqual(request.prompt.components(separatedBy: prompt).count, 2)
            XCTAssertFalse(FileManager.default.fileExists(atPath: stage.appendingPathComponent("interrupted.json").path))
            if partial {
                XCTAssertFalse(FileManager.default.fileExists(atPath: applied.path))
                XCTAssertEqual(try Data(contentsOf: pending), Data("Old addition".utf8))
                try Data("Revised".utf8).write(to: folder.appendingPathComponent(shared))
            }
            XCTAssertEqual(try input.resourceValues(forKeys: [.fileSizeKey]).fileSize, 128 * 1024 * 1024)
            try Data("Reduced".utf8).write(to: input)
            return "Reduced."
        }
        let initial = b.runner.requests.filter { $0.access == .stagedWrite }.count
        if delivery != .afterPause {
            XCTAssertTrue(b.flows.supplementTask(b.id, member: .codex, text: prompt))
        }
        if delivery == .afterFailedSave {
            // Accept the user's Continue, then reject the recovery checkpoint itself.
            let state = b.state
            var services = ProjectFlowServices(runner: b.runner, workspace: root,
                                               quotaWaits: RecordingQuotaWaits(), activity: activity)
            services.report = { [weak self] in self?.reports.append($0) }
            services.saveOwnerDecision = {
                let saved = state.persistConfirmed()
                state.failsToSave = true
                return saved
            }
            let interrupted = ProjectFlowCoordinator(state: state, services: services)
            interrupted.resume(b.id)
            try await waitUntil { !running }
            XCTAssertTrue(state.failsToSave)
            XCTAssertTrue(reports.contains { if case .storageUnavailable = $0 { return true }; return false })
            state.failsToSave = false
            XCTAssertTrue(b.flow.paused)
            XCTAssertTrue(space.tasks.wasInterrupted(task.id))
            XCTAssertEqual(b.flow.plan?.tasks.last?.supplementsSent, 1)
            XCTAssertEqual(b.flow.plan?.tasks.last?.status, .fixing)
            XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, initial)
            XCTAssertFalse(exists(applied))
            // Recreate the last successfully saved plan, without any in-memory recovery progress.
            let saved = try XCTUnwrap(state.saves.last)
            XCTAssertEqual(saved.projectFlows.first?.plan?.tasks.last?.status, .pending)
            state.archive = try JSONDecoder().decode(SavedState.self, from: JSONEncoder().encode(saved))
        } else if delivery == .afterPause {
            for _ in 0..<2 {
                b.flows.resume(b.id)
                try await waitUntil { !running }
                XCTAssertTrue(b.flow.paused)
                XCTAssertTrue(space.tasks.wasInterrupted(task.id))
                XCTAssertEqual(b.flow.plan?.tasks.last?.supplementsSent, 1)
                XCTAssertEqual(b.flow.plan?.tasks.last?.status, .failed)
                XCTAssertEqual(b.flow.plan?.tasks.last?.failedAt, .fixing)
                XCTAssertEqual(b.flow.plan?.tasks.last?.error, FailureNote.roundTooLarge.text())
                XCTAssertFalse(exists(applied))
                XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, initial)
            }
            XCTAssertTrue(b.flows.supplementTask(b.id, member: .codex, text: prompt))
        }
        XCTAssertTrue(exists(work.appendingPathComponent("second.bin")))
        XCTAssertFalse(exists(merged.appendingPathComponent("second.bin")))
        let resumed = coordinator(b.state, b.runner)
        resumed.resume(b.id)
        try await waitUntil { !running }
        let writes = b.runner.requests.filter { $0.access == .stagedWrite }
        XCTAssertEqual(writes.count, initial + 1)
        XCTAssertEqual(writes.filter { $0.prompt.contains(prompt) }.count, 1)
        XCTAssertEqual(b.flow.step, .acceptance)
        XCTAssertEqual(try space.merged(task.id, round: round.id), 2)
        XCTAssertEqual(try merged.appendingPathComponent("earlier.bin").resourceValues(forKeys: [.fileSizeKey]).fileSize, 128 * 1024 * 1024)
        XCTAssertEqual(try Data(contentsOf: merged.appendingPathComponent("second.bin")), Data("Reduced".utf8))
        XCTAssertFalse(space.tasks.wasInterrupted(task.id))
        XCTAssertEqual(b.flow.plan?.tasks.first?.status, .done)
        XCTAssertEqual(b.text("sample.txt"), "Original fixture")
        XCTAssertNil(b.text("second.bin"))
        XCTAssertNil(b.text(shared))
        if partial { XCTAssertEqual(try Data(contentsOf: applied), Data("Revised".utf8)) }
    }

    func testContinueDeliversASupplementAfterInterruptedMergeExceedsBudget() async throws {
        try await interruptedRound(.afterPause)
    }

    func testFailedRecoverySaveKeepsTheInterruptionAndDoesNotSend() async throws {
        try await interruptedRound(.afterFailedSave, partial: true)
    }

    func testInterruptedPartialMergeResumesOnItsCopyOnTheFirstContinue() async throws {
        try await interruptedRound(.immediately, partial: true)
    }

    func testNoSecondDispatchBeforeNewInputAfterPartialMerge() async throws {
        try await interruptedRound(.afterPause, partial: true)
    }

    func testUnwindingAnOversizedTaskOnlyRestoresMatchingJournaledPaths() async throws {
        let c = try copies(files: 2)
        try put("A", "first.txt", in: c.a)
        try c.workspace.mergeTask(c.first, round: c.round)
        try put("B", "second.txt", in: c.b)
        try put("C", "sample.txt", in: c.b)
        let stage = c.workspace.tasks.stageDirectory(c.second)
        let sample = c.work.appendingPathComponent("sample.txt")
        let marker = stage.appendingPathComponent("interrupted.json")
        let tasks = c.workspace.tasks
        func writeMark(_ dir: URL, _ paths: [String], before: URL? = nil, after: URL? = nil) throws {
            let edits = paths.map {
                ["path": $0, "before": $0 == "sample.txt" ? (before ?? tasks.baselineDirectory(c.second)).appendingPathComponent($0).path : "",
                 "after": (after ?? c.b).appendingPathComponent($0).path]
            }
            let record: [String: Any] = ["destination": dir.path, "edits": edits]
            try JSONSerialization.data(withJSONObject: record).write(to: marker)
        }
        func unwind() throws {
            _ = try tasks.unwindInterruptedMerge(c.second, round: c.workspace.rounds, roundID: c.round)
        }
        try put("C", "sample.txt", in: c.work)
        try writeMark(c.owner, ["sample.txt"])
        XCTAssertThrowsError(try unwind())
        XCTAssertEqual(try Data(contentsOf: sample), Data("C".utf8))
        try writeMark(c.work, ["second.txt"])
        XCTAssertThrowsError(try unwind())
        XCTAssertEqual(try Data(contentsOf: sample), Data("C".utf8))
        try writeMark(c.work, ["sample.txt", "sample.txt"])
        XCTAssertThrowsError(try unwind())
        try writeMark(c.work, ["sample.txt"], before: c.owner)
        XCTAssertThrowsError(try unwind())
        try writeMark(c.work, ["sample.txt"], after: c.owner)
        XCTAssertThrowsError(try unwind())
        XCTAssertEqual(try Data(contentsOf: sample), Data("C".utf8))
        try writeMark(c.work, ["sample.txt", "second.txt"])
        try put("Other", "sample.txt", in: c.work)
        XCTAssertThrowsError(try unwind())
        XCTAssertEqual(try Data(contentsOf: sample), Data("Other".utf8))
        try put("C", "sample.txt", in: c.work)
        expectLimit(try c.workspace.merged(c.second, round: c.round))
        try unwind()
        try unwind()
        XCTAssertEqual(try Data(contentsOf: sample), Data("ab".utf8))
        XCTAssertEqual(try Data(contentsOf: c.work.appendingPathComponent("first.txt")), Data("A".utf8))
        XCTAssertEqual(try Data(contentsOf: c.b.appendingPathComponent("sample.txt")), Data("C".utf8))
        XCTAssertTrue(exists(marker))
    }

    func testRecoveryWaitsForTheSameJournalAndNoNewWriteBack() async throws {
        let c = try copies()
        let ws = c.workspace, stage = ws.tasks.stageDirectory(c.second)
        let mark = stage.appendingPathComponent("interrupted.json")
        try put("{}", "interrupted.json", in: stage)
        let pending = try ws.tasks.unwindInterruptedMerge(c.second, round: ws.rounds, roundID: c.round)
        try put("new write", "write-back.json", in: stage)
        XCTAssertThrowsError(try pending.finish(in: ws.tasks))
        XCTAssertTrue(exists(mark))
        try FileManager.default.removeItem(at: stage.appendingPathComponent("write-back.json"))
        try put("a replacement", "interrupted.json", in: stage)
        XCTAssertThrowsError(try pending.finish(in: ws.tasks))
        XCTAssertEqual(try Data(contentsOf: mark), Data("a replacement".utf8))
    }

    func testUnwindChecksEveryPathBeforeItReversesAnAdditionAndADeletion() async throws {
        let c = try copies()
        let ws = c.workspace, stage = ws.tasks.stageDirectory(c.second)
        let baseline = ws.tasks.baselineDirectory(c.second)
        try FileManager.default.removeItem(at: c.b.appendingPathComponent("sample.txt"))
        try put("B", "z.txt", in: c.b)
        try put("B", "z.txt", in: c.work)
        try put("Other", "sample.txt", in: c.work)
        let edits = [
            ["path": "sample.txt", "before": baseline.appendingPathComponent("sample.txt").path, "after": ""],
            ["path": "z.txt", "before": "", "after": c.b.appendingPathComponent("z.txt").path]
        ]
        let data = try JSONSerialization.data(withJSONObject: ["destination": c.work.path, "edits": edits])
        let mark = stage.appendingPathComponent("interrupted.json")
        try data.write(to: mark)
        func undo() throws {
            _ = try ws.tasks.unwindInterruptedMerge(c.second, round: ws.rounds, roundID: c.round)
        }
        XCTAssertThrowsError(try undo())
        XCTAssertEqual(try Data(contentsOf: c.work.appendingPathComponent("z.txt")), Data("B".utf8))
        try FileManager.default.removeItem(at: c.work.appendingPathComponent("sample.txt"))
        try put("blocked", "write-back.json", in: ws.rounds.stageDirectory(c.round))
        XCTAssertThrowsError(try undo())
        XCTAssertTrue(exists(c.work.appendingPathComponent("z.txt")))
        try FileManager.default.removeItem(at: ws.rounds.stageDirectory(c.round).appendingPathComponent("write-back.json"))
        try undo()
        XCTAssertFalse(exists(c.work.appendingPathComponent("z.txt")))
        XCTAssertEqual(try Data(contentsOf: c.work.appendingPathComponent("sample.txt")), Data("ab".utf8))
        let retired = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: mark)) as? [String: Any])
        XCTAssertEqual(retired["destination"] as? String, c.work.path)
        XCTAssertEqual(retired["edits"] as? [Entry], [])
    }

    func testDisputeAndFailedTaskCannotBeDispatchedByRecoveringAnotherTask() async throws {
        let c = try copies(files: 2)
        try put("A", "first.txt", in: c.a)
        try c.workspace.mergeTask(c.first, round: c.round)
        try put("B", "second.txt", in: c.b)
        let stage = c.workspace.tasks.stageDirectory(c.second)
        try put("{}", "interrupted.json", in: stage)
        try put("1", "supplements", in: stage)
        var round = FlowRound(id: c.round, key: "one", title: "Round", goal: "Review")
        round.status = .executing
        var task = FlowTask(id: c.second, key: "task", roundKey: round.key, title: "Revise", member: .codex, goal: "Edit")
        task.status = .disputed
        task.supplements = ["smaller"]
        task.addSupplement("smaller")
        var plan = FlowPlan(objective: "", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [task])
        let recovery = FlowMergeRecovery(workspace: c.workspace, round: round)
        expectLimit(try recovery.restore(&plan, whole: true))
        XCTAssertEqual(plan.tasks, [task])
        plan.tasks[0].status = .failed
        XCTAssertTrue(try recovery.restore(&plan, whole: true).isEmpty)
        XCTAssertEqual(plan.tasks[0].status, .failed)
        XCTAssertTrue(c.workspace.tasks.wasInterrupted(c.second))

        // Continue explicitly allows this fix. A count-only old receipt must
        // not cover the new requirement even when both have identical text.
        FlowMergeRecovery.resume(&plan.tasks[0], in: c.workspace)
        XCTAssertEqual(try recovery.restore(&plan, whole: true).count, 1)
        XCTAssertEqual(plan.tasks[0].status, .fixing)
        XCTAssertEqual(plan.tasks[0].supplementsSent, 1)
        XCTAssertEqual(plan.tasks[0].unsentSupplements, ["smaller"])
        XCTAssertEqual(try Data(contentsOf: c.b.appendingPathComponent("second.txt")), Data("B".utf8))
    }
}
