import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

/// A project that stopped part-way (a failed call, the app closing, a copy that cannot be removed) has to be able to go on.
@MainActor
final class ProjectFlowContinuationTests: ProjectFlowBenchCase {
    // MARK: The summary

    func testAFailedSummaryIsWrittenWhenTheOwnerContinues() async throws {
        let bench = try await atAcceptance()
        let answers = bench.runner.script
        bench.runner.script = { _ in throw CocoaError(.fileReadUnknown) }
        bench.flows.acceptRound(bench.id)
        try await waitUntil { !running }
        XCTAssertEqual(bench.text("sample.txt"), "Changed")
        XCTAssertEqual(bench.flow.step, .acceptance)
        XCTAssertTrue(bench.flow.lacksSummary && bench.flow.canContinue && bench.flow.paused)
        guard case .paused? = reports.last else { return XCTFail("Expected the reason, got \(reports)") }
        XCTAssertEqual(AttentionBuilder.items(state: bench.state.archive, cli: [:]).filter { $0.target == .project(bench.id) }.map(\.reason),
                       [.taskUnfinished(project: "Fixture project")])

        // It can fail again, and what was accepted stays accepted.
        bench.flows.resume(bench.id)
        try await waitUntil { !running }
        XCTAssertTrue(bench.flow.lacksSummary)

        bench.runner.script = answers
        let calls = bench.runner.requests.count
        bench.flows.resume(bench.id)
        try await waitUntil { !running }
        XCTAssertEqual(bench.runner.requests.count, calls + 1)
        XCTAssertEqual(bench.flow.step, .completed)
        XCTAssertEqual(bench.flow.completionReport, "FIXTURE-REPORT")
        XCTAssertFalse(bench.flow.paused || bench.flow.canContinue || bench.flow.lacksSummary)
        XCTAssertTrue(AttentionBuilder.items(state: bench.state.archive, cli: [:]).allSatisfy { $0.target != .project(bench.id) })
        XCTAssertEqual(bench.text("sample.txt"), "Changed")
    }

    /// Closing the app while the summary is written leaves an accepted round that is not even marked as paused.
    func testASummaryInterruptedByTheAppClosingCanBeWrittenLater() async throws {
        let bench = try await atAcceptance()
        bench.state.archive.projectFlows[0].plan?.rounds[0].status = .accepted
        XCTAssertFalse(bench.flow.paused)
        XCTAssertTrue(bench.flow.canContinue)
        let quotas = RecordingQuotaWaits()

        coordinator(bench.state, bench.runner, quotas).resume(bench.id)

        try await waitUntil { !running && bench.flow.step == .completed }
        XCTAssertEqual(quotas.cleared.map(\.1), [true])
    }

    // MARK: What is saved on the way

    /// The lines in the project's own meeting room.
    private func records(_ state: SavedState) -> [RoomEntry] { state.rooms.first { $0.projectID != nil }?.entries ?? [] }

    /// The app can stop right after any save. What it opens then must be a whole step, never half of one.
    func testEverySaveHoldsAWholeStep() async throws {
        let edits = Counter()
        let bench = try await atAcceptance(plan: twoRounds) {
            let count = edits.next()
            try Data("Edit \(count)".utf8).write(to: $0.appendingPathComponent(count < 3 ? "sample.txt" : "second.txt"))
        }
        bench.flows.returnRound(bench.id, opinion: "Once more")
        try await waitUntil { !running && bench.flow.step == .acceptance }
        bench.flows.acceptRound(bench.id)
        XCTAssertEqual(bench.flow.currentRound, 1)
        bench.flows.startRound(bench.id, note: "Go on")
        try await waitUntil { !running && bench.flow.step == .acceptance }
        bench.flows.acceptRound(bench.id)
        try await waitUntil { !running && bench.flow.step == .completed }
        XCTAssertEqual(bench.text("sample.txt"), "Edit 2")
        XCTAssertEqual(bench.text("second.txt"), "Edit 3")

        let saves = bench.state.saves.filter { !$0.projectFlows.isEmpty }
        let steps = Set(saves.map(\.projectFlows[0].step))
        XCTAssertTrue(steps.isSuperset(of: [.plan, .executing, .acceptance, .completed]), "\(steps)")
        let disk = try XCTUnwrap(bench.state.persistence)
        var recorded = 0
        for (index, save) in saves.enumerated() {
            let flow = save.projectFlows[0]
            try disk.save(save)
            XCTAssertEqual(try disk.load().projectFlows[0], flow, "Save \(index) needs repairing when it is opened.")
            XCTAssertEqual(flow.lacksSummary, flow.step == .acceptance && flow.plan?.rounds.last?.status == .accepted, "Save \(index)")
            guard index > 0, records(save).count != records(saves[index - 1]).count else { continue }
            recorded += 1
            XCTAssertNotEqual(flow, saves[index - 1].projectFlows[0], "Save \(index) records what the project does not have yet.")
        }
        XCTAssertEqual(recorded, 10, "The plan, two starts, three reports, a return, two acceptances and the summary.")
    }

