import Foundation
import XCTest
@testable import AIROOMCore

@MainActor
final class ProjectModifiedRoundTests: ProjectFlowBenchCase {
    private let fm = FileManager.default
    private let opinion = "Revise other.txt only (fixture 477)"

    /// Editing a different file in the revision must not hide the missing
    /// result of the original task.
    private func awaitingRevision(removing part: String? = nil) async throws -> Bench {
        let bench = try await atAcceptance()
        let script = bench.runner.script
        let intent = opinion
        bench.runner.script = { request in
            guard request.access == .stagedWrite, request.prompt.contains("目標：\(intent)") else { return try await script(request) }
            let folder = URL(fileURLWithPath: request.settings.workspacePath)
            try Data("Second".utf8).write(to: folder.appendingPathComponent("other.txt"))
            return "Other file updated."
        }
        XCTAssertEqual(bench.flow.activeRound?.changes, [FileChange(path: "sample.txt", kind: .modified)])
        let stage = try roundCopy(bench)
        try fm.removeItem(at: part.map { stage.appendingPathComponent($0) } ?? stage)
        return bench
    }

    func testOldReportWithOnlyWorkCanUseTheFolderAndAddATask() async throws {
        let b = try await awaitingRevision(removing: "baseline")
        b.state.archive.projectFlows[0].plan?.rounds[0].reportedEdits = nil
        try Data("Changed".utf8).write(to: b.source.appendingPathComponent("sample.txt"))
        XCTAssertEqual(try b.flows.roundChanges(b.id), b.flow.activeRound?.changes)
        let decision = try XCTUnwrap(b.flows.missingCopy(b.id, for: .addTask)).choosing(.useCurrentFolder)
        guard b.flows.addTask(b.id, member: .codex, goal: opinion, decision: decision) else {
            return XCTFail("An incomplete copy must not prevent using the current folder.")
        }
        try await waitUntil { !running && b.flow.step == .acceptance }
        XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, 2)
        try await acceptAll(b)
        XCTAssertEqual(b.text("sample.txt"), "Changed")
        XCTAssertEqual(b.text("other.txt"), "Second")
    }

    func testOnlyBaselineStillAllowsRepeatingTheOriginalTaskOnReturn() async throws {
        let b = try await awaitingRevision(removing: "work")
        XCTAssertEqual(try b.flows.roundChanges(b.id), b.flow.activeRound?.changes)
        let decision = try XCTUnwrap(b.flows.missingCopy(b.id, for: .revise)).choosing(.repeatTasks)
        XCTAssertTrue(b.flows.returnRound(b.id, opinion: opinion, decision: decision))
        try await waitUntil { !running && b.flow.step == .acceptance }
        XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, 3)
        try await acceptAll(b)
        XCTAssertEqual(b.text("sample.txt"), "Changed")
        XCTAssertEqual(b.text("other.txt"), "Second")
    }

    private func resumeWrittenRound(removing part: String, action: MissingRoundCopy.Action) async throws {
        let b = try await awaitingRevision(removing: part)
        try Data("Changed".utf8).write(to: b.source.appendingPathComponent("sample.txt"))
        if action == .finishTasks {
            let round = try XCTUnwrap(b.flow.activeRound)
            let extra = FlowTask(key: "later", roundKey: round.key, title: "Later", member: .codex, goal: opinion)
            b.state.archive.projectFlows[0].plan?.tasks.append(extra)
            b.state.archive.projectFlows[0].paused = true
        }
        XCTAssertEqual(try b.flows.roundChanges(b.id), b.flow.activeRound?.changes)
        XCTAssertNil(try b.flows.missingCopy(b.id, for: action))
        switch action {
        case .revise: XCTAssertTrue(b.flows.returnRound(b.id, opinion: opinion))
        case .addTask: XCTAssertTrue(b.flows.addTask(b.id, member: .codex, goal: opinion))
        case .finishTasks: b.flows.resume(b.id)
        }
        try await waitUntil { !running && b.flow.step == .acceptance }
        let writes = b.runner.requests.filter { $0.access == .stagedWrite }
        guard writes.count == 2 else { return XCTFail("Only the new task should run.") }
        XCTAssertTrue(writes[1].prompt.contains(opinion))
        try await acceptAll(b)
        XCTAssertEqual(b.text("sample.txt"), "Changed")
        XCTAssertEqual(b.text("other.txt"), "Second")
    }

    func testAlreadyWrittenRoundWithoutBaselineCanBeReturned() async throws {
        try await resumeWrittenRound(removing: "baseline", action: .revise)
    }

    func testAlreadyWrittenRoundWithoutWorkCanAddATask() async throws {
        try await resumeWrittenRound(removing: "work", action: .addTask)
    }

    func testAlreadyWrittenRoundWithoutBaselineCanContinue() async throws {
        try await resumeWrittenRound(removing: "baseline", action: .finishTasks)
    }

    func testAnEmptyReportCanBeReturnedAfterPreparationStopped() async throws {
        let b = try await atAcceptance { _ in }
        let stage = try roundCopy(b)
        try Data().write(to: stage.appendingPathComponent("preparing"))
        XCTAssertEqual(b.flow.activeRound?.changes, [])
        XCTAssertEqual(try b.flows.roundChanges(b.id), [])
        XCTAssertTrue(b.flows.returnRound(b.id, opinion: opinion))
        try await waitUntil { !running && b.flow.step == .acceptance }
        XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, 2)
        XCTAssertEqual(b.text("sample.txt"), "Original fixture")
    }

    func testReviewAndReopeningQuestionLeaveTheMissingProjectLocationVacant() async throws {
        let b = try await awaitingRevision()
        let project = try WorkspacePaths.project(XCTUnwrap(b.state.persistence).root, b.id)
        let retained = root.appendingPathComponent("retained-project", isDirectory: true)
        try fm.moveItem(at: project, to: retained)
        XCTAssertEqual(try b.flows.roundChanges(b.id), b.flow.activeRound?.changes)
        XCTAssertFalse(exists(project))
        XCTAssertNil(b.flows.preview(b.id, path: "sample.txt"))
        XCTAssertFalse(exists(project))
        XCTAssertNotNil(try b.flows.missingCopy(b.id, for: .revise))
        XCTAssertFalse(exists(project))
        try fm.moveItem(at: retained, to: project)
        XCTAssertTrue(exists(project))
    }

    func testARevisionWithoutAnAnswerCannotLoseTheOriginalTask() async throws {
        let b = try await awaitingRevision()
        let waiting = b.flow, previous = b.runner.requests.count
        XCTAssertFalse(b.flows.returnRound(b.id, opinion: opinion))
        XCTAssertFalse(running)
        XCTAssertEqual(b.flow, waiting)
        XCTAssertEqual(b.runner.requests.count, previous)
        XCTAssertFalse(fm.fileExists(atPath: try roundCopy(b).path))
        XCTAssertEqual(b.text("sample.txt"), "Original fixture")
        XCTAssertNil(b.text("other.txt"))
    }

    func testRepeatingAfterTransferRunsTheOriginalBeforeAnUnrelatedRevision() async throws {
        let b = try await awaitingRevision()
        let question = try XCTUnwrap(b.flows.missingCopy(b.id, for: .revise))
        XCTAssertEqual(question.files, ["sample.txt"])
        XCTAssertFalse(exists(try roundCopy(b)))
        XCTAssertTrue(b.flows.returnRound(b.id, opinion: opinion, decision: question.choosing(.repeatTasks)))
        try await waitUntil { !running && b.flow.step == .acceptance }
        XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, 3)
        XCTAssertEqual(b.text("sample.txt"), "Original fixture")
        try await acceptAll(b)
        XCTAssertEqual(b.text("sample.txt"), "Changed")
        XCTAssertEqual(b.text("other.txt"), "Second")
    }

    func testChoosingTheCurrentFolderKeepsOwnerEditsAndOnlyRunsTheAddedTask() async throws {
        let b = try await awaitingRevision()
        try Data("Manual".utf8).write(to: b.source.appendingPathComponent("sample.txt"))
        let question = try XCTUnwrap(b.flows.missingCopy(b.id, for: .addTask))
        XCTAssertFalse(b.flows.addTask(b.id, member: .codex, goal: opinion))
        XCTAssertFalse(exists(try roundCopy(b)))
        XCTAssertTrue(b.flows.addTask(b.id, member: .codex, goal: opinion, decision: question.choosing(.useCurrentFolder)))
        try await waitUntil { !running && b.flow.step == .acceptance }
        XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, 2)
        try await acceptAll(b)
        XCTAssertEqual(b.text("sample.txt"), "Manual")
        XCTAssertEqual(b.text("other.txt"), "Second")
    }

    func testAnEditBetweenReviewAndCopyCannotCommitTheOwnersDecision() async throws {
        let b = try await awaitingRevision()
        let ws = try ProjectWorkspace(root: XCTUnwrap(b.state.persistence).root, flowID: b.id)
        let check = ProjectRoundReopening(flow: b.flow, workspace: ws, action: .revise)
        let review = try XCTUnwrap(check.question())
        let original = b.source.appendingPathComponent("sample.txt")
        // The directory stays the same. Change one byte after assessment but
        // before the copy, not before the coordinator checks the answer.
        try Data("original fixture".utf8).write(to: original)
        var committed = false
        XCTAssertThrowsError(try review.prepareVerifiedCopy(in: ws.rounds) { committed = true }) { error in
            guard case WorkspaceError.invalidPhase = error else { return XCTFail("Expected changed copy") }
        }
        XCTAssertFalse(committed)
        XCTAssertFalse(exists(try roundCopy(b)))
        XCTAssertEqual(b.text("sample.txt"), "original fixture")
        try XCTUnwrap(check.question()).prepareVerifiedCopy(in: ws.rounds) { committed = true }
        XCTAssertTrue(committed)
    }

    func testSameSizeEditAndAnotherActionInvalidateTheQuestion() async throws {
        let b = try await awaitingRevision()
        let before = b.flow
        let approval = try XCTUnwrap(b.flows.missingCopy(b.id, for: .addTask)).choosing(.useCurrentFolder)
        XCTAssertFalse(b.flows.returnRound(b.id, opinion: opinion, decision: approval))
        try Data("original fixture".utf8).write(to: b.source.appendingPathComponent("sample.txt"))
        XCTAssertFalse(b.flows.addTask(b.id, member: .codex, goal: opinion, decision: approval))
        XCTAssertEqual(b.flow, before)
        XCTAssertFalse(exists(try roundCopy(b)))
        XCTAssertFalse(running)
        XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, 1)
    }

    func testOnlyAFullMatchOfEveryReportedFileCanContinueWithoutAsking() async throws {
        let b = try await atAcceptance { folder in
            try Data("Changed".utf8).write(to: folder.appendingPathComponent("sample.txt"))
            try Data("More".utf8).write(to: folder.appendingPathComponent("kept/keep.txt"))
        }
        let saved = try JSONEncoder().encode(b.flow)
        try fm.removeItem(at: try roundCopy(b))
        b.state.archive.projectFlows[0] = try JSONDecoder().decode(ProjectFlow.self, from: saved)
        try Data("Changed".utf8).write(to: b.source.appendingPathComponent("sample.txt"))
        XCTAssertNotNil(try b.flows.missingCopy(b.id, for: .revise))
        try Data("More".utf8).write(to: b.source.appendingPathComponent("kept/keep.txt"))
        XCTAssertNil(try b.flows.missingCopy(b.id, for: .revise))
        XCTAssertTrue(b.flows.returnRound(b.id, opinion: opinion))
        try await waitUntil { !running && b.flow.step == .acceptance }
        XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, 2)
    }

    func testOldOrUnreadableEvidenceRequiresTheOwnerAndCannotDiscardAnUnfinishedWrite() async throws {
        let b = try await awaitingRevision()
        let round = try XCTUnwrap(b.flow.activeRound)
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(round)) as? [String:Any])
        XCTAssertNotNil(obj["reportedEdits"])
        for value: Any? in [nil, ["unknown": 1], "x"] {
            obj["reportedEdits"] = value
            let restored = try JSONDecoder().decode(FlowRound.self, from: JSONSerialization.data(withJSONObject: obj))
            b.state.archive.projectFlows[0].plan?.rounds[0] = restored
            XCTAssertNotNil(try b.flows.missingCopy(b.id, for: .revise))
        }
        let answer = try XCTUnwrap(b.flows.missingCopy(b.id, for: .revise)).choosing(.repeatTasks)
        let copy = try roundCopy(b)
        try fm.createDirectory(at: copy, withIntermediateDirectories: true)
        let journal = copy.appendingPathComponent("write-back.json")
        try Data("pending".utf8).write(to: journal)
        XCTAssertThrowsError(try b.flows.missingCopy(b.id, for: .revise))
        XCTAssertFalse(b.flows.returnRound(b.id, opinion: opinion, decision: answer))
        XCTAssertEqual(try Data(contentsOf: journal), Data("pending".utf8))
        XCTAssertFalse(running)
    }

    func testAFailedDecisionSaveLeavesTheRoundMissingAndTheOpinionUnsent() async throws {
        let b = try await awaitingRevision()
        var services = ProjectFlowServices(runner: b.runner, workspace: root, quotaWaits: RecordingQuotaWaits(), activity: activity,
                                           report: { [unowned self] in reports.append($0) })
        services.saveOwnerDecision = { false }
        let engine = ProjectFlowCoordinator(state: b.state, services: services)
        let waiting = b.state.archive
        for choice in [MissingRoundCopy.Choice.repeatTasks, .useCurrentFolder] {
            reports.removeAll()
            let asked = try XCTUnwrap(engine.missingCopy(b.id, for: .revise))
            XCTAssertFalse(engine.returnRound(b.id, opinion: opinion, decision: asked.choosing(choice)))
            XCTAssertTrue(reports.compactMap { $0 }.isEmpty, "The caller already reports that this draft was not submitted.")
            XCTAssertFalse(exists(try roundCopy(b)))
            XCTAssertEqual(b.state.archive.projectFlows, waiting.projectFlows)
            XCTAssertEqual(b.state.archive.rooms, waiting.rooms)
            XCTAssertFalse(running)
            XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, 1)
        }
    }

    func testAnUnremovableCopyAfterAFailedSaveCannotStandInForTheMissingWork() async throws {
        let b = try await awaitingRevision()
        let stage = try roundCopy(b)
        let blocked = stage.deletingLastPathComponent().appendingPathComponent("discarded")
        try Data("occupied".utf8).write(to: blocked, options: .withoutOverwriting)
        var services = ProjectFlowServices(runner: b.runner, workspace: root, quotaWaits: RecordingQuotaWaits(), activity: activity,
                                           report: { [unowned self] in reports.append($0) })
        services.saveOwnerDecision = { false }
        let engine = ProjectFlowCoordinator(state: b.state, services: services)
        let question = try XCTUnwrap(engine.missingCopy(b.id, for: .revise))
        XCTAssertFalse(engine.returnRound(b.id, opinion: opinion, decision: question.choosing(.useCurrentFolder)))
        XCTAssertTrue(exists(stage), "Moving the new copy out of the way was blocked.")
        XCTAssertEqual(try Data(contentsOf: blocked), Data("occupied".utf8))
        XCTAssertEqual(b.flow.step, .acceptance)
        let waiting = b.flow
        XCTAssertTrue(exists(stage.appendingPathComponent("reopening")))
        XCTAssertEqual(try b.flows.roundChanges(b.id), waiting.activeRound?.changes)
        b.flows.acceptRound(b.id)
        XCTAssertEqual(b.flow, waiting, "A readable report is not a replacement for the missing work.")
        XCTAssertEqual(b.text("sample.txt"), "Original fixture")
        XCTAssertFalse(running)
        try fm.removeItem(at: blocked)
        let retry = try XCTUnwrap(b.flows.missingCopy(b.id, for: .revise))
        XCTAssertTrue(b.flows.returnRound(b.id, opinion: opinion, decision: retry.choosing(.repeatTasks)))
        try await waitUntil { !running && b.flow.step == .acceptance }
        try await acceptAll(b)
        XCTAssertEqual(b.text("sample.txt"), "Changed")
        XCTAssertEqual(b.text("other.txt"), "Second")
    }

    func testACommittedDecisionSurvivesAnInterruptionBeforeTheFirstNewTask() async throws {
        let b = try await awaitingRevision()
        try Data("Manual".utf8).write(to: b.source.appendingPathComponent("sample.txt"))
        let round = try XCTUnwrap(b.flow.activeRound)
        let workspace = try ProjectWorkspace(root: XCTUnwrap(b.state.persistence).root, flowID: b.id)
        let next = ProjectRoundReopening(flow: b.flow, workspace: workspace, action: .revise)
        let question = try XCTUnwrap(next.question())
        var saved = b.flow
        try next.reopen(question.choosing(.useCurrentFolder)) { keep in
            XCTAssertTrue(keep)
            saved.reopen(round, keepingTasks: keep)
            saved.plan?.addRevisions(for: round, opinion: opinion)
        }
        XCTAssertFalse(workspace.hasWholeRound(round.id))
        XCTAssertThrowsError(try workspace.rounds.requireFinished(round.id))
        XCTAssertNotNil(try b.flows.missingCopy(b.id, for: .revise), "The earlier archive has no saved approval.")
        let encoded = try JSONEncoder().encode(saved)
        b.state.archive.projectFlows[0] = try JSONDecoder().decode(ProjectFlow.self, from: encoded)
        b.flows.resume(b.id)
        try await waitUntil { !running && b.flow.step == .acceptance }
        XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, 2)
        XCTAssertTrue(workspace.hasWholeRound(round.id))
        try await acceptAll(b)
        XCTAssertEqual(b.text("sample.txt"), "Manual")
        XCTAssertEqual(b.text("other.txt"), "Second")
    }

    func testReopenedRoundChecksCombinedBytesAndKeepsTheSecondTaskForRetry() async throws {
        let b = try await awaitingRevision()
        try write("Manual", to: b.source.appendingPathComponent("sample.txt"))
        let ws = try limitedWorkspace(b, bytes: 12)
        let round = try XCTUnwrap(b.flow.activeRound)
        let next = ProjectRoundReopening(flow: b.flow, workspace: ws, action: .revise)
        let choice = try XCTUnwrap(next.question()).choosing(.useCurrentFolder)
        var saved = b.flow
        try next.reopen(choice) { keep in
            XCTAssertTrue(keep)
            saved.reopen(round, keepingTasks: keep)
        }
        XCTAssertFalse(try ws.hasWorkToResume(in: round, plan: b.flow.plan))
        XCTAssertEqual(try ws.changesForReview(round), round.changes)
        let restored = try JSONDecoder().decode(ProjectFlow.self, from: JSONEncoder().encode(saved))
        let active = try XCTUnwrap(restored.activeRound)
        XCTAssertTrue(try ws.hasWorkToResume(in: active, plan: restored.plan))
        XCTAssertTrue(try ws.changesForReview(active).isEmpty, "The previous report no longer describes this copy.")

        // Both tasks started with 10 bytes. Each fits, but together they need 13.
        let first = UUID(), second = UUID()
        let a = try ws.taskFolder(first, round: round.id)
        let bFile = try ws.taskFolder(second, round: round.id).appendingPathComponent("other.txt")
        try write("Updated", to: a.appendingPathComponent("sample.txt"))
        try write("XY", to: bFile)
        let merged = try ws.mergeTask(first, round: round.id)
        XCTAssertThrowsError(try ws.mergeTask(second, round: round.id)) { error in
            guard case WorkspaceError.exceedsLimit = error else { return XCTFail("Expected the combined limit, got \(error)") }
        }
        XCTAssertEqual(try ws.changesForReview(active), merged)
        XCTAssertNil(try ws.merged(second, round: round.id))
        XCTAssertEqual(try Data(contentsOf: bFile), Data("XY".utf8))
        XCTAssertEqual(b.text("sample.txt"), "Manual")
        try write("X", to: bFile)
        try ws.mergeTask(second, round: round.id)
        let changes = try ws.changesForReview(active)
        XCTAssertEqual(changes.map(\.path), ["other.txt", "sample.txt"])
        try ws.acceptRound(round.id, original: b.flow.folder, reported: changes)
        XCTAssertEqual(b.text("sample.txt"), "Updated")
        XCTAssertEqual(b.text("other.txt"), "X")
        XCTAssertEqual(b.text("kept/keep.txt"), "Kept")
    }

    func testUnfinishedTasksCannotReopenThroughResumeOrAcceptBeforeAChoice() async throws {
        let b = try await awaitingRevision()
        b.state.archive.projectFlows[0].plan?.tasks.append(FlowTask(key: "later", roundKey: "one", title: "Later",
                                                                  member: .codex, goal: opinion))
        b.state.archive.projectFlows[0].paused = true
        let before = b.flow
        b.flows.resume(b.id)
        XCTAssertEqual(b.flow, before)
        b.flows.acceptRound(b.id)
        XCTAssertEqual(b.flow, before)
        XCTAssertFalse(exists(try roundCopy(b)))
        let answer = try XCTUnwrap(b.flows.missingCopy(b.id, for: .finishTasks)).choosing(.repeatTasks)
        b.flows.resume(b.id, decision: answer)
        try await waitUntil { !running && b.flow.step == .acceptance }
        try await acceptAll(b)
        XCTAssertEqual(b.text("sample.txt"), "Changed")
        XCTAssertEqual(b.text("other.txt"), "Second")
    }

    func testReplacingTheProjectOrRestoringTheCopyInvalidatesEarlierConsent() async throws {
        let b = try await awaitingRevision()
        let before = b.flow
        let saved = root.appendingPathComponent("saved")
        let first = try XCTUnwrap(b.flows.missingCopy(b.id, for: .revise)).choosing(.repeatTasks)
        try fm.moveItem(at: b.source, to: saved)
        try fm.copyItem(at: saved, to: b.source)
        XCTAssertFalse(b.flows.returnRound(b.id, opinion: opinion, decision: first))
        let second = try XCTUnwrap(b.flows.missingCopy(b.id, for: .revise)).choosing(.useCurrentFolder)
        let workspace = try ProjectWorkspace(root: XCTUnwrap(b.state.persistence).root, flowID: b.id)
        let work = try workspace.roundFolder(XCTUnwrap(b.flow.activeRound).id, original: b.flow.folder)
        try Data("Recovered".utf8).write(to: work.appendingPathComponent("sample.txt"))
        XCTAssertFalse(b.flows.returnRound(b.id, opinion: opinion, decision: second))
        XCTAssertEqual(b.flow, before)
        XCTAssertFalse(running)
        XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("sample.txt")), Data("Recovered".utf8))
    }

    func testApprovalDoesNotExtendToTasksAddedWhileTheQuestionIsOpen() async throws {
        let b = try await awaitingRevision()
        let old = try XCTUnwrap(b.flows.missingCopy(b.id, for: .revise)).choosing(.repeatTasks)
        let added = FlowTask(key: "unseen", roundKey: "one", title: "Late", member: .codex, goal: "Not in the question")
        b.state.archive.projectFlows[0].plan?.tasks.append(added)
        let before = b.flow
        XCTAssertFalse(b.flows.returnRound(b.id, opinion: opinion, decision: old))
        XCTAssertEqual(b.flow, before)
        XCTAssertFalse(running)
        XCTAssertFalse(exists(try roundCopy(b)))
    }

    func testAddedAndDeletedPathsStillUseTheExistingWholeRoundRule() async throws {
        let b = try await atAcceptance { folder in
            try Data("Changed".utf8).write(to: folder.appendingPathComponent("sample.txt"))
            try Data("New".utf8).write(to: folder.appendingPathComponent("new.txt"))
            try FileManager.default.removeItem(at: folder.appendingPathComponent("kept/keep.txt"))
        }
        XCTAssertNil(b.flow.activeRound?.reportedEdits)
        try fm.removeItem(at: try roundCopy(b))
        XCTAssertNil(try b.flows.missingCopy(b.id, for: .revise))
        let workspace = try ProjectWorkspace(root: XCTUnwrap(b.state.persistence).root, flowID: b.id)
        let round = try XCTUnwrap(b.flow.activeRound)
        XCTAssertFalse(try workspace.reopenRound(round.id, original: b.flow.folder, reported: round.changes))
        try fm.removeItem(at: try roundCopy(b))
        try Data("New".utf8).write(to: b.source.appendingPathComponent("new.txt"))
        XCTAssertFalse(try workspace.reopenRound(round.id, original: b.flow.folder, reported: round.changes))
        try fm.removeItem(at: try roundCopy(b))
        try fm.removeItem(at: b.source.appendingPathComponent("kept/keep.txt"))
        XCTAssertTrue(try workspace.reopenRound(round.id, original: b.flow.folder, reported: round.changes))
    }

    func testACompleteCopyNeverNeedsApprovalAndMissingEvidenceCannotAuthorizeItself() async throws {
        let b = try await atAcceptance()
        let round = try XCTUnwrap(b.flow.activeRound)
        XCTAssertNotNil(round.reportedEdits)
        XCTAssertNil(try b.flows.missingCopy(b.id, for: .addTask))
        try fm.removeItem(at: try roundCopy(b))
        let workspace = try ProjectWorkspace(root: XCTUnwrap(b.state.persistence).root, flowID: b.id)
        XCTAssertThrowsError(try workspace.reopenRound(round.id, original: b.flow.folder, reported: round.changes))
        XCTAssertFalse(exists(try roundCopy(b)))
    }

    func testAStateHolderWithoutAFileStoreCannotConfirmReportedEdits() async throws {
        let b = try await awaitingRevision()
        let state = InMemoryState(b.state.archive)
        let before = state.archive
        let engine = coordinator(state, b.runner)
        XCTAssertTrue(state.storageAvailable)
        XCTAssertNil(state.persistence)
        XCTAssertThrowsError(try engine.missingCopy(b.id, for: .revise))
        XCTAssertFalse(engine.returnRound(b.id, opinion: opinion))
        XCTAssertFalse(engine.addTask(b.id, member: .codex, goal: opinion))
        XCTAssertEqual(state.archive, before)
        XCTAssertEqual(state.saves, 0)
        XCTAssertFalse(running)
    }
}
