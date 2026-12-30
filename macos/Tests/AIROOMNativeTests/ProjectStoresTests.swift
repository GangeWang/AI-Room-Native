import AppKit
import SwiftUI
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
    func testDashboardAfterDeletingTheLastFlowKeepsOnlyActualLegacyRecords() async throws {
        let legacy = ProjectRecord(title: "Archive", originalFolder: "/archive")
        for records in [[legacy], []] {
            let state = SavedState(projects: records)
            let (model, persistence, source) = try await makeModel(state: state, runner: FakeCLIRunner([:]))
            model.projectFlow.createFlow(title: "Current", folder: source.deletingLastPathComponent().path,
                                         members: [.claude, .codex], reviewLevel: .standard)
            let before = DashboardProjects(model.archiveStore.archive)
            XCTAssertEqual(before.count, records.count + 1)
            let flow = try XCTUnwrap(before.flows.first)
            model.projectFlow.deleteFlow(flow.id)

            let after = DashboardProjects(model.archiveStore.archive)
            XCTAssertEqual(after.count, records.count)
            XCTAssertTrue(after.flows.isEmpty)
            XCTAssertEqual(Array(after.legacy), records)
            let saved = try persistence.load()
            XCTAssertEqual(saved.projects, records)
            XCTAssertTrue(saved.projectFlows.isEmpty)
        }
    }

    @MainActor
    func testDeletingAProjectIsBlockedDuringAndAfterCancellingUnverifiedRestore() async throws {
        let (model, persistence, source) = try await makeModel(runner: FakeCLIRunner([:]))
        let project = model.projectFlow
        project.createFlow(title: "Keep", folder: source.deletingLastPathComponent().path,
                           members: [.claude, .codex], reviewLevel: .standard)
        let flow = try XCTUnwrap(project.flows.first)
        XCTAssertTrue(project.canDeleteFlow)
        let backup = try persistence.backup()
        let file = persistence.root.appendingPathComponent("state.aesgcm")
        let unreadable = Data("damaged fixture".utf8)
        try unreadable.write(to: file)

        model.restore(from: backup)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        XCTAssertFalse(project.canDeleteFlow)
        project.deleteFlow(flow.id)
        XCTAssertEqual(project.selectedFlowID, flow.id)
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        XCTAssertFalse(project.canDeleteFlow)
        project.deleteFlow(flow.id)
        XCTAssertEqual(project.selectedFlowID, flow.id)
        XCTAssertEqual(project.flows.map(\.id), [flow.id])
        XCTAssertEqual(project.room(for: flow)?.projectID, flow.id)
        XCTAssertEqual(try Data(contentsOf: file), unreadable)
        model.restore(from: backup)
        model.confirmUnverifiedRestore()
        XCTAssertTrue(project.canDeleteFlow)
        project.createFlow(title: "Remove", folder: source.deletingLastPathComponent().path,
                           members: [.claude, .codex], reviewLevel: .standard)
        let second = try XCTUnwrap(project.selectedFlowID)
        XCTAssertNotEqual(second, flow.id)
        project.deleteFlow(second)
        XCTAssertEqual(project.selectedFlowID, flow.id)
        let saved = try persistence.load()
        XCTAssertEqual(saved.projectFlows.map(\.id), [flow.id])
        XCTAssertTrue(saved.rooms.contains { $0.projectID == flow.id })
        XCTAssertFalse(saved.rooms.contains { $0.projectID == second })
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "Original fixture")
    }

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
        XCTAssertTrue(project.sayInProject(flow.id, text: message))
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
        XCTAssertTrue(model.activity.anythingRunning)
        XCTAssertFalse(model.lifecycle.host.canRestore)
        XCTAssertEqual(runner.requests[2].access, .stagedWrite)
        XCTAssertTrue(runner.requests[2].prompt.contains("Keep the example small."))
        let task = try XCTUnwrap(project.flows.first?.plan?.tasks.first)
        let workspace = try ProjectWorkspace(root: persistence.root, flowID: flow.id)
        let taskFolder = try XCTUnwrap(workspace.existingTaskFolder(task.id))
        try Data("Changed in a task copy".utf8).write(to: taskFolder.appendingPathComponent(source.lastPathComponent))
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "Original fixture")
        runner.release(runner.requests[2].id)

        try await waitFor { !project.flowRunning }
        XCTAssertTrue(model.lifecycle.host.canRestore)
        XCTAssertEqual(project.flows.first?.step, .acceptance)
        XCTAssertEqual(project.flows.first?.plan?.tasks.first?.status, .done)
        XCTAssertEqual(runner.requests.last?.access, .readFiles)
        XCTAssertEqual(project.flowRoundChanges(flow.id).files.map(\.path), ["sample.txt"])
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

        let target = project.discussionTarget(for: id)
        project[draft: target] = "Discuss the fixture."
        project.discussProject(target)
        try await waitFor { runner.requests.count == 2 }
        XCTAssertFalse(model.lifecycle.host.canRestore)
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
        XCTAssertFalse(model.lifecycle.host.canRestore)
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
        XCTAssertTrue(model.lifecycle.host.canRestore)
    }

    @MainActor
    func testQuotaTickOnlyMarksRecoveryAndStopAllCancelsTheExplicitPlan() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: plan)), waitsForRelease: true)])
        defer { runner.requests.forEach { runner.release($0.id) } }
        let (fixture, persistence, source) = try await makeFixture(runner: runner)
        let model = fixture.model
        let project = model.projectFlow
        project.createFlow(title: "Fixture quota", folder: source.deletingLastPathComponent().path,
                           members: [.claude, .codex], reviewLevel: .standard)
        let id = try XCTUnwrap(project.flows.first?.id)
        let now = Date()
        fixture.state.archive.projectFlows[0].quotaWaits = [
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
        XCTAssertFalse(model.lifecycle.host.canRestore)
        model.stopAll()
        XCTAssertEqual(runner.cancellations, runner.requests.map(\.id))
        guard !runner.cancellations.isEmpty else { return }
        try await waitFor { !model.activity.anythingRunning }
        XCTAssertEqual(runner.cancellations, runner.requests.map(\.id))
        let stopped = try XCTUnwrap(try persistence.load().projectFlows.first)
        XCTAssertTrue(stopped.paused)
        XCTAssertEqual(stopped.step, .leader)
        XCTAssertNil(stopped.plan)
        XCTAssertTrue(model.lifecycle.host.canRestore)
        withExtendedLifetime(subscription) {}
    }

    @MainActor
    func testQuotaHandoverLeavesSharedAccountWaitingWhileAnotherExecutorWorks() async throws {
        let alias = MemberID(rawValue: "fixture-claude-alias")
        let cards = MemberCard.defaults + [MemberCard(agent: alias, executor: .claude)]
        let runner = FakeCLIRunner([.codex: .init(result: .success(CLIRunResult(text: "Fixture work.")))])
        let (fixture, persistence, source) = try await makeFixture(state: SavedState(members: cards), runner: runner)
        let model = fixture.model
        let project = model.projectFlow
        project.createFlow(title: "Fixture handover", folder: source.deletingLastPathComponent().path,
                           members: [.claude, .codex, alias], reviewLevel: .standard)
        var flow = try XCTUnwrap(project.flows.first)
        flow.lead = .codex
        flow.step = .executing
        flow.paused = true
        flow.plan = try ProjectFlowEngine.parsePlan("""
            {"rounds":[{"key":"one","title":"Fixture round","goal":"Review fixtures"}],
             "tasks":[{"key":"first","round":"one","title":"First","member":"claude","goal":"First task","files":["sample.txt"]},
                      {"key":"second","round":"one","title":"Second","member":"\(alias.rawValue)","goal":"Second task","files":["other.txt"]}]}
            """, members: flow.members)
        flow.plan?.rounds[0].status = .executing
        let wait = FlowQuotaWait(agent: .claude, stage: "Fixture wait", resetAt: .now.addingTimeInterval(600), message: "Quota exceeded.")
        flow.quotaWaits = [wait]
        fixture.state.archive.projectFlows[0] = flow

        project.handOverQuotaWork(flow, wait: wait, to: .codex)
        try await waitFor { !project.flowRunning }
        let saved = try XCTUnwrap(try persistence.load().projectFlows.first)
        XCTAssertEqual(saved.quotaWaits, [wait])
        XCTAssertTrue(saved.paused)
        XCTAssertEqual(runner.requests.map(\.agent), [.codex])
        XCTAssertEqual(saved.plan?.tasks.first { $0.key == "first" }?.status, .done)
        XCTAssertEqual(saved.plan?.tasks.first { $0.key == "second" }?.status, .pending)
    }

    @MainActor
    func testProjectQuotaFailureQueriesResetAndClearsWaitOnlyOnContinue() async throws {
        let reset = Date().addingTimeInterval(600)
        let reader = FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [
            QuotaWindow(id: "fixture", label: "Fixture quota", usedPercent: 100, resetsAt: reset),
        ]))
        let runner = FakeCLIRunner([.claude: .init(result: .failure(NativeCLIError.processFailed("Fixture usage limit reached")))])
        let (model, persistence, source) = try await makeModel(runner: runner, quotaReader: reader)
        let project = model.projectFlow
        project.createFlow(title: "Fixture quota failure", folder: source.deletingLastPathComponent().path,
                           members: [.claude, .codex], reviewLevel: .standard)
        let id = try XCTUnwrap(project.flows.first?.id)

        project.chooseFlowLead(id, agent: .claude)
        try await waitFor { !project.flowRunning && project.flows.first?.quotaWaits.first?.resetAt == reset }
        let wait = try XCTUnwrap(try persistence.load().projectFlows.first?.quotaWaits.first)
        XCTAssertEqual(wait.agent, .claude)
        XCTAssertEqual(wait.resetAt, reset)
        XCTAssertFalse(wait.ready)
        XCTAssertEqual(model.quotas.quota(of: .claude), reader.result)
        XCTAssertEqual(runner.requests.count, 1)

        model.automation.tick(now: reset) { project.flowQuotaTick(now: $0) }
        XCTAssertEqual(try persistence.load().projectFlows.first?.quotaWaits.first?.ready, true)
        XCTAssertTrue(project.flows.first?.paused == true)
        XCTAssertEqual(runner.requests.count, 1)

        project.resumeFlow(id)
        try await waitFor { model.quotas.refreshing.isEmpty }
        XCTAssertEqual(try persistence.load().projectFlows.first?.quotaWaits, [])
        XCTAssertEqual(project.flows.first?.paused, false)
        XCTAssertEqual(runner.requests.count, 1)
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
    func testRestoringAndImportingRecoverOlderInterruptedProjects() async throws {
        let interrupted = ProjectRecord(title: "Interrupted fixture", originalFolder: "/unused-fixture", phase: .executing)
        let untouched = ProjectRecord(title: "Awaiting review fixture", originalFolder: "/unused-fixture", phase: .reviewing)
        let saved = SavedState(projects: [interrupted, untouched])
        let runner = FakeCLIRunner([:])
        let (model, persistence, _) = try await makeModel(runner: runner)
        let current = model.archiveStore.archive
        try persistence.save(saved)
        let backup = try persistence.backup()
        try persistence.save(current)

        model.restore(from: backup)
        let recovered = try XCTUnwrap(model.legacyProjects.projects.first)
        XCTAssertEqual(recovered.id, interrupted.id)
        XCTAssertEqual(recovered.phase, .failed)
        XCTAssertTrue(recovered.report.contains("Execution was interrupted; outcome unknown"))
        XCTAssertEqual(try persistence.load().projects, [recovered, untouched])

        let incoming = ProjectRecord(title: "Imported fixture", originalFolder: "/unused-fixture", phase: .executing)
        model.importPortable(PortableExport(state: SavedState(projects: [incoming, untouched]), attachments: [:]))
        let imported = try XCTUnwrap(model.legacyProjects.projects.first)
        XCTAssertEqual(imported.id, incoming.id)
        XCTAssertEqual(imported.phase, .failed)
        XCTAssertEqual(imported.report, recovered.report)
        XCTAssertEqual(try persistence.load().projects, [imported, untouched])
        XCTAssertTrue(runner.requests.isEmpty)
    }

    @MainActor
    private func suspendForRestore(_ model: WorkbenchModel, _ store: LocalStateStore) throws -> Data {
        XCTAssertTrue(model.projectFlow.canRunProjects)
        XCTAssertTrue(model.legacyProjects.canRunProjects)
        let original = try store.backup()
        let broken = Data("Damaged test archive".utf8)
        try broken.write(to: store.root.appendingPathComponent("state.aesgcm"))
        model.restore(from: original)
        XCTAssertNotNil(model.lifecycle.host.unverifiedCopy)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        return broken
    }

    @MainActor
    func testSuspendedProjectCannotStartPlanningOrAskAMember() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: plan)))])
        let (model, store, source) = try await makeModel(runner: runner)
        let projects = model.projectFlow
        projects.createFlow(title: "Plan", folder: source.deletingLastPathComponent().path,
                            members: [.claude, .codex], reviewLevel: .standard)
        let original = try XCTUnwrap(projects.flows.first)
        let broken = try suspendForRestore(model, store)
        for status in [StorageStatus.unavailable, .memoryOnly] {
            if status == .memoryOnly { model.cancelUnverifiedRestore() }
            XCTAssertEqual(model.archiveStore.storage, status)
            XCTAssertFalse(projects.canRunProjects)
            XCTAssertFalse(model.legacyProjects.canRunProjects)
            projects.chooseFlowLead(original.id, agent: .claude)
            XCTAssertFalse(projects.flowRunning)
            try await waitFor { !projects.flowRunning }
            projects.askFlowMember(original.id, member: .claude, question: "Blocked") { _ in XCTFail("Unexpected answer") }
            XCTAssertFalse(projects.flowRunning)
            try await waitFor { !projects.flowRunning }
            projects.requestPlanChange(original.id, note: "Blocked")
            projects.resumeFlow(original.id)
            XCTAssertEqual(projects.flows.first, original)
            XCTAssertTrue(runner.requests.isEmpty)
            XCTAssertEqual(try Data(contentsOf: store.root.appendingPathComponent("state.aesgcm")), broken)
        }
    }

    @MainActor
    func testSuspendedRoundCannotWriteBackOrConsumeItsCopy() async throws {
        let runner = FakeCLIRunner([:])
        let (fixture, store, source) = try await makeFixture(runner: runner)
        let model = fixture.model
        var flow = ProjectFlow(title: "Round", folder: source.deletingLastPathComponent().path, members: [.claude, .codex])
        flow.plan = try ProjectFlowEngine.parsePlan(plan, members: flow.members)
        flow.plan?.rounds[0].status = .awaitingAcceptance
        flow.step = .acceptance
        flow.lead = .claude
        let round = try XCTUnwrap(flow.activeRound)
        let workspace = try ProjectWorkspace(root: store.root, flowID: flow.id)
        let copy = try workspace.roundFolder(round.id, original: flow.folder).appendingPathComponent("sample.txt")
        let edited = Data("Pending round".utf8)
        try edited.write(to: copy)
        fixture.state.archive.projectFlows = [flow]
        try store.save(model.archiveStore.archive)
        let broken = try suspendForRestore(model, store)
        for status in [StorageStatus.unavailable, .memoryOnly] {
            if status == .memoryOnly { model.cancelUnverifiedRestore() }
            XCTAssertEqual(model.archiveStore.storage, status)
            model.projectFlow.acceptRound(flow.id)
            XCTAssertFalse(model.projectFlow.flowRunning)
            try await waitFor { !model.projectFlow.flowRunning }
            XCTAssertEqual(try Data(contentsOf: source), Data("Original fixture".utf8))
            XCTAssertEqual(try Data(contentsOf: copy), edited)
            XCTAssertEqual(model.projectFlow.flows.first, flow)
            XCTAssertTrue(runner.requests.isEmpty)
            XCTAssertEqual(try Data(contentsOf: store.root.appendingPathComponent("state.aesgcm")), broken)
        }
    }

    @MainActor
    func testSuspendedLegacyProjectCannotWriteBackOrRequestReview() async throws {
        let runner = FakeCLIRunner([:])
        let (fixture, store, source) = try await makeFixture(runner: runner)
        let model = fixture.model
        let folder = source.deletingLastPathComponent()
        let project = ProjectRecord(title: "Older", originalFolder: folder.path, phase: .reviewing)
        let workspace = try WorkspaceStaging(storage: store.root.appendingPathComponent("projects"))
        let copy = try workspace.prepare(id: project.id, source: folder).appendingPathComponent("sample.txt")
        let edited = Data("Pending legacy edit".utf8)
        try edited.write(to: copy)
        fixture.state.archive.projects = [project]
        try store.save(model.archiveStore.archive)
        let broken = try suspendForRestore(model, store)
        for status in [StorageStatus.unavailable, .memoryOnly] {
            if status == .memoryOnly { model.cancelUnverifiedRestore() }
            XCTAssertEqual(model.archiveStore.storage, status)
            model.legacyProjects.reviewProjectWithClaude(id: project.id)
            XCTAssertFalse(model.legacyProjects.projectBusy)
            try await waitFor { !model.legacyProjects.projectBusy }
            model.legacyProjects.acceptProject(id: project.id)
            XCTAssertEqual(try Data(contentsOf: source), Data("Original fixture".utf8))
            XCTAssertEqual(try Data(contentsOf: copy), edited)
            XCTAssertEqual(model.legacyProjects.projects.first, project)
            XCTAssertTrue(runner.requests.isEmpty)
            XCTAssertEqual(try Data(contentsOf: store.root.appendingPathComponent("state.aesgcm")), broken)
        }
    }

    @MainActor
    func testSuspendedPreviewsDoNotCreateWorkspaceDirectories() async throws {
        let (fixture, store, source) = try await makeFixture(runner: FakeCLIRunner([:]))
        let model = fixture.model
        let folder = source.deletingLastPathComponent()
        var flow = ProjectFlow(title: "Round", folder: folder.path, members: [.claude, .codex])
        flow.plan = try ProjectFlowEngine.parsePlan(plan, members: flow.members)
        let older = ProjectRecord(title: "Older", originalFolder: folder.path, phase: .reviewing)
        fixture.state.archive.projectFlows = [flow]
        fixture.state.archive.projects = [older]
        try store.save(model.archiveStore.archive)
        _ = try suspendForRestore(model, store)
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        let directories = [store.root.appendingPathComponent("flows/\(flow.id.uuidString)"),
                           store.root.appendingPathComponent("projects")]
        for directory in directories { XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path)) }
        let unavailable = model.projectFlow.flowRoundChanges(flow.id)
        XCTAssertNotNil(unavailable.readError)
        XCTAssertNil(unavailable.count)
        XCTAssertNil(model.projectFlow.flowPreview(flow.id, path: "sample.txt"))
        XCTAssertTrue(try model.legacyProjects.projectChanges(id: older.id).isEmpty)
        XCTAssertTrue(try model.legacyProjects.projectPreview(id: older.id, path: "sample.txt").after.isEmpty)
        for directory in directories { XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path)) }
    }

    @MainActor
    func testPendingProjectWriteIsPerProjectAndBlocksDeletionAndEdits() async throws {
        let runner = FakeCLIRunner([:])
        let (model, store, source) = try await makeModel(runner: runner)
        let project = model.projectFlow
        var flow = ProjectFlow(title: "Interrupted", folder: source.deletingLastPathComponent().path, members: [.claude, .codex])
        var round = FlowRound(key: "one", title: "First", goal: "Check")
        round.status = .awaitingAcceptance
        flow.plan = FlowPlan(objective: "Test", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [])
        flow.step = .acceptance
        model.archiveStore.state.archive.projectFlows = [flow]
        let copy = store.root.appendingPathComponent("flows/\(flow.id)/rounds/\(round.id)", isDirectory: true)
        XCTAssertNil(project.writeCheck(flow.id)?.verifiedNotice())
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        let journal = copy.appendingPathComponent("write-back.json")
        try Data("{}".utf8).write(to: journal)
        let notice = try XCTUnwrap(project.writeCheck(flow.id)?.verifiedNotice())
        XCTAssertEqual(notice.roundNumber, 1)
        XCTAssertFalse(notice.canRecover)
        XCTAssertFalse(project.canDeleteFlow(flow.id))
        project.deleteFlow(flow.id)
        XCTAssertEqual(project.flows.first?.id, flow.id)
        XCTAssertFalse(project.returnRound(flow.id, opinion: "revise"))
        XCTAssertFalse(project.addFlowTask(flow.id, member: .codex, goal: "extra"))
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "Original fixture")
        try FileManager.default.removeItem(at: journal)
        XCTAssertNil(project.writeCheck(flow.id)?.verifiedNotice())
        XCTAssertTrue(project.canDeleteFlow(flow.id))
    }

    @MainActor
    private func projectButton(_ label: String, in view: Any) -> AnyObject? {
        let node = view as AnyObject
        if node.accessibilityLabel?() == label, node.isAccessibilityEnabled?() == true,
           node.accessibilityRole?() == .button { return node }
        for child in (node.accessibilityChildren?() ?? nil) ?? [] {
            if let match = projectButton(label, in: child) { return match }
        }
        return nil
    }

    private struct InterruptedProjectPanel {
        let id: UUID
        let source: URL
        let journal: URL
        let snapshot: URL
        let window: NSWindow
        let host: NSView
    }

    @MainActor
    private func withInterruptedProjectPanel(
        completeFilesWithOldReceipt: Bool = false,
        _ body: @MainActor (WorkbenchModel, InterruptedProjectPanel) async throws -> Void
    ) async throws {
        _ = NSApplication.shared
        let (model, disk, source) = try await makeModel(
            state: SavedState(settings: NativeSettings(language: .zhTW)), runner: FakeCLIRunner([:]))
        let project = model.projectFlow, folder = source.deletingLastPathComponent()
        var flow = ProjectFlow(title: "Interrupted", folder: folder.path, members: [.claude, .codex])
        var round = FlowRound(key: "one", title: "First", goal: "Check")
        round.status = .awaitingAcceptance
        flow.plan = FlowPlan(objective: "Test", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [])
        flow.step = .acceptance
        model.archiveStore.state.archive.projectFlows = [flow]
        project.selectedFlowID = flow.id
        let stage = disk.root.appendingPathComponent("flows/\(flow.id)/rounds/\(round.id)", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        let journal = stage.appendingPathComponent("write-back.json"), next = stage.appendingPathComponent("next")
        try Data("updated".utf8).write(to: next)
        func receipt(_ directory: URL, file: URL) throws {
            let name = UUID().uuidString
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try FileManager.default.copyItem(at: file, to: directory.appendingPathComponent(name))
            let rows: [[String: Any]] = [["path": "sample.txt", "file": name, "accepted": true]]
            try JSONSerialization.data(withJSONObject: rows).write(to: directory.appendingPathComponent("files.json"))
        }
        if completeFilesWithOldReceipt { try receipt(stage.appendingPathComponent("written"), file: source) }
        let tx = DeskRecovery(folder: folder, journal: journal, targets: [.written: stage.appendingPathComponent("written")])
        let edit = WorkspaceDirectory.Edit(path: "sample.txt", before: source, after: next)
        let record = try tx.prepare([edit], preservePermissions: true, project: ProjectWriteIdentity(folder, round: round.id)) { frozen, dir in
            let target = dir.appendingPathComponent("receipt")
            if completeFilesWithOldReceipt { try receipt(target, file: XCTUnwrap(frozen.first?.after)) }
            else { try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false) }
            return [.written: target]
        }
        let snapshot = tx.transactionFolder(record.id).appendingPathComponent("before-0")
        if completeFilesWithOldReceipt { try Data("updated".utf8).write(to: source) }
        try await withProjectWindow(model, size: CGSize(width: 1_120, height: 880)) { window, host in
            try await body(model, InterruptedProjectPanel(id: flow.id, source: source, journal: journal,
                                                           snapshot: snapshot, window: window, host: host))
        }
    }

    @MainActor
    func testKeepWrittenVersionsNamesThePathsAndRechecksBeforeArchiving() async throws {
        try await withInterruptedProjectPanel(completeFilesWithOldReceipt: true) { model, panel in
            let host = panel.host, window = panel.window
            @MainActor func press(_ name: String, in view: Any) throws {
                let button = try XCTUnwrap(self.projectButton(name, in: view), name)
                _ = try XCTUnwrap(button.accessibilityPerformPress?())
            }
            for en in [false, true] {
                model.archiveStore.state.archive.settings.language = en ? .english : .zhTW
                let keep = en ? "Keep written versions…" : "保留已寫入的版本…"
                let archive = en ? "Archive record" : "封存紀錄"
                try await waitFor { self.projectButton(keep, in: host) != nil }
                try press(keep, in: host)
                try await waitFor { window.attachedSheet.flatMap { self.projectButton(archive, in: $0) } != nil }
                let alert = try XCTUnwrap(window.attachedSheet)
                XCTAssertTrue(self.containsProjectText("sample.txt", in: alert, substring: true))
                XCTAssertTrue(self.containsProjectText(en ? "replace the written versions" : "修正版可取代", in: alert, substring: true))
                if en {
                    try Data("Owner".utf8).write(to: panel.source)
                    try press(archive, in: alert)
                } else {
                    try press("取消", in: alert)
                }
                try await waitFor { window.attachedSheet == nil }
                XCTAssertTrue(FileManager.default.fileExists(atPath: panel.journal.path))
                XCTAssertEqual(try String(contentsOf: panel.source, encoding: .utf8), en ? "Owner" : "updated")
            }
            try await waitFor { self.projectButton("I handled this manually…", in: host) != nil }
            XCTAssertNil(self.projectButton("Keep written versions…", in: host))
        }
    }

    @MainActor
    private func prepareInterruptedFirstWrite(_ model: WorkbenchModel, _ panel: InterruptedProjectPanel) throws {
        let stage = panel.journal.deletingLastPathComponent()
        for name in ["baseline", "work"] {
            let directory = stage.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let version = name == "baseline" ? panel.source : stage.appendingPathComponent("next")
            try FileManager.default.copyItem(at: version, to: directory.appendingPathComponent("sample.txt"))
        }
        try Data("updated".utf8).write(to: panel.source)
        try Data().write(to: panel.snapshot)
        model.archiveStore.state.archive.projectFlows[0].plan?.rounds[0].changes = [.init(path: "sample.txt", kind: .modified)]
        model.projectFlow.objectWillChange.send()
    }

    @MainActor
    func testManualArchiveExplainsFirstWritesAndUnknownRecordsInBothLanguages() async throws {
        try await withInterruptedProjectPanel { model, panel in
            try self.prepareInterruptedFirstWrite(model, panel)
            let host = panel.host, window = panel.window
            @MainActor func press(_ name: String, in view: Any) throws {
                let button = try XCTUnwrap(self.projectButton(name, in: view), name)
                _ = try XCTUnwrap(button.accessibilityPerformPress?())
            }
            for first in [true, false] {
                if !first {
                    try Data("{".utf8).write(to: panel.journal, options: .atomic)
                    model.projectFlow.objectWillChange.send()
                }
                let check = try XCTUnwrap(model.projectFlow.writeCheck(panel.id))
                XCTAssertEqual(check.verifiedNotice().manualAction, first ? .compareFirstWrite : .archiveOnly)
                for en in [false, true] {
                    model.archiveStore.state.archive.settings.language = en ? .english : .zhTW
                    let manual = en ? "I handled this manually…" : "我已手動處理…"
                    let cancel = en ? "Cancel" : "取消"
                    try await waitFor { self.projectButton(manual, in: host) != nil }
                    XCTAssertNil(self.projectButton(en ? "Keep written versions…" : "保留已寫入的版本…", in: host))
                    try press(manual, in: host)
                    try await waitFor { window.attachedSheet.flatMap { self.projectButton(cancel, in: $0) } != nil }
                    let alert = try XCTUnwrap(window.attachedSheet)
                    let firstText = en ? "first write" : "第一次寫入"
                    let protectedText = en ? "Conflicts will still block" : "後續遇到衝突仍會停止"
                    XCTAssertEqual(self.containsProjectText(firstText, in: alert, substring: true), first)
                    XCTAssertEqual(self.containsProjectText("sample.txt", in: alert, substring: true), first)
                    XCTAssertEqual(self.containsProjectText(protectedText, in: alert, substring: true), !first)
                    try press(cancel, in: alert)
                    try await waitFor { window.attachedSheet == nil }
                    XCTAssertTrue(FileManager.default.fileExists(atPath: panel.journal.path))
                    XCTAssertEqual(try String(contentsOf: panel.source, encoding: .utf8), "updated")
                }
            }
        }
    }

    @MainActor
    func testMissingReadableJournalOffersRecheckInsteadOfManualConfirmation() async throws {
        try await withInterruptedProjectPanel { model, panel in
            let fm = FileManager.default
            let saved = panel.journal.deletingLastPathComponent().appendingPathComponent("saved")
            try fm.moveItem(at: panel.journal, to: saved)
            try fm.createDirectory(at: panel.journal, withIntermediateDirectories: false)
            model.projectFlow.objectWillChange.send()
            for en in [false, true] {
                model.archiveStore.state.archive.settings.language = en ? .english : .zhTW
                let help = en ? "read permissions in Finder" : "在 Finder 確認檔案位置與讀取權限"
                try await waitFor { self.containsProjectText(help, in: panel.host, substring: true) }
                XCTAssertNil(self.projectButton(en ? "I handled this manually…" : "我已手動處理…", in: panel.host))
                XCTAssertNil(self.projectButton(en ? "Restore previous files…" : "回復到寫入前…", in: panel.host))
            }
            try fm.removeItem(at: panel.journal)
            try fm.moveItem(at: saved, to: panel.journal)
            let check = try XCTUnwrap(self.projectButton("Check again", in: panel.host))
            _ = try XCTUnwrap(check.accessibilityPerformPress?())
            try await waitFor { self.projectButton("Restore previous files…", in: panel.host) != nil }
        }
    }

    @MainActor
    func testProjectPanelReusesInspectionUntilRefreshReplacementOrFailedRecovery() async throws {
        try await withInterruptedProjectPanel { model, panel in
            let project = model.projectFlow, host = panel.host, window = panel.window
            let source = panel.source, journal = panel.journal, snapshot = panel.snapshot
            let original = try Data(contentsOf: snapshot), saved = try Data(contentsOf: journal)
            let restore = "回復到寫入前…", manual = "我已手動處理…"
            @MainActor func enabled(_ name: String) -> Bool { self.projectButton(name, in: host) != nil }
            @MainActor func press(_ name: String, in view: Any) throws {
                let button = try XCTUnwrap(self.projectButton(name, in: view), name)
                // A SwiftUI sheet can report false even when the click was delivered.
                // Each press below is verified by the resulting controls and disk state.
                _ = try XCTUnwrap(button.accessibilityPerformPress?(), name)
            }
            try await waitFor { enabled(restore) }
            try Data().write(to: snapshot)
            // Repainting for other work must not inspect the damaged snapshot again.
            for _ in 0..<5 {
                project.objectWillChange.send()
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
                XCTAssertTrue(enabled(restore))
                XCTAssertFalse(project.canDeleteFlow(panel.id))
            }
            try press("重新檢查", in: host)
            try await waitFor { enabled(manual) && !enabled(restore) }
            // Identical bytes in a different journal must supersede the previous result.
            try original.write(to: snapshot)
            try saved.write(to: journal, options: .atomic)
            project.objectWillChange.send()
            try await waitFor { enabled(restore) }
            try Data().write(to: snapshot)
            try press(restore, in: host)
            try await waitFor { window.attachedSheet != nil }
            let alert = try XCTUnwrap(window.attachedSheet)
            try await waitFor { self.projectButton("回復", in: alert) != nil }
            try press("回復", in: alert)
            try await waitFor { window.attachedSheet == nil && enabled(manual) && !enabled(restore) }
            XCTAssertEqual(try Data(contentsOf: source), original)
            XCTAssertEqual(try Data(contentsOf: journal), saved)
            XCTAssertFalse(project.canDeleteFlow(panel.id))
            try FileManager.default.removeItem(at: journal)
            try press("重新檢查", in: host)
            // This fixture has a journal and snapshots, but no round copy.
            // Dismissing recovery must not present that as zero changes.
            try await waitFor { enabled("重新讀取變更") && !enabled("重新檢查") }
            XCTAssertFalse(enabled("通過"))
            XCTAssertNotNil(project.flowRoundChanges(panel.id).readError)
            XCTAssertNil(project.flowRoundChanges(panel.id).count)
            for name in ["baseline", "work"] {
                try FileManager.default.createDirectory(at: journal.deletingLastPathComponent().appendingPathComponent(name),
                                                        withIntermediateDirectories: false)
            }
            try press("重新讀取變更", in: host)
            try await waitFor { enabled("通過") && !enabled("重新檢查") }
            XCTAssertEqual(project.flowRoundChanges(panel.id).count, 0)
            XCTAssertEqual(try Data(contentsOf: source), original)
            XCTAssertTrue(project.canDeleteFlow(panel.id))
        }
    }

    /// Recovery successfully restored the originals but could not retire its evidence.
    /// The alert is confirmed once. No second attempt should be needed to see the error.
    @MainActor
    func testCleanupFailureAfterRecoveryIsShownOnTheFirstAttempt() async throws {
        try await withInterruptedProjectPanel { model, panel in
            let store = model.projectFlow, host = panel.host, window = panel.window
            let restore = "回復到寫入前…", manual = "我已手動處理…"
            let frozen = panel.snapshot.deletingLastPathComponent().path
            try Data("updated".utf8).write(to: panel.source)
            guard chflags(frozen, UInt32(UF_IMMUTABLE)) == 0 else { return XCTFail("Could not lock the fixture") }
            defer { XCTAssertEqual(chflags(frozen, 0), 0) }
            let previous = try XCTUnwrap(store.writeCheck(panel.id))
            let displayed = previous.verifiedNotice()
            XCTAssertEqual(displayed.journal.resolvingSymlinksInPath(), panel.journal.resolvingSymlinksInPath())
            try await self.waitFor { self.projectButton(restore, in: host) != nil }
            XCTAssertNil(self.projectButton(manual, in: host))
            let open = try XCTUnwrap(self.projectButton(restore, in: host))
            _ = try XCTUnwrap(open.accessibilityPerformPress?())
            try await self.waitFor { window.attachedSheet.flatMap { self.projectButton("回復", in: $0) } != nil }
            let confirm = try XCTUnwrap(self.projectButton("回復", in: try XCTUnwrap(window.attachedSheet)))
            _ = try XCTUnwrap(confirm.accessibilityPerformPress?())
            try await self.waitFor { window.attachedSheet == nil && store.writeCheck(panel.id) != previous }

            let finished = try JSONDecoder().decode(DeskRecovery.Record.self, from: Data(contentsOf: panel.journal))
            XCTAssertTrue(finished.rolledBack)
            XCTAssertEqual(try String(contentsOf: panel.source, encoding: .utf8), "Original fixture")
            XCTAssertTrue(FileManager.default.fileExists(atPath: frozen))
            XCTAssertFalse(store.canDeleteFlow(panel.id))
            try await self.waitFor { self.projectButton(manual, in: host) != nil }
            XCTAssertNotNil(self.projectButton(restore, in: host))
            // The panel may have resolved /var to /private/var while scanning the journal.
            let message = WorkspaceError.recoveryRequired(displayed.journal.path).localizedDescription
            XCTAssertTrue(self.containsProjectText(message, in: host))
            let reload = try XCTUnwrap(self.projectButton("重新檢查", in: host))
            _ = try XCTUnwrap(reload.accessibilityPerformPress?())
            try await self.waitFor { self.projectButton(restore, in: host) != nil && self.projectButton(manual, in: host) == nil }
            XCTAssertFalse(self.containsProjectText(message, in: host))
            XCTAssertTrue(FileManager.default.fileExists(atPath: panel.journal.path))
        }
    }

    @MainActor
    private func containsProjectText(_ text: String, in element: Any, substring: Bool = false) -> Bool {
        let node = element as AnyObject
        var values = [node.accessibilityLabel?(), (node as? NSAccessibilityProtocol)?.accessibilityValue() as? String]
        // SwiftUI static text can expose its AX value without adopting NSAccessibilityProtocol.
        if node.accessibilityRole?() == .staticText, let label = node as? NSObject,
           label.responds(to: NSSelectorFromString("accessibilityValue")) {
            values.append(label.value(forKey: "accessibilityValue") as? String)
        }
        if values.compactMap({ $0 }).contains(where: { substring ? $0.contains(text) : $0 == text }) { return true }
        return ((node.accessibilityChildren?() ?? nil) ?? []).contains { containsProjectText(text, in: $0, substring: substring) }
    }

    @MainActor
    private func withProjectWindow(
        _ model: WorkbenchModel, size: CGSize = CGSize(width: 1_200, height: 920),
        actions: @MainActor (NSWindow, NSView) async throws -> Void
    ) async throws {
        try await withWorkbenchWindow(size: size, content: {
            ProjectRoomView(store: model.projectFlow, legacyProjects: model.legacyProjects)
                .workbenchEnvironment(model)
        }, actions: actions)
    }

    @MainActor
    func testTaskButtonQueuesOnceWhileAnotherProjectRuns() async throws {
        try await checkBusyTaskButton(otherProject: true)
    }

    @MainActor
    func testTaskButtonDispatchesOnceDuringARoomReply() async throws {
        try await checkBusyTaskButton(otherProject: false)
    }

    @MainActor
    private func checkBusyTaskButton(otherProject: Bool) async throws {
        let runner = FakeCLIRunner([
            .claude: .init(result: .success(CLIRunResult(text: #"{"action":"speak","body":"Reply"}"#)), waitsForRelease: true),
            .codex: .init(result: .success(CLIRunResult(text: "Work")))
        ])
        defer { runner.requests.forEach { runner.release($0.id) } }
        var lounge = LoungeState(style: .meeting)
        lounge.handRaise = false
        let room = TeamRoom(title: "Lounge", participants: [.claude], lounge: lounge)
        let (model, disk, source) = try await makeModel(state: SavedState(rooms: [room]), runner: runner)
        let project = model.projectFlow
        let folder = source.deletingLastPathComponent().path
        var flow = ProjectFlow(title: "Waiting", folder: folder, members: [.claude, .codex])
        flow.lead = .claude
        flow.step = .executing
        flow.paused = true
        flow.plan = try ProjectFlowEngine.parsePlan(plan, members: flow.members)
        flow.plan?.rounds[0].status = .executing
        flow.plan?.tasks[0].member = .claude
        let wait = FlowQuotaWait(agent: .claude, stage: "task", message: "Usage limit")
        flow.quotaWaits = [wait]
        var other = ProjectFlow(title: "Running", folder: folder, members: [.claude, .codex])
        other.lead = .codex
        other.step = .executing
        other.plan = try ProjectFlowEngine.parsePlan(plan, members: other.members)
        other.plan?.rounds[0].status = .executing
        other.plan?.tasks[0].member = .claude
        model.archiveStore.state.archive.projectFlows = [flow, other]
        project.selectedFlowID = flow.id
        if otherProject {
            project.resumeFlow(other.id)
        } else {
            model.lounge.roomDraft = "One meeting turn."
            model.lounge.sendToRoom()
        }
        try await waitFor { runner.requests.count == 1 }
        let active = try XCTUnwrap(runner.requests.first)
        XCTAssertEqual(active.agent, .claude)
        XCTAssertEqual(active.access == .stagedWrite, otherProject)
        XCTAssertEqual(project.roomRunning, !otherProject)
        try await withProjectWindow(model) { _, host in
            let label = "交給 \(project.memberName(.codex)) 接手"
            try await self.waitFor { self.projectButton(label, in: host) != nil }
            let button = try XCTUnwrap(self.projectButton(label, in: host))
            XCTAssertTrue(button.accessibilityPerformPress?() == true)
            try await self.waitFor { project.flows.first?.plan?.tasks.first?.member == .codex }
            project.handOverQuotaWork(flow, wait: wait, to: .codex)
            if otherProject {
                XCTAssertEqual(project.runningProject?.id, other.id)
                XCTAssertEqual(runner.requests.map(\.agent), [.claude])
                XCTAssertEqual(try disk.load().projectFlows.first?.plan?.tasks.first?.member, .codex)
                runner.release(active.id)
            }
            try await self.waitFor { !project.flowRunning }
            XCTAssertEqual(project.roomRunning, !otherProject)
            XCTAssertEqual(runner.requests.dropFirst().filter { $0.access == .stagedWrite }.map(\.agent), [.codex])
            if otherProject {
                XCTAssertEqual(project.flows.last?.step, .acceptance)
                XCTAssertEqual(runner.requests.map(\.access), [.stagedWrite, .readFiles, .stagedWrite])
            } else {
                runner.release(active.id)
                try await self.waitFor { !project.roomRunning }
                XCTAssertEqual(runner.requests.count, 2)
            }
            XCTAssertTrue(runner.cancellations.isEmpty)
            try await self.waitFor { self.projectButton(label, in: host) == nil }
        }
        let saved = try XCTUnwrap(try disk.load().projectFlows.first)
        XCTAssertEqual(saved.plan?.tasks.first?.status, .done)
        XCTAssertEqual(saved.quotaWaits, [wait])
        XCTAssertTrue(saved.paused)
    }

    @MainActor
    func testQuotaTaskButtonStartsOnceAndCannotBeReusedToRequestAReport() async throws {
        try await exerciseQuotaTaskButton(english: false)
        try await exerciseQuotaTaskButton(english: true)
    }

    @MainActor
    private func exerciseQuotaTaskButton(english: Bool) async throws {
        let runner = FakeCLIRunner([.codex: .init(result: .success(CLIRunResult(text: "Handed over.")))])
        let alias = MemberID(rawValue: "fixture-same-account")
        let state = SavedState(members: MemberCard.defaults + [MemberCard(agent: alias, executor: .claude)])
        let (model, disk, source) = try await makeModel(state: state, runner: runner)
        let project = model.projectFlow
        var flow = ProjectFlow(title: "Assignment", folder: source.deletingLastPathComponent().path, members: [.claude, .codex, alias])
        var round = FlowRound(key: "one", title: "First", goal: "Check")
        round.status = .checking
        let workspace = try ProjectWorkspace(root: disk.root, flowID: flow.id)
        _ = try workspace.roundFolder(round.id, original: flow.folder)
        flow.lead = .claude
        flow.plan = FlowPlan(objective: "Goal", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [])
        flow.step = .executing
        flow.paused = true
        let wait = FlowQuotaWait(agent: .claude, stage: "report", message: "Usage limit")
        flow.quotaWaits = [wait]
        model.archiveStore.state.archive.projectFlows = [flow]
        project.selectedFlowID = flow.id
        XCTAssertTrue(project.addFlowTask(flow.id, member: .claude, goal: "EXTRA"))
        let shown = try XCTUnwrap(project.flows.first)
        let name = project.memberName(.codex)
        let store = model.archiveStore.state
        func refuse(_ replacement: ProjectFlow, line: UInt = #line) {
            store.archive.projectFlows[0] = replacement
            project.handOverQuotaWork(shown, wait: wait, to: .codex)
            XCTAssertFalse(project.flowRunning, line: line)
            XCTAssertEqual(project.flows.first, replacement, line: line)
            XCTAssertTrue(runner.requests.isEmpty, line: line)
        }
        var changed = shown
        changed.quotaWaits = [FlowQuotaWait(agent: .claude, stage: "report", message: "New wait")]
        refuse(changed)
        changed = shown
        changed.plan?.tasks[0].id = UUID()
        refuse(changed)
        changed = shown
        changed.plan?.rounds[0].id = UUID()
        _ = try workspace.roundFolder(try XCTUnwrap(changed.activeRound?.id), original: flow.folder)
        refuse(changed)
        changed = shown
        changed.paused = false
        refuse(changed)
        changed = shown
        changed.plan?.rounds[0].status = .executing
        refuse(changed)
        changed = shown
        changed.plan?.tasks[0].status = .done
        refuse(changed)
        store.archive.projectFlows[0] = shown
        try await withProjectWindow(model) { _, host in
            let label = "交給 \(name) 接手"
            try await self.waitFor { self.projectButton(label, in: host) != nil }
            XCTAssertNil(self.projectButton("交給 \(project.memberName(alias)) 接手", in: host))
            XCTAssertNil(self.projectButton("請 \(name) 代寫本輪報告", in: host))
            if english { store.archive.settings.language = .english }
            let transfer = english ? "Hand to \(name)" : label
            try await self.waitFor { self.projectButton(transfer, in: host) != nil }
            let button = try XCTUnwrap(self.projectButton(transfer, in: host))
            XCTAssertTrue(button.accessibilityPerformPress?() == true)
            try await self.waitFor { !project.flowRunning && runner.requests.count == 1 }
            let report = english ? "Ask \(name) for the round report" : "請 \(name) 代寫本輪報告"
            try await self.waitFor { self.projectButton(report, in: host) != nil }
            XCTAssertNil(self.projectButton(transfer, in: host))
            project.handOverQuotaWork(shown, wait: wait, to: .codex)
            XCTAssertFalse(project.flowRunning)
            XCTAssertEqual(runner.requests.map(\.agent), [.codex])
            XCTAssertEqual(runner.requests.first?.access, .stagedWrite)
        }
        let saved = try XCTUnwrap(try disk.load().projectFlows.first)
        XCTAssertEqual(saved.lead, .claude)
        XCTAssertEqual(saved.quotaWaits.map(\.id), [wait.id])
        XCTAssertTrue(saved.paused)
        XCTAssertEqual(saved.activeRound?.status, .checking)
        XCTAssertEqual(saved.plan?.tasks.first?.status, .done)
        XCTAssertEqual(saved.plan?.tasks.first?.member, .codex)
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "Original fixture")
    }

    @MainActor
    func testQuotaBannerOnlyOffersCurrentWritersAndPostsTheSelectedSummaryOnce() async throws {
        let runner = FakeCLIRunner([.codex: .init(result: .success(CLIRunResult(text: "One summary")))])
        let (model, disk, source) = try await makeModel(state: SavedState(settings: NativeSettings(language: .zhTW)),
                                                       runner: runner)
        let project = model.projectFlow
        var flow = ProjectFlow(title: "Assignment", folder: source.deletingLastPathComponent().path, members: [.claude, .codex])
        var round = FlowRound(key: "one", title: "First", goal: "Check")
        round.status = .checking
        flow.lead = .claude
        flow.plan = FlowPlan(objective: "Goal", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [])
        flow.step = .executing
        flow.paused = false // A relaunch during delegation has no pause marker.
        let wait = FlowQuotaWait(agent: .claude, stage: "report", message: "Usage limit")
        flow.quotaWaits = [wait]
        model.archiveStore.state.archive.projectFlows = [flow]
        project.selectedFlowID = flow.id
        let name = project.memberName(.codex)
        try await withProjectWindow(model) { _, host in
            try await self.waitFor { self.projectButton("請 \(name) 代寫本輪報告", in: host) != nil }
            model.activity.state.flowRunning = true
            XCTAssertNil(project.writingHandoff(for: flow, from: .claude))
            try await self.waitFor { self.projectButton("請 \(name) 代寫本輪報告", in: host) == nil }
            model.activity.state.flowRunning = false
            model.archiveStore.state.archive.settings.language = .english
            try await self.waitFor { self.projectButton("Ask \(name) for the round report", in: host) != nil }
            let report = flow
            flow.plan?.rounds[0].id = UUID()
            model.archiveStore.state.archive.projectFlows[0] = flow
            project.delegateWriting(report, wait: wait, to: .codex)
            XCTAssertTrue(runner.requests.isEmpty)
            XCTAssertFalse(project.flowRunning)
            flow.step = .acceptance
            flow.plan?.rounds[0].status = .accepted
            model.archiveStore.state.archive.projectFlows[0] = flow
            let stale = FlowQuotaWait(agent: .claude, stage: "report", message: "Usage limit")
            project.delegateWriting(flow, wait: stale, to: .codex)
            XCTAssertFalse(project.flowRunning)
            let label = "Ask \(name) for the summary"
            try await self.waitFor { self.projectButton(label, in: host) != nil }
            model.archiveStore.state.archive.projectFlows[0].quotaWaits.append(
                FlowQuotaWait(agent: .codex, stage: "busy", message: "Usage limit"))
            try await self.waitFor { self.projectButton(label, in: host) == nil }
            XCTAssertTrue(runner.requests.isEmpty)
            model.archiveStore.state.archive.projectFlows[0].quotaWaits = [wait]
            model.archiveStore.state.archive.settings.language = .zhTW
            let action = "請 \(name) 代寫總結"
            try await self.waitFor { self.projectButton(action, in: host) != nil }
            let control = try XCTUnwrap(self.projectButton(action, in: host))
            _ = try XCTUnwrap(control.accessibilityPerformPress?())
            try await self.waitFor { !project.flowRunning && project.flows.first?.step == .completed }
        }
        let finished = try XCTUnwrap(try disk.load().projectFlows.first)
        XCTAssertEqual(finished.lead, .claude)
        XCTAssertTrue(finished.quotaWaits.isEmpty)
        XCTAssertEqual(finished.completionReport, "One summary")
        XCTAssertEqual(runner.requests.map(\.agent), [.codex])
    }

    @MainActor
    func testOtherProjectHasOnlyANavigationButtonAndCannotPauseOrStopTheActiveProject() async throws {
        let runner = FakeCLIRunner([
            .claude: .init(result: .success(CLIRunResult(text: plan))),
            .codex: .init(result: .success(CLIRunResult(text: "Update")), waitsForRelease: true)
        ])
        defer { runner.requests.forEach { runner.release($0.id) } }
        let (model, disk, source) = try await makeModel(state: SavedState(settings: NativeSettings(language: .zhTW)),
                                                       runner: runner)
        let project = model.projectFlow
        let folder = source.deletingLastPathComponent()
        project.createFlow(title: "Alpha", folder: folder.path, members: [.claude, .codex], reviewLevel: .standard)
        let a = try XCTUnwrap(project.selectedFlowID)
        project.chooseFlowLead(a, agent: .claude)
        try await waitFor { !project.flowRunning }
        var b = ProjectFlow(title: "Beta", folder: folder.path, members: [.claude, .codex])
        b.step = .executing
        b.lead = .claude
        b.plan = try ProjectFlowEngine.parsePlan(plan, members: b.members)
        b.plan?.rounds[0].status = .executing
        model.archiveStore.state.archive.projectFlows.append(b)
        XCTAssertTrue(project.confirmPlan(a, reviewLevel: .standard))
        try await waitFor { runner.requests.last?.access == .stagedWrite }
        let work = try XCTUnwrap(runner.requests.last)
        project.selectedFlowID = b.id
        let activity = project.flowActivity
        project.pauseFlow(b.id)
        project.stopFlow(b.id)
        project.showRunningProject(b.id)
        XCTAssertEqual(project.runningProject?.id, a)
        XCTAssertEqual(project.selectedFlowID, b.id)
        XCTAssertEqual(project.flowActivity, activity)
        XCTAssertFalse(project.flows.contains(where: \.paused))
        XCTAssertTrue(runner.cancellations.isEmpty)
        try await withProjectWindow(model) { _, host in
            @MainActor func button(_ title: String) -> AnyObject? { self.projectButton(title, in: host) }
            try await self.waitFor { button("前往執行中的專案") != nil }
            XCTAssertNil(button("暫停"))
            XCTAssertNil(button("中止"))
            model.archiveStore.state.archive.settings.language = .english
            try await self.waitFor { button("Go to running project") != nil }
            XCTAssertNil(button("Pause"))
            XCTAssertNil(button("Stop"))
            let jump = try XCTUnwrap(button("Go to running project"))
            _ = try XCTUnwrap(jump.accessibilityPerformPress?())
            try await self.waitFor { project.selectedFlowID == a && button("Pause") != nil && button("Stop") != nil }
            let pause = try XCTUnwrap(button("Pause"))
            _ = try XCTUnwrap(pause.accessibilityPerformPress?())
            try await self.waitFor { project.flows.first(where: { $0.id == a })?.paused == true }
            XCTAssertTrue(runner.cancellations.isEmpty)
            let stop = try XCTUnwrap(button("Stop"))
            _ = try XCTUnwrap(stop.accessibilityPerformPress?())
            try await self.waitFor { !project.flowRunning }
            XCTAssertEqual(runner.cancellations, [work.id])
            try await self.waitFor { button("Stop") == nil && button("Go to running project") == nil }
        }
        XCTAssertNil(project.runningProject)
        project.pauseFlow(b.id)
        project.showRunningProject(b.id)
        XCTAssertEqual(project.selectedFlowID, a)
        XCTAssertEqual(project.flows.first { $0.id == b.id }, b)
        XCTAssertEqual(try disk.load().projectFlows.first { $0.id == b.id }, b)
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "Original fixture")
    }

    @MainActor
    private func makeModel(state: SavedState = SavedState(), runner: FakeCLIRunner,
                           quotaReader: any AccountQuotaReading = FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        async throws -> (WorkbenchModel, LocalStateStore, URL) {
        let (fixture, store, source) = try await makeFixture(state: state, runner: runner, quotaReader: quotaReader)
        return (fixture.model, store, source)
    }

    @MainActor
    private func makeFixture(state: SavedState = SavedState(), runner: FakeCLIRunner,
                           quotaReader: any AccountQuotaReading = FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        async throws -> (WorkbenchFixture, LocalStateStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-project-stores-\(UUID())", isDirectory: true)
        let original = root.appendingPathComponent("original", isDirectory: true)
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let source = original.appendingPathComponent("sample.txt")
        try Data("Original fixture".utf8).write(to: source)
        let persistence = try LocalStateStore(root: root.appendingPathComponent("state"), protector: TestStateProtector())
        try persistence.save(state)
        let fixture = WorkbenchFixture(store: persistence, runner: runner, quotaReader: quotaReader)
        let model = fixture.model
        try await waitFor { model.lifecycle.host.isLoaded }
        XCTAssertEqual(model.archiveStore.storage, .saved)
        return (fixture, persistence, source)
    }

    @MainActor
    private func waitFor(_ ready: () -> Bool, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Project fixture did not reach its expected state.", line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
