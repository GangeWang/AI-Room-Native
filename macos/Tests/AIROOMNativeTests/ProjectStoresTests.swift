import Combine
import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

final class ProjectStoresTests: XCTestCase {
    private let plan = """
    {"rounds":[{"key":"one","title":"Fixture round","goal":"Update fixture"}],
     "tasks":[{"key":"edit","round":"one","title":"Edit the fixture","member":"codex",
               "goal":"Update the fixture","files":["sample.txt"]}]}
    """

    @MainActor
    func testProjectRoomStagesWorkAndOnlyWritesAfterAcceptance() async throws {
        let runner = FakeCLIRunner([
            .claude: .init(result: .success(CLIRunResult(text: plan))),
            .codex: .init(result: .success(CLIRunResult(text: "Updated the fixture.")), waitsForRelease: true),
        ])
        defer { runner.requests.forEach { runner.release($0.id) } }
        let (model, persistence, source) = try await makeModel(runner: runner)
        let project = model.projectFlow

        project.createFlow(title: "Fixture project", folder: source.deletingLastPathComponent().path,
                           members: [.claude, .codex], reviewLevel: .standard)
        let flow = try XCTUnwrap(project.flows.first)
        let room = try XCTUnwrap(project.room(for: flow))
        XCTAssertEqual(room.projectID, flow.id)
        XCTAssertEqual(project.selectedFlowID, flow.id)
        XCTAssertFalse(model.lounge.loungeRooms.contains { $0.id == room.id })

        let message = "@\(project.memberName(.claude)) Read the fixture brief."
        project.sayInProject(flow.id, text: message)
        try await waitFor { !project.roomRunning }
        XCTAssertEqual(runner.requests.map(\.agent), [.claude])
        XCTAssertEqual(runner.requests.first?.access, .readFiles)
        XCTAssertEqual(project.room(for: flow)?.entries.first?.body, message)

        project.chooseFlowLead(flow.id, agent: .claude)
        XCTAssertEqual(project.flows.first?.step, .leader)
        try await waitFor { !project.flowRunning }
        XCTAssertEqual(project.flows.first?.step, .plan)
        XCTAssertTrue(runner.requests[1].prompt.contains("Read the fixture brief."))
        XCTAssertEqual(runner.requests[1].access, .readFiles)
        XCTAssertFalse(runner.requests.contains { $0.access.writes })

        project.confirmPlan(flow.id, reviewLevel: .standard, note: "Keep the example small.")
        try await waitFor { runner.requests.count == 3 }
        XCTAssertTrue(model.anythingRunning)
        XCTAssertFalse(model.canRestore)
        XCTAssertEqual(runner.requests[2].access, .stagedWrite)
        XCTAssertTrue(runner.requests[2].prompt.contains("Keep the example small."))
        let task = try XCTUnwrap(project.flows.first?.plan?.tasks.first)
        let workspace = try ProjectWorkspace(root: persistence.root, flowID: flow.id)
        let taskFolder = try XCTUnwrap(workspace.existingTaskFolder(task.id))
        try Data("Changed in a task copy".utf8).write(to: taskFolder.appendingPathComponent(source.lastPathComponent))
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "Original fixture")
        runner.release(runner.requests[2].id)

