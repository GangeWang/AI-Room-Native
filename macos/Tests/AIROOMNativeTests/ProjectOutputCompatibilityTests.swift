import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

/// Exercises only the stores' existing interface. Run this same file against the parent
/// revision to check what a user actually saw, separately from the Core event assertions.
@MainActor
final class ProjectOutputCompatibilityTests: XCTestCase {
    private struct Fixture {
        let folder: URL
        let state: ArchiveStore
        let status: WorkbenchStatus
        let storage: LocalStateStore
        let runner: FakeCLIRunner
        let project: ProjectFlowStore
        let legacy: LegacyProjectStore
        let command: CommandRoomStore
        let alerts: Alerts

        @MainActor
        func create() throws -> UUID {
            project.createFlow(title: "Tea", folder: folder.path, members: [.claude, .codex], reviewLevel: .standard)
            return try XCTUnwrap(project.selectedFlowID)
        }
    }

    private final class Alerts {
        var titles: [String] = []
        var bodies: [String] = []
        func receive(_ title: String, _ body: String) {
            titles.append(title)
            bodies.append(body)
        }
    }

    private func fixture(holdPlan: Bool = false) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-ui-\(UUID())")
        let folder = root.appendingPathComponent("original")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        try Data("fixture".utf8).write(to: folder.appendingPathComponent("sample.txt"))
        let plan = """
        {"rounds":[{"key":"one","title":"Review","goal":"Update fixture"}],
         "tasks":[{"key":"edit","round":"one","title":"Edit","member":"codex",
                   "goal":"Update the fixture","files":["sample.txt"]}]}
        """
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: plan)), waitsForRelease: holdPlan)])
        let storage = try LocalStateStore(root: root.appendingPathComponent("state"), protector: TestStateProtector())
        let status = WorkbenchStatus()
        let state = ArchiveStore(persistence: storage, runner: runner, status: status)
        state.acceptLoadedState(SavedState(settings: NativeSettings(language: .zhTW)))
        let activity = AgentActivity()
        let alerts = Alerts()
        let quotas = AccountQuotaStore(archiveStore: state, reader: FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        let workspace = root.appendingPathComponent("workspace")
        let lounge = LoungeStore(archiveStore: state, activity: activity, status: status, runner: runner, workspace: workspace)
        let project = ProjectFlowStore(archiveStore: state, activity: activity, status: status, runner: runner,
                                       workspace: workspace, quotas: quotas, lounge: lounge.session, notify: alerts.receive)
        let legacy = LegacyProjectStore(archiveStore: state, activity: activity, status: status, runner: runner, notify: alerts.receive)
        let command = CommandRoomStore(archiveStore: state, activity: activity, quotas: quotas, runner: runner,
                                       dataFolder: root.appendingPathComponent("support"), toolExecutable: { nil },
                                       notify: alerts.receive)
        return Fixture(folder: folder, state: state, status: status, storage: storage, runner: runner,
                       project: project, legacy: legacy, command: command, alerts: alerts)
    }

    func testBothProjectStoresUseTheCurrentLanguageForRejections() async throws {
        let f = try fixture()
        let id = try f.create()
        for language in [InterfaceLanguage.zhTW, .english] {
            f.state.state.archive.settings.language = language
            let english = language == .english
            f.legacy.addProject()
            XCTAssertEqual(f.status.message, english ? "Enter a project name and choose an existing folder."
                                                    : "請輸入專案名稱並選取存在的專案資料夾")
            XCTAssertFalse(f.project.sayInProject(id, text: String(repeating: "🍵", count: 8_001)))
            XCTAssertEqual(f.status.message, english ? "Enter a message of 1 to 8,000 characters." : "訊息需介於 1 至 8,000 字。")
            XCTAssertFalse(f.project.supplementFlowTask(id, member: .codex, text: String(repeating: "茶", count: 2_001)))
            XCTAssertEqual(f.status.message, english ? "Enter a task supplement of 1 to 2,000 characters."
                                                    : "請輸入 1 至 2,000 字的任務補充。")
        }
        XCTAssertTrue(f.runner.requests.isEmpty)
        XCTAssertTrue(f.alerts.titles.isEmpty)
    }

    func testPlanningShowsTheLeadThenClearsAndNotifiesOnce() async throws {
        for language in [InterfaceLanguage.zhTW, .english] {
            let f = try fixture()
            let id = try f.create()
            f.state.state.archive.settings.language = language
            let english = language == .english
            f.project.chooseFlowLead(id, agent: .claude)
            XCTAssertEqual(f.project.flowActivity, english ? "\(f.project.memberName(.claude)) is drafting the plan…" : "\(f.project.memberName(.claude)) 正在寫方案……")
            let deadline = ContinuousClock.now + .seconds(5)
            while f.project.flowRunning && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(f.project.flowRunning)
            XCTAssertNil(f.project.flowActivity)
            XCTAssertEqual(f.alerts.titles, [english ? "Plan ready" : "方案寫好了"])
            XCTAssertEqual(f.alerts.bodies, ["Tea"])
            XCTAssertEqual(f.runner.requests.map(\.agent), [.claude])
            XCTAssertFalse(f.project.addFlowTask(id, member: .codex, goal: String(repeating: "茶", count: 4_001)))
            XCTAssertEqual(f.status.message, english ? "Enter a task of 1 to 4,000 characters."
                                                     : "請輸入 1 至 4,000 字的任務內容。")
        }
    }

    func testStoppingAnActivePlanClearsStatusAndProgressWithoutACompletionAlert() async throws {
        let f = try fixture(holdPlan: true)
        defer { f.runner.requests.forEach { f.runner.release($0.id) } }
        let id = try f.create()
        f.project.chooseFlowLead(id, agent: .claude)
        let deadline = ContinuousClock.now + .seconds(5)
        while f.runner.requests.isEmpty && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(f.runner.requests.count, 1)
        f.status.message = "Earlier status"
        f.project.stopFlow(id)
        while f.project.flowRunning && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(f.project.flowRunning)
        XCTAssertNil(f.status.message)
        XCTAssertNil(f.project.flowActivity)
        XCTAssertTrue(f.alerts.titles.isEmpty)
        XCTAssertEqual(try f.storage.load().projectFlows.first?.paused, true)
    }

    func testProjectQuotaRecoveryIsSavedAndDoesNotResendOrNotifyTwice() async throws {
        let f = try fixture()
        let id = try f.create()
        let name = f.project.memberName(.claude)
        let reset = Date.now.addingTimeInterval(3600)
        f.project.session.quotaWaits.recordWait(id, agent: .claude, stage: "Review",
                                                message: "Usage limit reached|\(Int(reset.timeIntervalSince1970))")
        f.project.flowQuotaTick(now: reset.addingTimeInterval(-120))
        XCTAssertEqual(f.alerts.titles, ["\(name) 的額度用完了"])
        f.project.flowQuotaTick(now: reset.addingTimeInterval(120))
        f.project.flowQuotaTick(now: reset.addingTimeInterval(240))
        XCTAssertEqual(f.alerts.titles, ["\(name) 的額度用完了", "\(name) 的額度應該恢復了"])
        XCTAssertEqual(f.alerts.bodies, ["專案「Tea」：TA 的工作先等著，不會自動重送。", "專案「Tea」：按「接著做」繼續，不會自動重送。"])
        let saved = try XCTUnwrap(f.storage.load().projectFlows.first?.quotaWaits.first)
        XCTAssertTrue(saved.ready)
        XCTAssertEqual(saved.stage, "Review")
        XCTAssertTrue(f.runner.requests.isEmpty)
    }

    func testCommandQuotaUsesTheCurrentLanguageAndStoresItsStage() async throws {
        let f = try fixture()
        let name = f.command.memberName(.claude)
        let message = "Usage limit reached|\(Int(Date.now.timeIntervalSince1970) + 3600)"
        f.command.quotaWaits.record(.claude, executor: .claude, message: message)
        XCTAssertEqual(try f.storage.load().commandQuotaWaits.map(\.stage), ["指揮室"])
        f.state.state.archive.settings.language = .english
        f.command.quotaWaits.record(.claude, executor: .claude, message: message)
        XCTAssertEqual(try f.storage.load().commandQuotaWaits.map(\.stage), ["Command room"])
        XCTAssertEqual(f.alerts.titles, ["\(name) 的額度用完了", "\(name) is out of quota"])
        XCTAssertEqual(f.alerts.bodies, ["指揮室裡 TA 的工作先停下，不會自動重送。", "Its command room work stops here; nothing is re-sent by itself."])
        XCTAssertTrue(f.runner.requests.isEmpty)
    }

    func testCommandErrorKeepsItsOriginalLanguageUntilCleared() async throws {
        let f = try fixture()
        f.state.state.storageAvailable = false
        func attempt() -> UUID? {
            f.command.create(title: "Tea", goal: "Read", folder: f.folder.path, commander: .claude, members: [.claude], budgetLimit: 0)
        }
        XCTAssertNil(attempt())
        f.state.state.archive.settings.language = .english
        XCTAssertEqual(f.command.lastError, "無法儲存指揮室。請先解鎖本機存檔。")
        f.command.clearError()
        XCTAssertNil(f.command.lastError)
        XCTAssertNil(attempt())
        XCTAssertEqual(f.command.lastError, "Command rooms cannot be saved. Unlock local storage before starting.")
        XCTAssertTrue(f.runner.requests.isEmpty)
        XCTAssertTrue(f.alerts.titles.isEmpty)
    }
}
