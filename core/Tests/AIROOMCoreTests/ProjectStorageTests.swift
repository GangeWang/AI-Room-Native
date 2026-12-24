import Foundation
import XCTest
@testable import AIROOMCore

/// Check each entry independently. Reusing a suspended project after an operation could
/// accidentally exercise a busy or invalid-step guard instead of its storage guard.
@MainActor
final class ProjectStorageTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-permissions-\(UUID())")

    override func setUp() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: root)
    }

    private func check(_ saved: SavedState, _ action: (InMemoryState, ScriptedRunner, ActivityState) -> Void,
                       file: StaticString = #filePath, line: UInt = #line) async throws {
        for status in [StorageStatus.unavailable, .memoryOnly, .saved] {
            let state = InMemoryState(saved)
            state.storageAvailable = status == .saved
            state.memoryOnly = status == .memoryOnly
            let activity = ActivityState()
            let runner = ScriptedRunner()
            action(state, runner, activity)
            if status == .saved {
                // A valid positive control must reach the effect of the operation.
                XCTAssertTrue(state.archive != saved || activity.flowRunning || activity.projectBusy,
                              "Invalid control for a writable archive", file: file, line: line)
            } else {
                XCTAssertFalse(activity.flowRunning || activity.projectBusy, "Started work in \(status)", file: file, line: line)
                XCTAssertTrue(state.archive == saved, "Edited the archive in \(status)", file: file, line: line)
                XCTAssertEqual(state.saves, 0, file: file, line: line)
            }
            let deadline = ContinuousClock.now + .seconds(3)
            while (activity.flowRunning || activity.projectBusy) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertFalse(activity.flowRunning || activity.projectBusy, file: file, line: line)
            if status != .saved {
                XCTAssertTrue(runner.requests.isEmpty, file: file, line: line)
                XCTAssertTrue(state.archive == saved, "Late change in \(status)", file: file, line: line)
                XCTAssertEqual(state.saves, 0, file: file, line: line)
            }
        }
    }

    private func flow(step: FlowStep = .executing, roundStatus: FlowRoundStatus = .executing,
                      disputed: Bool = false, paused: Bool = false,
                      file: StaticString = #filePath, line: UInt = #line,
                      _ action: (ProjectFlowCoordinator, UUID, UUID) -> Void) async throws {
        var project = ProjectFlow(title: "Design", folder: root.path, members: [.claude, .codex])
        let room = TeamRoom(title: "Meeting", participants: project.members, projectID: project.id)
        project.roomID = room.id
        project.lead = .claude
        project.step = step
        project.paused = paused
        var round = FlowRound(key: "r", title: "Round", goal: "Test")
        round.status = roundStatus
        var task = FlowTask(key: "t", roundKey: round.key, title: "Page", member: .codex, goal: "Check")
        if disputed {
            task.status = .disputed
            task.openFindings = [FlowFinding(id: "f", severity: "blocking", location: "p", request: "fix")]
            task.disputes = [FlowDispute(findingID: "f", reason: "Already addressed")]
        }
        project.plan = FlowPlan(objective: "Plan", scope: "Test", deliverables: [], acceptance: [],
                                rounds: [round], tasks: [task])
        try await check(SavedState(rooms: [room], projectFlows: [project]), { state, runner, activity in
            let waits = RecordingQuotaWaits()
            let services = ProjectFlowServices(runner: runner, workspace: root, quotaWaits: waits,
                                               activity: activity, post: { id, text, name in
                XCTAssertEqual(id, room.id)
                state.archive.rooms[0].entries.append(RoomEntry(speaker: .user, displayName: name, body: text))
                return true
            })
            let coordinator = ProjectFlowCoordinator(state: state, services: services)
            action(coordinator, project.id, task.id)
            if !state.storageAvailable { XCTAssertTrue(waits.cleared.isEmpty, file: file, line: line) }
        }, file: file, line: line)
    }

    func testSayRequiresStorage() async throws {
        try await flow(step: .discussion) { flow, id, _ in flow.say(id, text: "Hello") }
    }

    func testPlanChangeRequiresStorage() async throws {
        try await flow(step: .plan, roundStatus: .pending) { flow, id, _ in flow.requestPlanChange(id, note: "Revise") }
    }

    func testConfirmPlanRequiresStorage() async throws {
        try await flow(step: .plan, roundStatus: .pending) { flow, id, _ in flow.confirmPlan(id, reviewLevel: .deep) }
    }

    func testStartRoundRequiresStorage() async throws {
        try await flow(step: .plan, roundStatus: .pending) { flow, id, _ in flow.startRound(id, note: "Start") }
    }

    func testResumeRequiresStorage() async throws {
        try await flow(roundStatus: .checking, paused: true) { flow, id, _ in flow.resume(id) }
    }

    func testRuleDisputesRequiresStorage() async throws {
        try await flow(disputed: true) { flow, id, task in flow.ruleDisputes(id, taskID: task, verdicts: ["f": .author]) }
    }

    func testHandOverQuotaWorkRequiresStorage() async throws {
        try await flow(paused: true) { flow, id, _ in flow.handOverQuotaWork(id, from: .codex, to: .claude) }
    }

    func testReturnRoundRequiresStorage() async throws {
        try await flow(step: .acceptance, roundStatus: .awaitingAcceptance) { flow, id, _ in
            flow.returnRound(id, opinion: "Revise")
        }
    }

    func testStartNewSegmentRequiresStorage() async throws {
        try await flow(step: .completed, roundStatus: .accepted) { flow, id, _ in flow.startNewSegment(id) }
    }

    func testAddTaskRequiresStorage() async throws {
        try await flow { flow, id, _ in flow.addTask(id, member: .claude, goal: "New task") }
    }

    func testSupplementTaskRequiresStorage() async throws {
        try await flow { flow, id, _ in flow.supplementTask(id, member: .codex, text: "More context") }
    }

    private func legacy(step: TeamProjectStep, file: StaticString = #filePath, line: UInt = #line,
                        _ action: (LegacyProjectEngine, UUID) -> Void) async throws {
        let record = ProjectRecord(title: "Existing", originalFolder: root.path, task: "Check",
                                   phase: step == .review ? .reviewing : .draft)
        let workflow = TeamProjectWorkflow(id: record.id, step: step, leader: step == .discussion ? nil : .claude,
                                           proposal: step == .proposal ? "Plan" : "", approved: step == .review)
        try await check(SavedState(projects: [record], teamWorkflows: [workflow]), { state, runner, activity in
            let engine = LegacyProjectEngine(state: state, services: .init(runner: runner, activity: activity))
            action(engine, record.id)
        }, file: file, line: line)
    }

    func testChooseWorkflowLeaderRequiresStorage() async throws {
        try await legacy(step: .discussion) { engine, id in engine.chooseWorkflowLeader(id: id, agent: .claude) }
    }

    func testGenerateWorkflowProposalRequiresStorage() async throws {
        try await legacy(step: .leader) { engine, id in engine.generateWorkflowProposal(id: id) }
    }

    func testApproveWorkflowRequiresStorage() async throws {
        try await legacy(step: .proposal) { engine, id in engine.approveWorkflowAndRun(id: id) }
    }

    func testAddProjectRequiresStorage() async throws {
        try await legacy(step: .discussion) { engine, _ in
            engine.addProject(title: "New", folder: root.path, task: "Test")
        }
    }

    func testRejectProjectRequiresStorage() async throws {
        try await legacy(step: .review) { engine, id in engine.rejectProject(id: id) }
    }

    func testDirectLegacyTaskEditsNeedPermissionEvenWithoutTheMacStore() {
        let record = ProjectRecord(title: "Old", originalFolder: root.path, task: "Original")
        let state = InMemoryState(SavedState(projects: [record]))
        let runner = ScriptedRunner()
        let engine = LegacyProjectEngine(state: state, services: .init(runner: runner, activity: ActivityState()))
        state.storageAvailable = false
        engine.updateProjectTask(id: record.id, task: "Rejected")
        XCTAssertEqual(state.archive.projects, [record])
        XCTAssertEqual(state.saves, 0)
        state.memoryOnly = true
        engine.updateProjectTask(id: record.id, task: "Memory")
        XCTAssertEqual(state.archive.projects.first?.task, "Memory")
        state.storageAvailable = true
        state.memoryOnly = false
        engine.updateProjectTask(id: record.id, task: "Saved")
        XCTAssertEqual(state.archive.projects.first?.task, "Saved")
        XCTAssertTrue(runner.requests.isEmpty)
    }
}
