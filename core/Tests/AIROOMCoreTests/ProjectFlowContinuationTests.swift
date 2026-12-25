import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

/// A project that stopped part-way (a failed call, the app closing, a copy that cannot be removed) has to be able to go on.
@MainActor
final class ProjectFlowContinuationTests: XCTestCase {
    private let plan = """
    {"rounds":[{"key":"one","title":"Fixture round","goal":"Update fixture"}],
     "tasks":[{"key":"edit","round":"one","title":"Edit the fixture","member":"codex",
               "goal":"Update the fixture","files":["sample.txt"]}]}
    """
    private let twoRounds = """
    {"rounds":[{"key":"one","title":"Fixture round","goal":"Update fixture"},{"key":"two","title":"Second","goal":"Another file"}],
     "tasks":[{"key":"edit","round":"one","title":"Edit the fixture","member":"codex","goal":"Update the fixture","files":["sample.txt"]},
              {"key":"next","round":"two","title":"New document","member":"codex","goal":"Create deliverable","files":["second.txt"]}]}
    """
    private lazy var activity = ActivityState()
    private var running: Bool { activity.flowRunning }
    private var reports: [ProjectReport?] = []
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-flow-continue-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), "Timed out waiting.", file: file, line: line)
    }

    private func makeSource() throws -> URL {
        let source = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("Original fixture".utf8).write(to: source.appendingPathComponent("sample.txt"))
        return source
    }


    private struct Bench {
        let id: UUID
        let state: FailingState
        let runner: ScriptedRunner
        let flows: ProjectFlowCoordinator
        let source: URL
        @MainActor var flow: ProjectFlow { state.archive.projectFlows[0] }
        func text(_ path: String) -> String? { try? String(contentsOf: source.appendingPathComponent(path), encoding: .utf8) }
    }

    private func coordinator(_ state: any SavedStateHolding, _ runner: ScriptedRunner, _ quotas: RecordingQuotaWaits? = nil) -> ProjectFlowCoordinator {
        ProjectFlowCoordinator(state: state, services: ProjectFlowServices(
            runner: runner, workspace: root, quotaWaits: quotas ?? RecordingQuotaWaits(), activity: activity,
            report: { [unowned self] in reports.append($0) }))
    }

    private func members(plan: String, edit: @escaping (URL) throws -> Void) -> ScriptedRunner {
        let runner = ScriptedRunner()
        runner.script = { request in
            if request.access == .stagedWrite {
                try edit(URL(fileURLWithPath: request.settings.workspacePath))
                return "Updated the fixture."
            }
            return request.agent == .claude && request.prompt.contains("Fixture project") && request.access == .readFiles
                && !request.prompt.contains("Updated the fixture.") ? plan : "FIXTURE-REPORT"
        }
        return runner
    }

    /// A project whose first round waits for the owner; `edit` is what the member did to the files.
    private func atAcceptance(plan: String? = nil, edit: @escaping (URL) throws -> Void = {
        try Data("Changed".utf8).write(to: $0.appendingPathComponent("sample.txt"))
    }) async throws -> Bench {
        let source = try makeSource()
        try FileManager.default.createDirectory(at: source.appendingPathComponent("kept"), withIntermediateDirectories: true)
        try Data("Kept".utf8).write(to: source.appendingPathComponent("kept/keep.txt"))
        let state = try FailingState(root: root.appendingPathComponent("state", isDirectory: true))
        let runner = members(plan: plan ?? self.plan, edit: edit)
        let flows = coordinator(state, runner)
        let id = try XCTUnwrap(flows.create(title: "Fixture project", folder: source.path, members: [.claude, .codex], reviewLevel: .standard))
        flows.chooseLead(id, agent: .claude)
        try await waitUntil { !running }
        flows.confirmPlan(id, reviewLevel: .standard)
        try await waitUntil { !running && state.archive.projectFlows.first?.step == .acceptance }
        reports = []
        return Bench(id: id, state: state, runner: runner, flows: flows, source: source)
    }

    /// The round's copy, as it lies on the disk.
    private func roundCopy(_ bench: Bench) throws -> URL {
        let round = try XCTUnwrap(bench.flow.plan?.rounds.first?.id)
        return try XCTUnwrap(bench.state.persistence).root.appendingPathComponent("flows/\(bench.id.uuidString)/rounds/\(round.uuidString)")
    }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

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
        #if os(Windows)
        throw XCTSkip("Folder permissions do not stop a removal on Windows.")
        #else
        let bench = try await atAcceptance()
        let copy = try roundCopy(bench), rounds = copy.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: copy.appendingPathComponent("baseline/kept").path)

        bench.flows.acceptRound(bench.id)

        try await waitUntil { !running }
        XCTAssertFalse(exists(copy))
        let discarded = rounds.appendingPathComponent("discarded")
        let left = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: discarded.path).first, "The removal was meant to fail.")
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: discarded.appendingPathComponent("\(left)/baseline/kept").path)
        XCTAssertEqual(bench.flow.step, .completed)
        XCTAssertEqual(bench.text("sample.txt"), "Changed")
        XCTAssertTrue(reports.isEmpty, "Nothing was refused: \(reports)")
        #endif
    }

    func testATaskCopyThatCannotBeRemovedDoesNotFailItsMerge() throws {
        #if os(Windows)
        throw XCTSkip("Folder permissions do not stop a removal on Windows.")
        #else
        let source = try makeSource(), space = try ProjectWorkspace(root: root.appendingPathComponent("store"), flowID: UUID())
        let round = UUID(), task = UUID()
        _ = try space.roundFolder(round, original: source.path)
        try Data("Changed".utf8).write(to: try space.taskFolder(task, round: round).appendingPathComponent("sample.txt"))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: space.tasks.storage.path)
        XCTAssertEqual(try space.mergeTask(task, round: round).map(\.path), ["sample.txt"])
        XCTAssertEqual(space.roundChanges(round).map(\.path), ["sample.txt"])

        // The next attempt at the task still starts from a fresh copy of the round.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: space.tasks.storage.path)
        let fresh = try space.taskFolder(task, round: round)
        XCTAssertEqual(try String(contentsOf: fresh.appendingPathComponent("sample.txt"), encoding: .utf8), "Changed")
        XCTAssertEqual(space.taskChanges(task), [])
        #endif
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

    func testAFileTheOwnerChangedIsStillAConflict() async throws {
        let bench = try await atAcceptance {
            try Data("Changed".utf8).write(to: $0.appendingPathComponent("sample.txt"))
            try Data("New".utf8).write(to: $0.appendingPathComponent("new.txt"))
        }
        try Data("New".utf8).write(to: bench.source.appendingPathComponent("new.txt"))
        try Data("By the owner".utf8).write(to: bench.source.appendingPathComponent("sample.txt"))

        bench.flows.acceptRound(bench.id)

        guard case .applyFailed(WorkspaceError.conflict(let files))? = reports.last else { return XCTFail("Expected a conflict, got \(reports)") }
        XCTAssertEqual(Set(files), ["sample.txt", "new.txt"])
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
        let kept = ["discarded-notes.txt", "discarded-manual-backup/keep.txt", "discarded-\(UUID().uuidString)/keep.txt", "discarded/keep.txt"]
            .map { storage.appendingPathComponent($0) }
        for file in kept {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("Mine".utf8).write(to: file)
        }

        try staging.discard(id: id)

        XCTAssertFalse(exists(staging.stageDirectory(id)))
        XCTAssertTrue(exists(staging.workingDirectory(other).appendingPathComponent("sample.txt")))
        for file in kept { XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Mine", file.path) }
    }

    /// Copies must not be moved, and then removed, through a link to some other place.
    func testDiscardingDoesNotFollowALink() throws {
        #if os(Windows)
        throw XCTSkip("Creating a link needs extra rights on Windows.")
        #else
        let source = try makeSource(), id = UUID(), elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        let storage = root.appendingPathComponent("rounds", isDirectory: true)
        let staging = try WorkspaceStaging(storage: storage), file = elsewhere.appendingPathComponent("\(UUID().uuidString)/keep.txt")
        _ = try staging.prepare(id: id, source: source)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("Mine".utf8).write(to: file)
        try FileManager.default.createSymbolicLink(at: storage.appendingPathComponent("discarded"), withDestinationURL: elsewhere)

        XCTAssertThrowsError(try staging.discard(id: id))

        XCTAssertTrue(exists(file))
        XCTAssertTrue(exists(staging.workingDirectory(id)))
        #endif
    }

    // MARK: A round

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
}