        try await waitFor { !project.flowRunning }
        XCTAssertTrue(model.canRestore)
        XCTAssertEqual(project.flows.first?.step, .acceptance)
        XCTAssertEqual(project.flows.first?.plan?.tasks.first?.status, .done)
        XCTAssertEqual(runner.requests.last?.access, .readFiles)
        XCTAssertEqual(project.flowRoundChanges(flow.id).map(\.path), ["sample.txt"])
        XCTAssertEqual(project.flowPreview(flow.id, path: "sample.txt")?.after, "Changed in a task copy")
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "Original fixture")

        project.acceptRound(flow.id)
        try await waitFor { !project.flowRunning }
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "Changed in a task copy")
        let persisted = try XCTUnwrap(try persistence.load().projectFlows.first)
        XCTAssertEqual(persisted.step, .completed)
        XCTAssertEqual(persisted.activeRound?.status, .accepted)
        XCTAssertFalse(persisted.completionReport.isEmpty)
        XCTAssertEqual(runner.requests.last?.access, .readOnly)

        project.startNewSegment(flow.id)
        let next = try XCTUnwrap(try persistence.load().projectFlows.first)
        XCTAssertEqual(next.step, .discussion)
        XCTAssertEqual(next.roomID, room.id)
        XCTAssertEqual(next.previousSummary, persisted.completionReport)
        XCTAssertEqual(next.segment, persisted.segment + 1)
    }

    @MainActor
    func testOlderProjectStillRunsItsOwnReviewAndWriteback() async throws {
        let runner = FakeCLIRunner([
            .claude: .init(result: .success(CLIRunResult(text: "Fixture proposal and review."))),
            .codex: .init(result: .success(CLIRunResult(text: "Fixture work.")), waitsForRelease: true),
        ])
        defer { runner.requests.forEach { runner.release($0.id) } }
        let (model, persistence, source) = try await makeModel(runner: runner)
        let project = model.legacyProjects
        project.projectTitleDraft = "Fixture older project"
        project.projectTaskDraft = "Update the fixture."
        project.projectFolderDraft = source.deletingLastPathComponent().path
        project.addProject()
        let id = try XCTUnwrap(project.projects.first?.id)
        XCTAssertEqual(project.projectTitleDraft, "")

        project.workflowDiscussionDraft = "Discuss the fixture."
        project.discussProject(id: id)
        try await waitFor { runner.requests.count == 2 }
        XCTAssertFalse(model.canRestore)
        XCTAssertEqual(runner.requests.map(\.agent), [.claude, .codex])
        XCTAssertTrue(runner.requests.allSatisfy { $0.access == .readOnly })
        runner.release(runner.requests[1].id)
        try await waitFor { !project.projectBusy }
        XCTAssertEqual(project.workflow(for: id)?.discussion.count, 3)

        project.chooseWorkflowLeader(id: id, agent: .claude)
        project.generateWorkflowProposal(id: id)
        try await waitFor { !project.projectBusy }
        XCTAssertEqual(project.workflow(for: id)?.step, .proposal)
        XCTAssertEqual(project.workflow(for: id)?.approved, false)
        XCTAssertEqual(project.projects.first?.phase, .draft)

        project.approveWorkflowAndRun(id: id)
        try await waitFor { runner.requests.count == 4 }
        XCTAssertFalse(model.canRestore)
        let write = try XCTUnwrap(runner.requests.last)
        XCTAssertEqual(write.access, .stagedWrite)
        let stage = try WorkspaceStaging(storage: persistence.root.appendingPathComponent("projects", isDirectory: true))
        let work = stage.workingDirectory(id).appendingPathComponent(source.lastPathComponent)
        try Data("Changed in an older project copy".utf8).write(to: work)
        runner.release(write.id)

        try await waitFor { !project.projectBusy }
        XCTAssertEqual(project.workflow(for: id)?.step, .review)
        XCTAssertEqual(project.projects.first?.phase, .reviewing)
        project.reviewProjectWithClaude(id: id)
        try await waitFor { !project.projectBusy }
        XCTAssertEqual(runner.requests.last?.agent, .claude)
        XCTAssertEqual(runner.requests.last?.access, .readOnly)
        XCTAssertEqual(project.projects.first?.reviewNotes, "Fixture proposal and review.")
        XCTAssertEqual(try project.projectChanges(id: id).map(\.path), ["sample.txt"])
        XCTAssertEqual(try project.projectPreview(id: id, path: "sample.txt").before, "Original fixture")
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "Original fixture")

        project.acceptProject(id: id)
        XCTAssertEqual(try persistence.load().projects.first?.phase, .accepted)
        XCTAssertEqual(try persistence.load().teamWorkflows.first?.step, .completed)
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "Changed in an older project copy")
        XCTAssertTrue(model.canRestore)
    }

    @MainActor
    func testQuotaTickOnlyMarksRecoveryAndStopAllCancelsTheExplicitPlan() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: plan)), waitsForRelease: true)])
        defer { runner.requests.forEach { runner.release($0.id) } }
        let (model, persistence, source) = try await makeModel(runner: runner)
        let project = model.projectFlow
        project.createFlow(title: "Fixture quota", folder: source.deletingLastPathComponent().path,
                           members: [.claude, .codex], reviewLevel: .standard)
        let id = try XCTUnwrap(project.flows.first?.id)
        let now = Date()
        model.archive.projectFlows[0].quotaWaits = [
            FlowQuotaWait(agent: .claude, stage: "Planning", resetAt: now, message: "Fixture quota pause"),
        ]
        model.automation.tick(now: now.addingTimeInterval(-1)) { project.flowQuotaTick(now: $0) }
        XCTAssertEqual(project.flows.first?.quotaWaits.first?.ready, false)
        model.automation.tick(now: now) { project.flowQuotaTick(now: $0) }
        XCTAssertEqual(try persistence.load().projectFlows.first?.quotaWaits.first?.ready, true)
        XCTAssertTrue(runner.requests.isEmpty)

        var observedWork = false
        let subscription = project.objectWillChange.sink {
            if project.flowRunning { observedWork = true }
        }
        project.chooseFlowLead(id, agent: .claude)
        try await waitFor { runner.requests.count == 1 }
        XCTAssertTrue(observedWork)
        XCTAssertFalse(model.canRestore)
        model.stopAll()
        try await waitFor { !model.anythingRunning }
        XCTAssertEqual(runner.cancellations, runner.requests.map(\.id))
        let stopped = try XCTUnwrap(try persistence.load().projectFlows.first)
        XCTAssertTrue(stopped.paused)
        XCTAssertEqual(stopped.step, .leader)
        XCTAssertNil(stopped.plan)
        XCTAssertTrue(model.canRestore)
        withExtendedLifetime(subscription) {}
    }

    @MainActor
    func testOlderInterruptedProjectRecoversWithoutSendingWork() async throws {
        let interrupted = ProjectRecord(title: "Interrupted fixture", originalFolder: "/unused-fixture", phase: .executing)
        let untouched = ProjectRecord(title: "Awaiting review fixture", originalFolder: "/unused-fixture", phase: .reviewing)
        let runner = FakeCLIRunner([:])
        let (model, persistence, _) = try await makeModel(state: SavedState(projects: [interrupted, untouched]), runner: runner)
        XCTAssertEqual(model.legacyProjects.projects.map(\.phase), [.failed, .reviewing])
        XCTAssertTrue(model.legacyProjects.projects.first?.report.contains("Interrupted by app restart") == true)
        XCTAssertEqual(try persistence.load().projects, model.legacyProjects.projects)
        XCTAssertTrue(runner.requests.isEmpty)
    }

    @MainActor
    private func makeModel(state: SavedState = SavedState(), runner: FakeCLIRunner)
        async throws -> (WorkbenchModel, LocalStateStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-project-stores-\(UUID())", isDirectory: true)
        let original = root.appendingPathComponent("original", isDirectory: true)
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let source = original.appendingPathComponent("sample.txt")
        try Data("Original fixture".utf8).write(to: source)
        let persistence = try LocalStateStore(root: root.appendingPathComponent("state"), protector: TestStateProtector())
        try persistence.save(state)
        let model = WorkbenchModel(store: persistence, startsBackgroundWork: false, runner: runner)
        try await waitFor { model.stateLoaded }
        XCTAssertTrue(model.storageAvailable)
        return (model, persistence, source)
    }

    @MainActor
    private func waitFor(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Project fixture did not reach its expected state.")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
