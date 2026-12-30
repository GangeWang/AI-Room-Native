import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

/// A project with real copies on the disk, scripted members and a state whose saves can be looked at or made to fail.
/// It has no tests of its own.
@MainActor
class ProjectFlowBenchCase: XCTestCase {
    let plan = """
    {"rounds":[{"key":"one","title":"Fixture round","goal":"Update fixture"}],
     "tasks":[{"key":"edit","round":"one","title":"Edit the fixture","member":"codex",
               "goal":"Update the fixture","files":["sample.txt"]}]}
    """
    let twoRounds = """
    {"rounds":[{"key":"one","title":"Fixture round","goal":"Update fixture"},{"key":"two","title":"Second","goal":"Another file"}],
     "tasks":[{"key":"edit","round":"one","title":"Edit the fixture","member":"codex","goal":"Update the fixture","files":["sample.txt"]},
              {"key":"next","round":"two","title":"New document","member":"codex","goal":"Create deliverable","files":["second.txt"]}]}
    """
    lazy var activity = ActivityState()
    var running: Bool { activity.flowRunning }
    var reports: [ProjectReport?] = []
    var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-flow-continue-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), "Timed out waiting.", file: file, line: line)
    }

    func makeSource() throws -> URL {
        let source = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("Original fixture".utf8).write(to: source.appendingPathComponent("sample.txt"))
        return source
    }

    struct Bench {
        let id: UUID
        let state: FailingState
        let runner: ScriptedRunner
        let flows: ProjectFlowCoordinator
        let source: URL
        @MainActor var flow: ProjectFlow { state.archive.projectFlows[0] }
        func text(_ path: String) -> String? { try? String(contentsOf: source.appendingPathComponent(path), encoding: .utf8) }
    }

    func coordinator(_ state: any SavedStateHolding, _ runner: ScriptedRunner, _ quotas: RecordingQuotaWaits? = nil) -> ProjectFlowCoordinator {
        ProjectFlowCoordinator(state: state, services: ProjectFlowServices(
            runner: runner, workspace: root, quotaWaits: quotas ?? RecordingQuotaWaits(), activity: activity,
            report: { [unowned self] in reports.append($0) }))
    }

    func members(plan: String, edit: @escaping (URL) throws -> Void) -> ScriptedRunner {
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
    func atAcceptance(plan: String? = nil, edit: @escaping (URL) throws -> Void = {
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
    func roundCopy(_ bench: Bench) throws -> URL {
        let round = try XCTUnwrap(bench.flow.plan?.rounds.first?.id)
        let project = try WorkspacePaths.project(XCTUnwrap(bench.state.persistence).root, bench.id)
        return WorkspacePaths.folder(WorkspacePaths.stages(in: project, tasks: false), round)
    }

    /// Use the live project's layout, including reserved short names on Windows.
    func limitedWorkspace(_ bench: Bench, files: Int = 2000, bytes: Int64 = 256 * 1024 * 1024) throws -> ProjectWorkspace {
        let live = try ProjectWorkspace(root: XCTUnwrap(bench.state.persistence).root, flowID: bench.id)
        func limited(_ stage: WorkspaceStaging) throws -> WorkspaceStaging {
            try WorkspaceStaging(storage: stage.storage, maximumFiles: files, maximumBytes: bytes,
                                 copies: WorkspaceCopies(), shortNames: true)
        }
        return try ProjectWorkspace(rounds: limited(live.rounds), tasks: limited(live.tasks))
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// The first call that matches waits until the returned continuation is finished.
    func hold(_ runner: ScriptedRunner, _ matches: @escaping (ScriptedRunner.Request) -> Bool) -> AsyncStream<Void>.Continuation {
        let latch = AsyncStream<Void>.makeStream(), answers = runner.script, calls = Counter()
        runner.script = { request in
            if matches(request), calls.next() == 1 { for await _ in latch.stream {} }
            return try await answers(request)
        }
        return latch.continuation
    }

    func writes(_ bench: Bench, _ text: String) -> Int {
        bench.runner.requests.filter { $0.access == .stagedWrite && $0.prompt.contains(text) }.count
    }

    /// Accepts the round and checks that nothing in it was left undone.
    func acceptAll(_ bench: Bench, _ flows: ProjectFlowCoordinator? = nil) async throws {
        XCTAssertEqual(bench.flow.step, .acceptance)
        XCTAssertEqual(bench.flow.activeRound?.status, .awaitingAcceptance)
        (flows ?? bench.flows).acceptRound(bench.id)
        try await waitUntil { !running && bench.flow.step == .completed }
        XCTAssertEqual(bench.flow.plan?.tasks.filter { $0.status != .done }.map(\.title), [])
    }

    /// Appends one line per call, so that work done twice or lost shows.
    func appending(_ count: Counter) -> (URL) throws -> Void {
        { folder in
            let file = folder.appendingPathComponent("sample.txt")
            try Data((String(contentsOf: file, encoding: .utf8) + "|\(count.next())").utf8).write(to: file)
        }
    }

    /// The files are in the project folder, but the project opens as if they were not. Whatever the owner does next has
    /// to start from what is really there.
    func acceptedWithoutSaving(_ bench: Bench) async throws -> ProjectFlowCoordinator {
        let saved = try XCTUnwrap(bench.state.saves.last)
        bench.state.failsToSave = true
        bench.flows.acceptRound(bench.id)
        try await waitUntil { !running }
        bench.state.archive = saved
        bench.state.failsToSave = false
        reports = []
        return coordinator(bench.state, bench.runner)
    }

    var said: [ProjectReport] { reports.compactMap { $0 } }
    func write(_ text: String, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    /// Two tasks of which the second needs the first, in a round where every task is reviewed.
    func reviewed(members: [MemberID] = [.claude, .codex],
                          _ script: @escaping (ScriptedRunner.Request) async throws -> String) async throws -> Bench {
        let plan = """
        {"rounds":[{"key":"one","title":"Fixture round","goal":"Update fixture"}],
         "tasks":[{"key":"first","round":"one","title":"FIRST","member":"codex","goal":"First goal","files":["sample.txt"]},
                  {"key":"second","round":"one","title":"SECOND","member":"claude","goal":"Second goal","files":["second.txt"],"dependencies":["first"]}]}
        """
        let source = try makeSource(), runner = ScriptedRunner(), plans = Counter()
        let state = try FailingState(root: root.appendingPathComponent("state", isDirectory: true))
        for agent in members where !state.archive.members.contains(where: { $0.agent == agent }) {
            state.archive.members.append(MemberCard(agent: agent, executor: .claude))
        }
        runner.script = { request in
            if request.access == .stagedWrite || request.prompt.contains("請複核") { return try await script(request) }
            return request.access == .readFiles && plans.next() == 1 ? plan : "FIXTURE-REPORT"
        }
        let flows = coordinator(state, runner)
        let id = try XCTUnwrap(flows.create(title: "Fixture project", folder: source.path, members: members, reviewLevel: .deep))
        flows.chooseLead(id, agent: .claude)
        try await waitUntil { !running }
        reports = []
        flows.confirmPlan(id, reviewLevel: .deep)
        return Bench(id: id, state: state, runner: runner, flows: flows, source: source)
    }

    static let returned = #"{"verdict":"changes","summary":"Needs a header","findings":[{"severity":"should-fix","location":"sample.txt","request":"Add a header line"}]}"#
    static let passed = #"{"verdict":"pass","summary":"Fine"}"#
}

/// Keeps every state it was given to save, unless saving is said to fail.
@MainActor
final class FailingState: SavedStateHolding {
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
final class UnconfirmedState: SavedStateHolding {
    var archive: SavedState
    var storageAvailable = true
    let persistence: LocalStateStore?
    private(set) var attempts = 0
    init(_ archive: SavedState, persistence: LocalStateStore?) { self.archive = archive; self.persistence = persistence }
    func persist() { attempts += 1 }
}

/// Empties a folder's `work` and then fails, as when another program keeps a file in `baseline` open.
final class HalfwayRemoval: FileManager, @unchecked Sendable {
    #if os(Windows)
    // Native file removal bypasses FileManager. Hold one file after the rename to interrupt cleanup.
    private var release: (() -> Void)?
    var fails = false { didSet { if !fails { release?(); release = nil } } }
    override func moveItem(at source: URL, to destination: URL) throws {
        try super.moveItem(at: source, to: destination)
        if fails && destination.deletingLastPathComponent().lastPathComponent == "discarded" {
            release = try WindowsFileFixture.denyDeletion(of: destination.appendingPathComponent("work/new.txt"))
        }
    }
    deinit { release?() }
    #else
    var fails = false
    #endif
    override func removeItem(at url: URL) throws {
        guard fails else { return try super.removeItem(at: url) }
        let work = url.appendingPathComponent("work", isDirectory: true)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: work.path)) ?? [] {
            try FileManager.default.removeItem(at: work.appendingPathComponent(name))
        }
        throw CocoaError(.fileWriteNoPermission)
    }
}