/// Keeps every state it was given to save, unless saving is said to fail.
@MainActor
private final class FailingState: SavedStateHolding {
    var archive = SavedState()
    var storageAvailable = true
    var failsToSave = false
    var saves: [SavedState] = []
    let persistence: LocalStateStore?
    init(root: URL) throws { persistence = try LocalStateStore(root: root, protector: BackupTestProtector()) }
    func persist() { if !failsToSave { saves.append(archive) } }
    func persistConfirmed() -> Bool { persist(); return !failsToSave }
}

/// A host with only what the protocol asks for: it saves without telling how that went.
@MainActor
private final class UnconfirmedState: SavedStateHolding {
    var archive: SavedState
    var storageAvailable = true
    let persistence: LocalStateStore?
    private(set) var attempts = 0
    init(_ archive: SavedState, persistence: LocalStateStore?) { self.archive = archive; self.persistence = persistence }
    func persist() { attempts += 1 }
}

/// Empties a folder's `work` and then fails, as when another program keeps a file in `baseline` open.
private final class HalfwayRemoval: FileManager, @unchecked Sendable {
    var fails = false
    override func removeItem(at url: URL) throws {
        guard fails else { return try super.removeItem(at: url) }
        let work = url.appendingPathComponent("work", isDirectory: true)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: work.path)) ?? [] {
            try FileManager.default.removeItem(at: work.appendingPathComponent(name))
        }
        throw CocoaError(.fileWriteNoPermission)
    }
}