    /// The owner's ruling and its line in the meeting room are one save too.
    func testARulingIsSavedWithItsRecord() async throws {
        let bench = try await atAcceptance()
        bench.state.archive.projectFlows[0].step = .executing
        bench.state.archive.projectFlows[0].plan?.rounds[0].status = .executing
        bench.state.archive.projectFlows[0].plan?.tasks[0].status = .disputed
        bench.state.archive.projectFlows[0].plan?.tasks[0].openFindings = [FlowFinding(id: "f1", severity: "should-fix", location: "sample.txt", request: "Header")]
        bench.state.archive.projectFlows[0].plan?.tasks[0].disputes = [FlowDispute(findingID: "f1", reason: "Not asked for")]
        bench.state.archive.projectFlows[0].paused = true
        bench.state.saves = []

        bench.flows.ruleDisputes(bench.id, taskID: try XCTUnwrap(bench.flow.plan?.tasks[0].id), verdicts: ["f1": .review])

        XCTAssertFalse(bench.state.saves.isEmpty)
        for save in bench.state.saves {
            XCTAssertEqual(save.projectFlows[0].plan?.tasks[0].status, .fixing)
            XCTAssertEqual(records(save).filter { $0.body.contains("【裁定") }.count, 1)
        }
    }

    /// Projects as 0.7.0 left them when it stopped between two saves of one step.
    private func interrupted(_ index: Int) throws -> ProjectFlow {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/interrupted-projects-0.7.0.json")
        var flow = try JSONDecoder().decode([ProjectFlow].self, from: Data(contentsOf: file))[index]
        flow.folder = try makeSource().path
        return flow
    }

    private func reopened(_ flow: ProjectFlow, edit: @escaping (URL) throws -> Void) throws -> Bench {
        let state = try FailingState(root: root.appendingPathComponent("state", isDirectory: true))
        state.archive.projectFlows = [flow]
        let runner = members(plan: twoRounds, edit: edit)
        return Bench(id: flow.id, state: state, runner: runner, flows: coordinator(state, runner), source: URL(fileURLWithPath: flow.folder))
    }

    /// The first round was accepted and the second not reached yet: the owner still decides how to start it.
    func testAnOldSaveBetweenTwoRoundsOffersTheNextOne() async throws {
        let bench = try reopened(interrupted(0)) { try Data("Second".utf8).write(to: $0.appendingPathComponent("second.txt")) }
        XCTAssertEqual(bench.flow.plan?.rounds.map(\.status), [.accepted, .pending])
        XCTAssertEqual(bench.flow.step, .executing)
        XCTAssertEqual(bench.flow.currentRound, 1)
        XCTAssertFalse(bench.flow.lacksSummary || bench.flow.canContinue)
        XCTAssertEqual(AttentionBuilder.items(state: bench.state.archive, cli: [:]).filter { $0.target == .project(bench.id) }.map(\.reason),
                       [.nextRound(project: "Fixture project")])

        bench.flows.startRound(bench.id, note: "")
        try await waitUntil { !running && bench.flow.step == .acceptance }
        bench.flows.acceptRound(bench.id)
        try await waitUntil { !running && bench.flow.step == .completed }
        XCTAssertEqual(bench.text("second.txt"), "Second")
        XCTAssertEqual(bench.flow.plan?.tasks.map(\.status), [.done, .done])
    }

    /// The report was written but the project did not say so yet: it goes to the owner as it is, and nothing runs again.
    func testAnOldSaveWithAFinishedReportGoesToAcceptance() async throws {
        let bench = try reopened(interrupted(1)) { _ in XCTFail("The round is finished.") }
        let round = try XCTUnwrap(bench.flow.activeRound)
        XCTAssertEqual(bench.flow.step, .acceptance)
        XCTAssertEqual(round.status, .awaitingAcceptance)
        XCTAssertEqual(round.report, "FIXTURE-REPORT")
        let space = try ProjectWorkspace(root: try XCTUnwrap(bench.state.persistence).root, flowID: bench.id)
        try Data("Changed".utf8).write(to: space.roundFolder(round.id, original: bench.flow.folder).appendingPathComponent("sample.txt"))

        bench.flows.acceptRound(bench.id)

        try await waitUntil { !running && bench.flow.step == .completed }
        XCTAssertEqual(bench.text("sample.txt"), "Changed")
        XCTAssertEqual(bench.runner.requests.count, 1, "Only the summary.")
    }

    // MARK: Writing and clearing

    /// The files are written, so a copy that stays behind is no reason to call the round refused.
    func testACopyThatCannotBeRemovedDoesNotFailTheAcceptance() async throws {
        let bench = try await atAcceptance()
        let copy = try roundCopy(bench), rounds = copy.deletingLastPathComponent()
        #if os(Windows)
        let release = try WindowsFileFixture.denyDeletion(of: copy.appendingPathComponent("baseline/kept/keep.txt"))
        defer { release() }
        #else
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: copy.appendingPathComponent("baseline/kept").path)
        #endif

        bench.flows.acceptRound(bench.id)

