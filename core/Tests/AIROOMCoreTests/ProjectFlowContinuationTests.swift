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

    private func coordinator(_ state: FailingState, _ runner: ScriptedRunner, _ quotas: RecordingQuotaWaits? = nil) -> ProjectFlowCoordinator {
        ProjectFlowCoordinator(state: state, services: ProjectFlowServices(
            runner: runner, workspace: root, quotaWaits: quotas ?? RecordingQuotaWaits(), activity: activity,
            report: { [unowned self] in reports.append($0) }))
    }

    /// A project whose only round waits for the owner; `edit` is what the member did to the files.
    private func atAcceptance(edit: @escaping (URL) throws -> Void = { try Data("Changed".utf8).write(to: $0.appendingPathComponent("sample.txt")) }) async throws -> Bench {
        let source = try makeSource()
        try FileManager.default.createDirectory(at: source.appendingPathComponent("kept"), withIntermediateDirectories: true)
        try Data("Kept".utf8).write(to: source.appendingPathComponent("kept/keep.txt"))
        let state = try FailingState(root: root.appendingPathComponent("state", isDirectory: true))
        let runner = ScriptedRunner()
        runner.script = { [plan] request in
            if request.access == .stagedWrite {
                try edit(URL(fileURLWithPath: request.settings.workspacePath))
                return "Updated the fixture."
            }
            return request.agent == .claude && request.prompt.contains("Fixture project") && request.access == .readFiles
                && !request.prompt.contains("Updated the fixture.") ? plan : "FIXTURE-REPORT"
        }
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
        let left = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: rounds.path).first, "The removal was meant to fail.")
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: rounds.appendingPathComponent("\(left)/baseline/kept").path)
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
        let bench = try await atAcceptance()
        let saved = bench.state.archive
        bench.state.lastSaveFailed = true
        bench.flows.acceptRound(bench.id)
        try await waitUntil { !running }
        XCTAssertEqual(bench.text("sample.txt"), "Changed")
        XCTAssertTrue(exists(try roundCopy(bench)), "The saved state still needs the copy.")

        bench.state.archive = saved
        bench.state.lastSaveFailed = false
        reports = []
        coordinator(bench.state, bench.runner).acceptRound(bench.id)

        try await waitUntil { !running && bench.flow.step == .completed }
        XCTAssertTrue(reports.isEmpty, "Its own files are no conflict: \(reports)")
        XCTAssertEqual(bench.text("sample.txt"), "Changed")
        XCTAssertFalse(exists(try roundCopy(bench)))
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
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.path).count, 1)
        files.fails = false
        _ = try staging.prepare(id: id, source: source)
        try staging.discard(id: id)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.path), [])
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
    }
}

/// Keeps what it is given, also when a save is said to have failed.
@MainActor
private final class FailingState: SavedStateHolding {
    var archive = SavedState()
    var storageAvailable = true
    var lastSaveFailed = false
    let persistence: LocalStateStore?
    init(root: URL) throws { persistence = try LocalStateStore(root: root, protector: BackupTestProtector()) }
    func persist() {}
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
