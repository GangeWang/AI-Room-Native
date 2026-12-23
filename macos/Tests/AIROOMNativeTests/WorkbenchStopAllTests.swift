import Foundation
import XCTest
import AIROOMCore
@testable import AIROOMNative

/// Exercise the app's actual stop targets. A test that passes its own targets to
/// Workstation.stopAll cannot detect an omitted or misplaced WorkbenchModel argument.
@MainActor
final class WorkbenchStopAllTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("stop-all-\(UUID())", isDirectory: true)
    private let runner: FakeCLIRunner = {
        let held = FakeCLIRunner.Stub(result: .failure(CancellationError()), waitsForRelease: true)
        return FakeCLIRunner([.claude: held, .codex: held])
    }()

    private func makeModel() async throws -> (WorkbenchModel, LocalStateStore) {
        let root = self.root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let store = try LocalStateStore(root: root.appendingPathComponent("state"), protector: TestStateProtector())
        let meeting = TeamRoom(title: "Meeting", participants: [.claude], lounge: LoungeState(style: .meeting))
        let live = TeamRoom(title: "Live", participants: [.claude], isLiveRoom: true)
        try store.save(SavedState(rooms: [meeting, live],
                                  liveShow: LiveShowSettings(topic: "Fixture", turnDelaySeconds: 0, maxTurns: 2),
                                  liveStage: LiveStageSettings(agentBodies: false, obs: OBSSettings(enabled: false))))
        let model = WorkbenchModel(store: store, startsBackgroundWork: false, runner: runner,
                                   quotaReader: FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        try await waitFor { model.lifecycle.host.isLoaded }
        XCTAssertEqual(model.archiveStore.storage, .saved)
        return (model, store)
    }

    private func waitFor(file: StaticString = #filePath, line: UInt = #line, _ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Work did not reach the expected state.", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func startRequest(_ start: () -> Void) async throws -> UUID {
        let before = runner.requests.count
        start()
        try await waitFor { self.runner.requests.count == before + 1 }
        return try XCTUnwrap(runner.requests.last?.id)
    }

    private func startDesk(_ model: WorkbenchModel) async throws -> UUID {
        try await startRequest {
            model.desk.chatDrafts[.codex] = "Hold the desk reply."
            model.desk.submit(to: .codex)
        }
    }

    private func startPlan(_ model: WorkbenchModel) async throws -> UUID {
        let folder = root.appendingPathComponent("plan", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let flow = model.projectFlow
        flow.createFlow(title: "New project", folder: folder.path, members: [.claude, .codex], reviewLevel: .standard)
        let id = try XCTUnwrap(flow.selectedFlowID)
        return try await startRequest { flow.chooseFlowLead(id, agent: .claude) }
    }

    func testStopAllCancelsDeskBeforeLiveExactlyOnce() async throws {
        let (model, store) = try await makeModel()
        defer { runner.requests.forEach { runner.release($0.id) } }
        let live = try await startRequest { model.live.startLiveShow() }
        let desk = try await startDesk(model)
        XCTAssertTrue(model.activity.liveActive)
        XCTAssertTrue(model.desk.isBusy(.codex))
        XCTAssertTrue(runner.cancellations.isEmpty)

        model.stopAll()
        XCTAssertEqual(runner.cancellations, [desk, live])
        model.stopAll()
        XCTAssertEqual(runner.cancellations, [desk, live])
        guard runner.cancellations == [desk, live] else { return }
        try await waitFor { !model.activity.anythingRunning }
        XCTAssertEqual(runner.requests.count, 2)
        XCTAssertEqual(runner.cancellations, [desk, live])
        XCTAssertEqual(model.desk.messages(for: .codex).last?.role, .assistant)
        XCTAssertNil(model.desk.activeTopic(for: .codex)?.sessionID)
        let room = try XCTUnwrap(try store.load().rooms.first(where: \.isLiveRoom))
        XCTAssertEqual(room.entries.filter { $0.delivery == .interrupted }.count, 1)
        XCTAssertTrue(model.lifecycle.host.canRestore)
    }

    func testStopAllOrdersDeskRoomRoundtableLegacyAndPlan() async throws {
        let (model, store) = try await makeModel()
        defer { runner.requests.forEach { runner.release($0.id) } }
        // Start in reverse order. Use request IDs because the same members work on multiple jobs.
        let plan = try await startPlan(model)
        let old = model.legacyProjects
        let folder = root.appendingPathComponent("legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        old.projectTitleDraft = "Old project"
        old.projectFolderDraft = folder.path
        old.addProject()
        let id = try XCTUnwrap(old.projects.first?.id)
        let target = old.discussionTarget(for: id)
        old[draft: target] = "Discuss the original request."
        let legacy = try await startRequest { old.discussProject(target) }

        XCTAssertTrue(model.roundtable.openRoundtable(title: "Review", kind: .review, material: "Review this.",
                                                    attachments: [], members: [.claude, .codex],
                                                    lead: .claude, peerReview: false))
        try await waitFor { self.runner.requests.count == 4 }
        let preparations = Set(runner.requests.suffix(2).map(\.id))
        let room = try await startRequest {
            model.lounge.roomDraft = "One meeting turn."
            model.lounge.sendToRoom()
        }
        let desk = try await startDesk(model)
        XCTAssertTrue(runner.cancellations.isEmpty)
        model.stopAll()

        let cancelled = runner.cancellations
        XCTAssertEqual(cancelled.count, 6)
        XCTAssertEqual(Array(cancelled.prefix(2)), [desk, room])
        // The preparations run concurrently and have no ordering relative to one another.
        XCTAssertEqual(Set(cancelled.dropFirst(2).prefix(2)), preparations)
        XCTAssertEqual(Array(cancelled.suffix(2)), [legacy, plan])
        // A repeated cancellation can leave the count unchanged while one job is still waiting.
        let expected = preparations.union([desk, room, legacy, plan])
        guard Set(cancelled) == expected else {
            XCTFail("A stop target was missed or replaced.")
            return
        }
        try await waitFor { !model.activity.anythingRunning }
        XCTAssertEqual(runner.requests.count, 6)
        XCTAssertEqual(runner.cancellations, cancelled)
        let saved = try store.load()
        XCTAssertEqual(saved.rooms.first(where: \.isLounge)?.entries.last?.delivery, .interrupted)
        XCTAssertEqual(saved.roundtableTopics.first?.completed, 0)
        XCTAssertEqual(saved.teamWorkflows.first(where: { $0.id == id })?.discussion.last?.delivery, .failed)
        XCTAssertEqual(saved.projectFlows.first?.paused, true)
        XCTAssertTrue(model.lifecycle.host.canRestore)
    }

    func testStopAllCancelsPlanThenLiveBeforeCommandRepositorySetup() async throws {
        let (model, store) = try await makeModel()
        defer { runner.requests.forEach { runner.release($0.id) } }
        let plain = root.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let commands = model.commandRoom
        let id = try XCTUnwrap(commands.create(title: "Setup", goal: "Wait", folder: plain.path,
                                              commander: .claude, members: [], budgetLimit: 0))
        await commands.start(id)
        XCTAssertEqual(commands.pendingRepository, id)
        let live = try await startRequest { model.live.startLiveShow() }
        let plan = try await startPlan(model)

        // No suspension between queuing initialization and stopping it on the main actor.
        let pending = try XCTUnwrap(commands.initializeRepository(id))
        XCTAssertTrue(commands.isInitializing(id))
        XCTAssertFalse(pending.isCancelled)
        runner.onCancel = { _ in XCTAssertFalse(pending.isCancelled, "Commands must finish last") }
        model.stopAll()
        runner.onCancel = nil
        XCTAssertEqual(runner.cancellations, [plan, live])
        XCTAssertTrue(pending.isCancelled)
        if !pending.isCancelled { pending.cancel() } // Keep a broken stop path from running git init.
        await pending.value
        XCTAssertFalse(commands.hub.anyRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plain.appendingPathComponent(".git").path))
        XCTAssertEqual(try store.load().commandRooms.rooms.first?.status, .paused)
        guard runner.cancellations == [plan, live] else { return }
        try await waitFor { !model.activity.anythingRunning }
        XCTAssertEqual(runner.requests.count, 2)
        XCTAssertEqual(runner.cancellations, [plan, live])
        XCTAssertTrue(model.lifecycle.host.canRestore)
    }

    func testIdleStopAllFlushesPendingCommandChangesImmediately() async throws {
        let (model, store) = try await makeModel()
        let commands = model.commandRoom
        let id = try XCTUnwrap(commands.create(title: "Idle", goal: "Wait", folder: root.path,
                                              commander: .claude, members: [], budgetLimit: 3))
        commands.setBudget(id, limit: 9)
        XCTAssertFalse(model.activity.anythingRunning)
        XCTAssertEqual(commands.room(id)?.budget.limit, 9)
        // Stay on the main actor so the deferred save cannot satisfy the assertion.
        XCTAssertEqual(try store.load().commandRooms.rooms.first?.budget.limit, 3)
        model.stopAll()
        XCTAssertEqual(try store.load().commandRooms.rooms.first?.budget.limit, 9)
        XCTAssertTrue(runner.requests.isEmpty)
    }
}
