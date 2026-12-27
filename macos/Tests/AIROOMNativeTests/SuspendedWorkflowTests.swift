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
        try await wait { model.lifecycle.host.isLoaded }
        XCTAssertEqual(model.archiveStore.storage, .saved)
        fixture.state.archive.rooms[0].lounge.phase = phase
        fixture.state.archive.rooms[0].lounge.meetingPending = [.claude]
        fixture.state.archive.rooms[0].lounge.handRaise = false
        try damaged.write(to: file)
        model.restore(from: backup)
        XCTAssertNotNil(model.lifecycle.host.unverifiedCopy)
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        return model
    }

    func testARejectedTopicChangeDoesNotFlushTheComposerOrRemoveAttachments() async throws {
        let model = try await suspended()
        let attachment = ChatAttachment(fileName: "a.txt", kind: .text, mediaType: "text/plain", byteCount: 1)
        model.desk.chatAttachments[.claude] = [attachment]
        model.desk.chatDrafts[.claude] = "Draft"
        let original = model.archiveStore.archive
        model.desk.newTopic(for: .claude)
        model.desk.removeDraftAttachment(attachment.id, from: .claude)
        XCTAssertTrue(model.archiveStore.archive == original)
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
        XCTAssertEqual(model.archiveStore.storage, .saved)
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
        let original = model.archiveStore.archive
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
        XCTAssertEqual(model.archiveStore.archive.projectFlows, original.projectFlows)
        XCTAssertEqual(model.archiveStore.archive.projects, original.projects)
        XCTAssertEqual(model.archiveStore.archive.dailyOpening, original.dailyOpening)
        XCTAssertEqual(model.archiveStore.archive.schedulesPaused, original.schedulesPaused)
        XCTAssertEqual(model.archiveStore.archive.schedules, original.schedules)
        XCTAssertEqual(model.archiveStore.archive.autoChat, original.autoChat)
        XCTAssertEqual(model.archiveStore.archive.rooms, original.rooms)
        XCTAssertEqual(model.archiveStore.archive.liveShow, original.liveShow)
        XCTAssertEqual(model.archiveStore.archive.liveStage, original.liveStage)
        model.automation.deleteSchedule(id: reminder.id)
        XCTAssertEqual(model.archiveStore.archive.schedules, original.schedules)
        model.cancelUnverifiedRestore()
        XCTAssertEqual(model.archiveStore.storage, .memoryOnly)
        edit()
        XCTAssertEqual(model.projectFlow.flows.first?.maxParallel, limit)
        // Memory-only edits are allowed, but only a running project can be paused.
        XCTAssertNil(model.projectFlow.runningProject)
        XCTAssertEqual(model.projectFlow.flows.first?.paused, project.paused)
        XCTAssertEqual(model.legacyProjects.projects.first?.task, "New")
        XCTAssertNotEqual(model.archiveStore.archive.dailyOpening.enabled, original.dailyOpening.enabled)
        XCTAssertNotEqual(model.archiveStore.archive.schedulesPaused, original.schedulesPaused)
        XCTAssertNotEqual(model.archiveStore.archive.schedules.first?.enabled, reminder.enabled)
        XCTAssertNotEqual(model.archiveStore.archive.autoChat.enabled, original.autoChat.enabled)
        XCTAssertEqual(model.archiveStore.archive.rooms.first?.lounge.handRaise, true)
        XCTAssertEqual(model.archiveStore.archive.liveShow.topic, "Edited")
        XCTAssertNotEqual(model.archiveStore.archive.liveStage.speechEnabled, original.liveStage.speechEnabled)
        model.automation.deleteSchedule(id: reminder.id)
        XCTAssertTrue(model.archiveStore.archive.schedules.isEmpty)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), damaged)
    }

    private func checkWork(phase: LoungePhase = .paused, filePath: StaticString = #filePath, line: UInt = #line,
                           _ action: (WorkbenchModel) -> Void) async throws {
        let model = try await suspended(phase: phase)
        for status in [StorageStatus.unavailable, .memoryOnly] {
            if status == .memoryOnly { model.cancelUnverifiedRestore() }
            XCTAssertEqual(model.archiveStore.storage, status)
            let before = model.archiveStore.archive
            action(model)
            XCTAssertFalse(model.activity.anythingRunning, "Work started in \(status)", file: filePath, line: line)
            try await wait { !model.activity.anythingRunning }
            XCTAssertTrue(runner.requests.isEmpty, "Request sent in \(status)", file: filePath, line: line)
            XCTAssertTrue(model.archiveStore.archive == before, "Changed archive in \(status)", file: filePath, line: line)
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
        try await checkWork { $0.roundtable.prepareRoundtable($0.archiveStore.archive.roundtableTopics[0].id) }
    }

    func testRoundtableRevealRequiresSavedStorage() async throws {
        try await checkWork { $0.roundtable.revealRoundtable($0.archiveStore.archive.roundtableTopics[0].id) }
    }

    func testRoundtableFindingsRequireSavedStorage() async throws {
        try await checkWork { $0.roundtable.recompileFindings($0.archiveStore.archive.roundtableTopics[0].id) }
    }
}
