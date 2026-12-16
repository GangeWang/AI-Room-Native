import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

/// Bypass disabled controls deliberately. A different host can invoke the same commands.
@MainActor
final class SuspendedWorkflowTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("suspended-\(UUID())")
    private let runner = FakeCLIRunner([
        .claude: .init(result: .success(CLIRunResult(text: #"{"action":"pass"}"#))),
        .codex: .init(result: .success(CLIRunResult(text: #"{"action":"pass"}"#)))
    ])
    private let damaged = Data("unverified".utf8)
    private var file: URL { root.appendingPathComponent("state.aesgcm") }

    override func tearDown() async throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    private func wait(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func suspended(phase: LoungePhase = .paused) async throws -> WorkbenchModel {
        let disk = try LocalStateStore(root: root, protector: TestStateProtector())
        let room = TeamRoom(title: "Meeting", participants: [.claude], lounge: LoungeState(style: .meeting))
        let flow = ProjectFlow(title: "Flow", folder: root.path, members: [.claude, .codex])
        let item = ScheduledActivity(name: "Reminder", action: .reminder, text: "test", hour: 9, minute: 0)
        let record = ProjectRecord(title: "Legacy", originalFolder: root.path, task: "Original")
        var table = RoundtableTopic(title: "Test", kind: .candidates, material: "Tea",
                                    members: [.claude, .codex], lead: .claude, peerReview: false)
        table.status = .prepared
        table.submissions = [RoundtableSubmission(agent: .claude, text: "Tea")]
        try disk.save(SavedState(rooms: [room], projects: [record], schedules: [item],
                                 roundtableTopics: [table], projectFlows: [flow]))
        let backup = try disk.backup()
        let fixture = WorkbenchFixture(store: disk, runner: runner,
                                       quotaReader: FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        let model = fixture.model
        try await wait { model.stateLoaded }
        XCTAssertEqual(model.storage, .saved)
        fixture.state.archive.rooms[0].lounge.phase = phase
        fixture.state.archive.rooms[0].lounge.meetingPending = [.claude]
        fixture.state.archive.rooms[0].lounge.handRaise = false
        try damaged.write(to: file)
        model.restore(from: backup)
        XCTAssertNotNil(model.unverifiedSafetyCopy)
        XCTAssertEqual(model.storage, .unavailable)
        return model
    }

    func testARejectedTopicChangeDoesNotFlushTheComposerOrRemoveAttachments() async throws {
        let model = try await suspended()
        let attachment = ChatAttachment(fileName: "a.txt", kind: .text, mediaType: "text/plain", byteCount: 1)
        model.desk.chatAttachments[.claude] = [attachment]
        model.desk.chatDrafts[.claude] = "Draft"
        let original = model.archive
        model.desk.newTopic(for: .claude)
        model.desk.removeDraftAttachment(attachment.id, from: .claude)
        XCTAssertTrue(model.archive == original)
        XCTAssertEqual(model.desk.chatAttachments[.claude], [attachment])
        model.cancelUnverifiedRestore()
        model.desk.removeDraftAttachment(attachment.id, from: .claude)
        XCTAssertEqual(model.desk.chatAttachments[.claude], [attachment])
        XCTAssertEqual(try Data(contentsOf: file), damaged)
    }

    func testSchedulePageExplainsBothRestrictedStatesAndClearsAfterRestore() async throws {
        let model = try await suspended()
        let page = AutomationView(store: model.automation)
        XCTAssertTrue(page.storageNotice?.contains("僅供查看") == true)
        model.cancelUnverifiedRestore()
        XCTAssertTrue(page.storageNotice?.contains("記憶體") == true)
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        let backup = try XCTUnwrap(store.backups().first(where: { !$0.unverified && !$0.beforeRestore }))
        model.restore(from: backup.url)
        XCTAssertTrue(page.storageNotice?.contains("僅供查看") == true)
        model.confirmUnverifiedRestore()
        XCTAssertEqual(model.storage, .saved)
        XCTAssertNil(page.storageNotice)
    }

    func testScheduleFormHonorsSuspensionAndMemoryOnlyDeletion() async throws {
        let model = try await suspended()
        let store = model.automation
        let item = try XCTUnwrap(store.schedules.first)
        var form = ScheduleForm()
        form.edit(item)
        form.text = "Unsaved"
        let original = form
        XCTAssertEqual(store.storage, .unavailable)
        form.save(in: store)
        form.delete(item.id, from: store)
        XCTAssertEqual(form, original)
        XCTAssertEqual(store.schedules, [item])
        model.cancelUnverifiedRestore()
        XCTAssertEqual(store.storage, .memoryOnly)
        form.save(in: store)
        XCTAssertEqual(form, original)
        XCTAssertEqual(store.schedules, [item])
        form.delete(item.id, from: store)
        XCTAssertNil(form.editing)
        XCTAssertTrue(form.text.isEmpty)
        XCTAssertTrue(store.schedules.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), damaged)
    }

    func testSettingsAndProjectEditsWaitForTheRestoreDecision() async throws {
        let model = try await suspended()
        let original = model.archive
        let project = try XCTUnwrap(original.projectFlows.first)
        let task = try XCTUnwrap(original.projects.first)
        let reminder = try XCTUnwrap(original.schedules.first)
        let limit = project.maxParallel == 1 ? 2 : 1
        func edit() {
            model.projectFlow.setFlowParallel(project.id, limit)
            model.projectFlow.pauseFlow(project.id)
            model.legacyProjects.updateProjectTask(id: task.id, task: "New")
            model.automation.configureDailyOpening(enabled: !original.dailyOpening.enabled)
            model.automation.setSchedulesPaused(!original.schedulesPaused)
            model.automation.setSchedule(id: reminder.id, enabled: !reminder.enabled)
            model.automation.configureIdleChat(enabled: !original.autoChat.enabled, intervalMinutes: 120, dailyLimit: 2)
            model.lounge.setLoungeOption(handRaise: true)
            model.live.updateLiveConfig { $0.topic = "Edited" }
            model.live.updateLiveStage { $0.speechEnabled.toggle() }
        }
        edit()
        XCTAssertEqual(model.archive.projectFlows, original.projectFlows)
        XCTAssertEqual(model.archive.projects, original.projects)
        XCTAssertEqual(model.archive.dailyOpening, original.dailyOpening)
        XCTAssertEqual(model.archive.schedulesPaused, original.schedulesPaused)
        XCTAssertEqual(model.archive.schedules, original.schedules)
        XCTAssertEqual(model.archive.autoChat, original.autoChat)
        XCTAssertEqual(model.archive.rooms, original.rooms)
        XCTAssertEqual(model.archive.liveShow, original.liveShow)
        XCTAssertEqual(model.archive.liveStage, original.liveStage)
        model.automation.deleteSchedule(id: reminder.id)
        XCTAssertEqual(model.archive.schedules, original.schedules)
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.storage, .memoryOnly)
        edit()
        XCTAssertEqual(model.projectFlow.flows.first?.maxParallel, limit)
        XCTAssertEqual(model.projectFlow.flows.first?.paused, true)
        XCTAssertEqual(model.legacyProjects.projects.first?.task, "New")
        XCTAssertNotEqual(model.archive.dailyOpening.enabled, original.dailyOpening.enabled)
        XCTAssertNotEqual(model.archive.schedulesPaused, original.schedulesPaused)
        XCTAssertNotEqual(model.archive.schedules.first?.enabled, reminder.enabled)
        XCTAssertNotEqual(model.archive.autoChat.enabled, original.autoChat.enabled)
        XCTAssertEqual(model.archive.rooms.first?.lounge.handRaise, true)
        XCTAssertEqual(model.archive.liveShow.topic, "Edited")
        XCTAssertNotEqual(model.archive.liveStage.speechEnabled, original.liveStage.speechEnabled)
        model.automation.deleteSchedule(id: reminder.id)
        XCTAssertTrue(model.archive.schedules.isEmpty)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), damaged)
    }

    private func checkWork(phase: LoungePhase = .paused, filePath: StaticString = #filePath, line: UInt = #line,
                           _ action: (WorkbenchModel) -> Void) async throws {
        let model = try await suspended(phase: phase)
        for status in [StorageStatus.unavailable, .memoryOnly] {
            if status == .memoryOnly { model.cancelUnverifiedRestore() }
            XCTAssertEqual(model.storage, status)
            let before = model.archive
            action(model)
            XCTAssertFalse(model.anythingRunning, "Work started in \(status)", file: filePath, line: line)
            try await wait { !model.anythingRunning }
            XCTAssertTrue(runner.requests.isEmpty, "Request sent in \(status)", file: filePath, line: line)
            XCTAssertTrue(model.archive == before, "Changed archive in \(status)", file: filePath, line: line)
            XCTAssertEqual(try Data(contentsOf: file), damaged)
        }
    }

    func testResumeRequiresSavedStorage() async throws {
        try await checkWork { $0.lounge.continueLounge() }
    }

    func testPickingAHandRequiresSavedStorage() async throws {
        try await checkWork(phase: .awaitingHost) { $0.lounge.pickHand(.claude) }
    }

    func testRetryingRoundtablePreparationRequiresSavedStorage() async throws {
        try await checkWork { $0.roundtable.prepareRoundtable($0.archive.roundtableTopics[0].id) }
    }

    func testRoundtableRevealRequiresSavedStorage() async throws {
        try await checkWork { $0.roundtable.revealRoundtable($0.archive.roundtableTopics[0].id) }
    }

    func testRoundtableFindingsRequireSavedStorage() async throws {
        try await checkWork { $0.roundtable.recompileFindings($0.archive.roundtableTopics[0].id) }
    }
}