        try await waitUntil { !running }
        #if os(Windows)
        // NTFS can refuse the parent rename as well as the final removal.
        let retained = (try? FileManager.default.contentsOfDirectory(atPath: rounds.appendingPathComponent("discarded").path)) ?? []
        XCTAssertTrue(exists(copy) || retained.count == 1)
        #else
        XCTAssertFalse(exists(copy))
        let discarded = rounds.appendingPathComponent("discarded")
        let left = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: discarded.path).first, "The removal was meant to fail.")
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: discarded.appendingPathComponent("\(left)/baseline/kept").path)
        #endif
        XCTAssertEqual(bench.flow.step, .completed)
        XCTAssertEqual(bench.text("sample.txt"), "Changed")
        XCTAssertTrue(reports.isEmpty, "Nothing was refused: \(reports)")
    }

    func testATaskCopyThatCannotBeRemovedDoesNotFailItsMerge() throws {
        let source = try makeSource(), space = try ProjectWorkspace(root: root.appendingPathComponent("store"), flowID: UUID())
        let round = UUID(), task = UUID()
        _ = try space.roundFolder(round, original: source.path)
        try Data("Changed".utf8).write(to: try space.taskFolder(task, round: round).appendingPathComponent("sample.txt"))
        #if os(Windows)
        let release = try WindowsFileFixture.denyDeletion(of: space.tasks.workingDirectory(task).appendingPathComponent("sample.txt"))
        #else
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: space.tasks.storage.path)
        #endif
        XCTAssertEqual(try space.mergeTask(task, round: round).map(\.path), ["sample.txt"])
        XCTAssertEqual(try space.roundChanges(round).map(\.path), ["sample.txt"])

        // The next attempt at the task still starts from a fresh copy of the round.
        #if os(Windows)
        release()
        #else
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: space.tasks.storage.path)
        #endif
        let fresh = try space.taskFolder(task, round: round)
        XCTAssertEqual(try String(contentsOf: fresh.appendingPathComponent("sample.txt"), encoding: .utf8), "Changed")
        XCTAssertEqual(space.taskChanges(task), [])
    }

    /// The files are written but the state could not be saved. After a restart the round waits for the owner again.
    func testAnAcceptanceThatWasNotSavedCanBeRepeated() async throws {
        let bench = try await atAcceptance {
            try Data("Changed".utf8).write(to: $0.appendingPathComponent("sample.txt"))
            try Data("New".utf8).write(to: $0.appendingPathComponent("new.txt"))
            try FileManager.default.removeItem(at: $0.appendingPathComponent("kept/keep.txt"))
        }
        let saved = try XCTUnwrap(bench.state.saves.last, "The save before this one worked.")
        bench.state.failsToSave = true
        bench.flows.acceptRound(bench.id)
        try await waitUntil { !running }
        XCTAssertEqual(bench.text("sample.txt"), "Changed")
        XCTAssertTrue(exists(try roundCopy(bench)), "The saved state still needs the copy.")

        bench.state.archive = saved
        bench.state.failsToSave = false
        reports = []
        coordinator(bench.state, bench.runner).acceptRound(bench.id)

        try await waitUntil { !running && bench.flow.step == .completed }
        XCTAssertTrue(reports.isEmpty, "Its own files are no conflict: \(reports)")
        XCTAssertEqual(bench.text("sample.txt"), "Changed")
        XCTAssertEqual(bench.text("new.txt"), "New")
        XCTAssertNil(bench.text("kept/keep.txt"))
        XCTAssertFalse(exists(try roundCopy(bench)))
    }

    /// A host that does not say whether it saved has confirmed nothing, so the copy stays.
    func testACopyStaysWhenTheHostCannotConfirmTheSave() async throws {
        let bench = try await atAcceptance()
        let host = UnconfirmedState(bench.state.archive, persistence: bench.state.persistence)

        coordinator(host, bench.runner).acceptRound(bench.id)

        try await waitUntil { !running }
        XCTAssertEqual(host.archive.projectFlows[0].step, .completed)
        XCTAssertGreaterThan(host.attempts, 0)
        XCTAssertTrue(exists(try roundCopy(bench)))
    }

    private func twoFiles(_ count: Counter) -> (URL) throws -> Void {
        { folder in
            let version = count.next()
            try Data("Version \(version)".utf8).write(to: folder.appendingPathComponent("sample.txt"))
            if version == 1 { try Data("New".utf8).write(to: folder.appendingPathComponent("new.txt")) }
        }
    }

    func testARoundReturnedAfterAnUnsavedAcceptanceCanBeAccepted() async throws {
        let bench = try await atAcceptance(plan: twoRounds, edit: twoFiles(Counter()))
        let flows = try await acceptedWithoutSaving(bench)
        XCTAssertTrue(flows.returnRound(bench.id, opinion: "Revise it"))
        try await waitUntil { !running && bench.flow.step == .acceptance }
        XCTAssertEqual(try flows.roundChanges(bench.id).map(\.path), ["new.txt", "sample.txt"], "The report covers the whole round.")

        flows.acceptRound(bench.id)

        XCTAssertTrue(reports.compactMap { $0 }.isEmpty, "\(reports)")
        XCTAssertEqual(bench.flow.currentRound, 1)
        XCTAssertEqual(bench.text("sample.txt"), "Version 2")
        XCTAssertEqual(bench.text("new.txt"), "New")
    }

    func testATaskAddedAfterAnUnsavedAcceptanceStartsFromTheWrittenFiles() async throws {
        let bench = try await atAcceptance(plan: twoRounds, edit: twoFiles(Counter()))
        let flows = try await acceptedWithoutSaving(bench)
        XCTAssertTrue(flows.addTask(bench.id, member: .codex, goal: "One more thing"))
        try await waitUntil { !running && bench.flow.step == .acceptance }
        flows.acceptRound(bench.id)
        XCTAssertEqual(bench.flow.currentRound, 1)
        XCTAssertEqual(bench.text("sample.txt"), "Version 2")
    }

    /// Only what is known to be written moves the baseline: an edit of the owner's own is never overwritten.
    func testAnEditAfterAnUnsavedAcceptanceStaysAConflict() async throws {
        let bench = try await atAcceptance(plan: twoRounds, edit: twoFiles(Counter()))
        let flows = try await acceptedWithoutSaving(bench), sample = bench.source.appendingPathComponent("sample.txt")
        try Data("By the owner".utf8).write(to: sample)
        flows.returnRound(bench.id, opinion: "Revise it")
        try await waitUntil { !running && bench.flow.step == .acceptance }

        flows.acceptRound(bench.id)

        guard case .applyFailed(WorkspaceError.conflict(let files))? = reports.last else { return XCTFail("Expected a conflict, got \(reports)") }
        XCTAssertEqual(files, ["sample.txt"])
        XCTAssertEqual(bench.text("sample.txt"), "By the owner")
        XCTAssertEqual(bench.flow.currentRound, 0)
        // The preview shows what the round started from; with that back in place it can be accepted.
        let before = try XCTUnwrap(flows.preview(bench.id, path: "sample.txt")).before
        try Data(before.utf8).write(to: sample)
        flows.acceptRound(bench.id)
        XCTAssertEqual(bench.flow.currentRound, 1)
        XCTAssertEqual(bench.text("sample.txt"), "Version 2")
    }

    /// A project folder that cannot be read says nothing about what is written, so the round waits as it is.
    func testReturningNeedsTheProjectFolder() async throws {
        let bench = try await atAcceptance(), away = root.appendingPathComponent("away")
        try FileManager.default.moveItem(at: bench.source, to: away)
        XCTAssertFalse(bench.flows.returnRound(bench.id, opinion: "Revise it"))
        guard case .applyFailed? = reports.last else { return XCTFail("Expected the reason, got \(reports)") }
        XCTAssertEqual(bench.flow.activeRound?.status, .awaitingAcceptance)
        XCTAssertEqual(bench.flow.activeRound?.userOpinion, "")
        try FileManager.default.moveItem(at: away, to: bench.source)
        XCTAssertTrue(bench.flows.returnRound(bench.id, opinion: "Revise it"))
        try await waitUntil { !running && bench.flow.step == .acceptance }
    }

    func testAFileTheOwnerChangedIsStillAConflict() async throws {
        let bench = try await atAcceptance {
            try Data("Changed".utf8).write(to: $0.appendingPathComponent("sample.txt"))
            try Data("New".utf8).write(to: $0.appendingPathComponent("new.txt"))
        }
        try Data("New".utf8).write(to: bench.source.appendingPathComponent("new.txt"))
        try Data("By the owner".utf8).write(to: bench.source.appendingPathComponent("sample.txt"))

        bench.flows.acceptRound(bench.id)

        guard case .applyFailed(WorkspaceError.conflict(let files))? = reports.last else { return XCTFail("Expected a conflict, got \(reports)") }
        XCTAssertEqual(files, ["sample.txt"], "The other file already is what the round would write.")
        XCTAssertEqual(bench.text("sample.txt"), "By the owner")
        XCTAssertEqual(bench.flow.activeRound?.status, .awaitingAcceptance)
        XCTAssertTrue(exists(try roundCopy(bench)))
    }

    /// Half a copy would look like one in which a member had deleted the missing files.
    func testARemovalThatStopsHalfwayLeavesNothingToWriteBack() throws {
        let source = try makeSource(), files = HalfwayRemoval(), id = UUID()
        let storage = root.appendingPathComponent("rounds", isDirectory: true)
        let staging = try WorkspaceStaging(storage: storage, copies: WorkspaceCopies(manager: files))
        try Data("New".utf8).write(to: try staging.prepare(id: id, source: source).appendingPathComponent("new.txt"))
        XCTAssertEqual(try staging.apply(id: id, original: source).map(\.path), ["new.txt"])
        files.fails = true

        XCTAssertNoThrow(try staging.discard(id: id))

        XCTAssertFalse(exists(staging.stageDirectory(id)))
        XCTAssertThrowsError(try staging.apply(id: id, original: source))
        XCTAssertTrue(exists(source.appendingPathComponent("sample.txt")), "The project's own file must survive.")
        // The next discard also clears what this one had to leave.
        let discarded = storage.appendingPathComponent("discarded")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: discarded.path).count, 1)
        files.fails = false
        _ = try staging.prepare(id: id, source: source)
        try staging.discard(id: id)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: discarded.path), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.path), ["discarded"])
    }

    func testDiscardingLeavesWhatItDidNotPutThere() throws {
        let source = try makeSource(), id = UUID(), other = UUID()
        let storage = root.appendingPathComponent("rounds", isDirectory: true)
        let staging = try WorkspaceStaging(storage: storage)
        _ = try staging.prepare(id: id, source: source)
        _ = try staging.prepare(id: other, source: source)
        let kept = ["discarded-notes.txt", "discarded-manual-backup/keep.txt", "discarded-\(UUID().uuidString)/keep.txt", "discarded/keep.txt",
                    "discarded/\(UUID().uuidString)", "discarded/mine/keep.txt"]
            .map { storage.appendingPathComponent($0) }
        for file in kept {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("Mine".utf8).write(to: file)
        }

        try staging.discard(id: id)

        XCTAssertFalse(exists(staging.stageDirectory(id)))
        XCTAssertTrue(exists(staging.workingDirectory(other).appendingPathComponent("sample.txt")))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.appendingPathComponent("discarded").path).count, 3, "Only the copy is gone.")
        for file in kept { XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Mine", file.path) }
    }

    /// Copies must not be moved, and then removed, through a link to some other place.
    func testDiscardingDoesNotFollowALink() throws {
        let source = try makeSource(), id = UUID(), elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        let storage = root.appendingPathComponent("rounds", isDirectory: true)
        let staging = try WorkspaceStaging(storage: storage), file = elsewhere.appendingPathComponent("\(UUID().uuidString)/keep.txt")
        _ = try staging.prepare(id: id, source: source)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("Mine".utf8).write(to: file)
        #if os(Windows)
        try WindowsFileFixture.junction(at: storage.appendingPathComponent("discarded"), to: elsewhere)
        #else
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: elsewhere.path)
        try FileManager.default.createSymbolicLink(at: storage.appendingPathComponent("discarded"), withDestinationURL: elsewhere)
        #endif

        XCTAssertThrowsError(try staging.discard(id: id))

        XCTAssertTrue(exists(file))
        #if !os(Windows)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: elsewhere.path)[.posixPermissions] as? Int, 0o755)
        #endif
        XCTAssertTrue(exists(staging.workingDirectory(id)))
    }

    // MARK: What the owner adds while work goes on

    func testATaskAddedDuringTheReportIsDoneAndReportedOn() async throws {
        for pauses in [false, true] {
            try await setUp()
            let bench = try await atAcceptance(), report = hold(bench.runner) { $0.access == .readFiles }
            bench.flows.returnRound(bench.id, opinion: "Again")
            try await waitUntil { bench.flow.activeRound?.status == .checking }
            XCTAssertTrue(bench.flows.addTask(bench.id, member: .claude, goal: "LATE-TASK"))
            if pauses { bench.flows.pause(bench.id) }
            report.finish()
            if pauses {
                try await waitUntil { !running }
                XCTAssertEqual(writes(bench, "LATE-TASK"), 0)
                XCTAssertTrue(bench.flow.step == .executing && bench.flow.paused && bench.flow.canContinue)
                bench.flows.resume(bench.id)
            }
            try await waitUntil { !running && bench.flow.step == .acceptance }
            XCTAssertEqual(writes(bench, "LATE-TASK"), 1)
            XCTAssertTrue(bench.runner.requests.last { $0.access == .readFiles }?.prompt.contains("LATE-TASK") == true, "The report covers it.")
            try await acceptAll(bench)
        }
    }

    /// The round goes back to work, also when a pause asked for during the report was never lifted.
    func testATaskAddedWhileTheRoundWaitsForTheOwnerIsDoneFirst() async throws {
        let bench = try await atAcceptance()
        bench.state.archive.projectFlows[0].paused = true
        XCTAssertTrue(bench.flows.addTask(bench.id, member: .claude, goal: "LATE-TASK"))
        try await waitUntil { !running && bench.flow.step == .acceptance }
        XCTAssertEqual(writes(bench, "LATE-TASK"), 1)
        XCTAssertNil(reports.compactMap { $0 }.first)
        try await acceptAll(bench)
    }

    /// Up to 0.7.0 such a round could be saved, and accepted, with the task still to do.
    func testARoundWithATaskLeftIsNotAccepted() async throws {
        let bench = try await atAcceptance()
        let left = FlowTask(key: "late", roundKey: "one", title: "Late", member: .claude, goal: "LATE-TASK")
        bench.state.archive.projectFlows[0].plan?.tasks.append(left)
        let disk = try XCTUnwrap(bench.state.persistence)
        try disk.save(bench.state.archive)
        for resumes in [false, true] {
            bench.state.archive = try disk.load()
            XCTAssertEqual(bench.flow.step, .acceptance)
            XCTAssertTrue(bench.flow.canContinue)
            reports = []
            if resumes { bench.flows.resume(bench.id) } else { bench.flows.acceptRound(bench.id) }
            XCTAssertEqual(bench.text("sample.txt"), "Original fixture")
            XCTAssertEqual(bench.flow.step, .executing)
            if !resumes { guard case .openTasks? = reports.last else { return XCTFail("Expected the reason, got \(reports)") } }
            try await waitUntil { !running && bench.flow.step == .acceptance }
            XCTAssertFalse(bench.flow.canContinue)
        }
        XCTAssertEqual(writes(bench, "LATE-TASK"), 1, "The second time its work is in the round already.")
        try await acceptAll(bench)
    }

    /// Each requirement reaches the member once as new, on the copy that has the work so far.
    func testARequirementAddedDuringTheWorkReachesTheMember() async throws {
        let bench = try await atAcceptance(edit: appending(Counter()))
        let first = hold(bench.runner) { $0.access == .stagedWrite && $0.prompt.contains("Again") }
        let second = hold(bench.runner) { $0.prompt.contains("ADDED-ONE") }
        bench.flows.returnRound(bench.id, opinion: "Again")
        try await waitUntil { bench.flow.plan?.tasks.last?.status == .running && bench.runner.requests.last?.access == .stagedWrite }
        XCTAssertTrue(bench.flows.supplementTask(bench.id, member: .codex, text: "ADDED-ONE"))
        first.finish()
        try await waitUntil { writes(bench, "ADDED-ONE") == 1 }
        XCTAssertEqual(bench.flow.plan?.tasks.last?.status, .fixing)
        XCTAssertTrue(bench.flows.supplementTask(bench.id, member: .codex, text: "ADDED-TWO"))
        second.finish()
        try await waitUntil { !running && bench.flow.step == .acceptance }

        let calls = bench.runner.requests.filter { $0.access == .stagedWrite }.map(\.prompt)
        guard calls.count == 4 else { return XCTFail("The task, the revision, and one more for each requirement, got \(calls.count)") }
        XCTAssertFalse(calls[1].contains("不要重做"))
        XCTAssertTrue(calls[2].contains("不要重做") && calls[2].contains("ADDED-ONE"))
        let last = try XCTUnwrap(calls.last?.components(separatedBy: "不要重做"))
        XCTAssertTrue(last[0].contains("ADDED-ONE") && !last[1].contains("ADDED-ONE") && last[1].contains("ADDED-TWO"))
        try await acceptAll(bench)
        XCTAssertEqual(bench.text("sample.txt"), "Original fixture|1|2|3|4")
        XCTAssertEqual(bench.flow.plan?.tasks.last?.unsentSupplements, [])
    }

    /// The first part of the work is kept when the call for the added requirement fails.
    func testARequirementWhoseCallFailedIsAskedForAgain() async throws {
        let bench = try await atAcceptance(edit: appending(Counter())), answers = bench.runner.script, fails = Counter()
        bench.runner.script = { request in
            if request.prompt.contains("ADDED"), request.access == .stagedWrite, fails.next() == 1 { throw CocoaError(.fileReadUnknown) }
            return try await answers(request)
        }
        let first = hold(bench.runner) { $0.access == .stagedWrite }
        bench.flows.returnRound(bench.id, opinion: "Again")
        try await waitUntil { bench.runner.requests.last?.access == .stagedWrite && bench.flow.plan?.tasks.last?.status == .running }
        XCTAssertTrue(bench.flows.supplementTask(bench.id, member: .codex, text: "ADDED"))
        first.finish()
        try await waitUntil { !running }
        XCTAssertEqual(bench.flow.plan?.tasks.last?.status, .failed)
        XCTAssertTrue(bench.flow.canContinue)
        // Something more can be added to a task that is stopped.
        XCTAssertTrue(bench.flows.supplementTask(bench.id, member: .codex, text: "MORE"))

        bench.flows.resume(bench.id)

        try await waitUntil { !running && bench.flow.step == .acceptance }
        XCTAssertEqual(writes(bench, "MORE"), 1)
        XCTAssertEqual(writes(bench, "ADDED"), 2)
        try await acceptAll(bench)
        XCTAssertEqual(bench.text("sample.txt"), "Original fixture|1|2|3")
    }

    /// With a review of every task: what comes during the review is done, and reviewed, before the merge.
    func testARequirementAddedDuringTheReviewIsDoneAndReviewed() async throws {
        let source = try makeSource(), state = try FailingState(root: root.appendingPathComponent("state", isDirectory: true))
        let write = appending(Counter()), plans = Counter()
        let runner = ScriptedRunner()
        runner.script = { [plan] request in
            if request.access == .stagedWrite {
                try write(URL(fileURLWithPath: request.settings.workspacePath))
                return "Updated the fixture."
            }
            if request.prompt.contains("請複核") { return #"{"verdict":"pass","summary":"Fine"}"# }
            return request.access == .readFiles && plans.next() == 1 ? plan : "FIXTURE-REPORT"
        }
        let review = hold(runner) { $0.prompt.contains("請複核") }
        let flows = coordinator(state, runner)
        let id = try XCTUnwrap(flows.create(title: "Fixture project", folder: source.path, members: [.claude, .codex], reviewLevel: .deep))
        flows.chooseLead(id, agent: .claude)
        try await waitUntil { !running }
        flows.confirmPlan(id, reviewLevel: .deep)
        let bench = Bench(id: id, state: state, runner: runner, flows: flows, source: source)
        try await waitUntil { bench.flow.plan?.tasks[0].status == .reviewing }
        XCTAssertTrue(flows.supplementTask(id, member: .codex, text: "ADDED"))
        review.finish()
        try await waitUntil { !running && bench.flow.step == .acceptance }

        XCTAssertEqual(writes(bench, "ADDED"), 1)
        let reviews = runner.requests.filter { $0.prompt.contains("請複核") }.map(\.prompt)
        XCTAssertEqual(reviews.count, 2)
        XCTAssertTrue(reviews.last?.contains("ADDED") == true, "The reviewer knows of the requirement too.")
        XCTAssertEqual(bench.flow.plan?.tasks[0].returns, 0, "Nothing was sent back.")
        try await acceptAll(bench)
        XCTAssertEqual(bench.text("sample.txt"), "Original fixture|1|2")
    }

    /// "The current task" is one of the round being worked on, not of a round that has not started.
    func testARequirementNeverGoesToALaterRound() async throws {
        let bench = try await atAcceptance(plan: twoRounds)
        XCTAssertFalse(bench.flows.supplementTask(bench.id, member: .codex, text: "ADDED"))
        guard case .noTargetTask? = reports.last else { return XCTFail("Expected the reason, got \(reports)") }
        XCTAssertEqual(bench.flow.plan?.tasks.map(\.supplements), [[], []])
        bench.flows.acceptRound(bench.id)
        // The next round is the current one now, and waits to be started.
        XCTAssertTrue(bench.flows.supplementTask(bench.id, member: .codex, text: "ADDED"))
        bench.flows.startRound(bench.id, note: "")
        try await waitUntil { !running && bench.flow.step == .acceptance }
        XCTAssertEqual(writes(bench, "ADDED"), 1)
    }

    // MARK: A round

    /// The saved state can be older than the files by any number of saves. Continuing from any of them must neither
    /// do a task again on top of its own work nor lose one.
    func testContinuingFromAnyEarlierSaveDoesNoTaskTwice() async throws {
        let twoTasks = """
        {"rounds":[{"key":"one","title":"Fixture round","goal":"Update fixture"}],
         "tasks":[{"key":"edit","round":"one","title":"Edit the fixture","member":"codex","goal":"First","files":["sample.txt"]},
                  {"key":"more","round":"one","title":"Edit it again","member":"claude","goal":"Second","files":["sample.txt"],"dependencies":["edit"]}]}
        """
        let bench = try await atAcceptance(plan: twoTasks, edit: appending(Counter()))
        let copy = try roundCopy(bench).appendingPathComponent("work/sample.txt")
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "Original fixture|1|2")
        let saves = bench.state.saves.filter { $0.projectFlows.first?.plan != nil }, disk = try XCTUnwrap(bench.state.persistence)
        XCTAssertGreaterThan(Set(saves.map { $0.projectFlows[0].plan!.tasks.map(\.status) }).count, 4)
        for (index, save) in saves.enumerated() {
            try disk.save(save)
            bench.state.archive = try disk.load()
            let flows = coordinator(bench.state, bench.runner)
            if bench.flow.step == .plan { flows.confirmPlan(bench.id, reviewLevel: .standard) } else { flows.resume(bench.id) }
            try await waitUntil { !running }
            XCTAssertEqual(bench.flow.step, .acceptance, "Save \(index)")
            XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "Original fixture|1|2", "Save \(index)")
        }
        XCTAssertEqual(bench.runner.requests.filter { $0.access == .stagedWrite }.count, 2)
        try await acceptAll(bench)
        XCTAssertEqual(bench.text("sample.txt"), "Original fixture|1|2")
    }

    /// A merge that cannot be remembered did not happen: the round's copy stays as it was and the task's work is kept.
    func testAMergeThatCannotBeRememberedIsUndone() throws {
        let source = try makeSource(), space = try ProjectWorkspace(root: root.appendingPathComponent("store"), flowID: UUID())
        let round = UUID(), task = UUID()
        _ = try space.roundFolder(round, original: source.path)
        let work = try space.taskFolder(task, round: round).appendingPathComponent("sample.txt")
        try Data("Changed".utf8).write(to: work)
        let marks = space.rounds.stageDirectory(round).appendingPathComponent("merged")
        try Data().write(to: marks)

        XCTAssertThrowsError(try space.mergeTask(task, round: round))

        XCTAssertNil(try space.merged(task, round: round))
        XCTAssertEqual(try space.roundChanges(round), [])
        XCTAssertEqual(try String(contentsOf: work, encoding: .utf8), "Changed")
        try FileManager.default.removeItem(at: marks)
        XCTAssertEqual(try space.mergeTask(task, round: round).map(\.path), ["sample.txt"])
        XCTAssertEqual(try space.merged(task, round: round), 0)
    }

    /// Nothing marks a round that was running when the app closed; it has to be offered for continuing all the same.
    func testARoundInterruptedByTheAppClosingCanGoOn() async throws {
        let bench = try await atAcceptance()
        for status in [FlowRoundStatus.executing, .checking] {
            bench.state.archive.projectFlows[0].step = .executing
            bench.state.archive.projectFlows[0].plan?.rounds[0].status = status
            if status == .executing { bench.state.archive.projectFlows[0].plan?.tasks[0].status = .running }
            XCTAssertFalse(bench.flow.paused)
            XCTAssertTrue(bench.flow.canContinue)
            coordinator(bench.state, bench.runner).resume(bench.id)
            try await waitUntil { !running && bench.flow.step == .acceptance }
            XCTAssertEqual(bench.flow.activeRound?.status, .awaitingAcceptance)
        }
    }

    func testOnlyWorkThatStoppedPartwayCanBeContinued() throws {
        var flow = ProjectFlow(title: "Project", folder: root.path, members: [.claude, .codex])
        XCTAssertFalse(flow.canContinue)
        let round = FlowRound(key: "one", title: "First", goal: "Test")
        let first = FlowTask(key: "a", roundKey: "one", title: "A", member: .codex, goal: "A")
        let second = FlowTask(key: "b", roundKey: "one", title: "B", member: .claude, goal: "B")
        func check(_ step: FlowStep, _ status: FlowRoundStatus, _ tasks: [FlowTaskStatus], paused: Bool = false, _ expected: Bool, line: UInt = #line) {
            flow.step = step
            flow.paused = paused
            flow.plan = FlowPlan(objective: "Plan", scope: "Test", deliverables: [], acceptance: [], rounds: [round], tasks: [first, second])
            flow.plan?.rounds[0].status = status
            for (index, status) in tasks.enumerated() { flow.plan?.tasks[index].status = status }
            XCTAssertEqual(flow.canContinue, expected, line: line)
        }
        check(.plan, .pending, [.pending, .pending], false)
        check(.executing, .pending, [.pending, .pending], false)
        check(.executing, .executing, [.running, .pending], true)
        check(.executing, .executing, [.done, .done], true)
        check(.executing, .executing, [.done, .disputed], false)
        check(.executing, .executing, [.done, .disputed], paused: true, true)
        check(.executing, .executing, [.fixing, .disputed], true)
        check(.executing, .checking, [.done, .done], true)
        check(.acceptance, .awaitingAcceptance, [.done, .done], false)
        check(.acceptance, .accepted, [.done, .done], true)
        check(.completed, .accepted, [.done, .done], false)

        // One accepted round is not a finished project.
        check(.acceptance, .accepted, [.done, .done], true)
        flow.plan?.rounds.append(FlowRound(key: "two", title: "Second", goal: "Test"))
        XCTAssertFalse(flow.lacksSummary || flow.canContinue)
        flow.plan?.rounds = []
        XCTAssertFalse(flow.lacksSummary || flow.canContinue)
    }

    func testPauseAndStopOnlyAffectTheRunningProjectAndOnlyUntilItSettles() async throws {
        let b = try await atAcceptance()
        var other = ProjectFlow(title: "Other", folder: b.source.path, members: [.claude, .codex])
        other.step = .executing
        other.plan = b.flow.plan
        other.plan?.rounds[0].status = .executing
        b.state.archive.projectFlows.append(other)
        XCTAssertNil(b.flows.runningProjectID)
        b.flows.pause(other.id)
        XCTAssertEqual(b.state.archive.projectFlows.last, other)
        let latch = hold(b.runner) { $0.access == .stagedWrite }
        defer { latch.finish() }
        XCTAssertTrue(b.flows.returnRound(b.id, opinion: "Update"))
        try await waitUntil { b.runner.requests.last?.access == .stagedWrite }
        let work = try XCTUnwrap(b.runner.requests.last?.id)
        XCTAssertEqual(b.flows.runningProjectID, b.id)
        let old = b.state.archive, count = b.state.saves.count
        b.state.storageAvailable = false
        b.flows.pause(b.id)
        XCTAssertFalse(b.flow.paused, "An active ID must not bypass suspended edits")
        b.state.storageAvailable = true
        b.flows.pause(other.id)
        b.flows.stop(other.id)
        XCTAssertEqual(b.state.archive, old)
        XCTAssertEqual(b.state.saves.count, count)
        XCTAssertFalse(b.runner.cancellations.contains(work))
        b.flows.pause(b.id)
        XCTAssertTrue(b.flow.paused)
        XCTAssertEqual(b.state.archive.projectFlows.last, other)
        XCTAssertFalse(b.runner.cancellations.contains(work))
        b.flows.stop(b.id)
        XCTAssertTrue(b.runner.cancellations.contains(work))
        XCTAssertEqual(b.flows.runningProjectID, b.id)
        latch.finish()
        try await waitUntil { !running }
        XCTAssertNil(b.flows.runningProjectID)
        XCTAssertEqual(b.state.archive.projectFlows.last, other)
    }

    func testLateControlsCannotCancelTheNextProjectAndGlobalStopStillWorks() async throws {
        let b = try await atAcceptance()
        let second = try XCTUnwrap(b.flows.create(title: "Second", folder: b.source.path,
                                                   members: [.claude, .codex], reviewLevel: .standard))
        let gate = hold(b.runner) { $0.access == .readFiles }
        defer { gate.finish() }
        let calls = b.runner.requests.count
        b.flows.chooseLead(second, agent: .claude)
        try await waitUntil { b.runner.requests.count == calls + 1 }
        let plan = try XCTUnwrap(b.runner.requests.last)
        b.flows.stop(b.id)
        b.flows.pause(b.id)
        XCTAssertFalse(b.runner.cancellations.contains(plan.id))
        XCTAssertEqual(b.flows.runningProjectID, second)
        b.flows.stop()
        XCTAssertTrue(b.runner.cancellations.contains(plan.id))
        gate.finish()
        try await waitUntil { !running }
        XCTAssertNil(b.flows.runningProjectID)
        XCTAssertFalse(try XCTUnwrap(b.state.archive.projectFlows.first { $0.id == b.id }).paused)
    }
}
