@testable import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// The project page in the states of the reference pictures, on made-up data. With AIROOM_SAMPLES
/// they are written down.
@MainActor
final class ProjectSampleTests: XCTestCase {
    private var bench: ProjectBench!
    override func tearDown() async throws { bench?.close() }

    private let site = ProjectStates.siteID.uuidString

    func testEmpty() async throws {
        bench = try await ProjectBench(SampleTestCase.empty())
        XCTAssertTrue(bench.list("projects").isEmpty)
        XCTAssertNil(bench.value("project"))
        try await bench.sample("projects-empty")
    }

    func testForm() async throws {
        bench = try await ProjectBench(ProjectStates.state(.discussion), key: "new")
        XCTAssertEqual(bench.list("members").count, 2)
        XCTAssertNil(bench.value("project"), "The form stands where the project would be.")
        try await bench.sample("projects-form")
    }

    func testDiscussion() async throws {
        bench = try await ProjectBench(ProjectStates.state(.discussion) { $0.calls = 2 }, key: site)
        XCTAssertEqual(bench.step, "discussion")
        XCTAssertEqual(bench.list("messages").count, 3)
        try await bench.sample("projects-discussion")
    }

    func testPlan() async throws {
        bench = try await ProjectBench(ProjectStates.state(.plan), key: site)
        XCTAssertEqual((bench.object("plan")["rounds"] as? [Any])?.count, 2)
        try await bench.sample("projects-plan")
    }

    func testUnfinishedPlanChangeAfterReopening() async throws {
        for (index, sample) in ["projects-change-plan", "projects-change-round", "projects-change-english"].enumerated() {
            let id = SampleTestCase.id(81 + index)
            let pending = index == 2
                ? "Keep the menu readable on phones.\nCheck the opening hours before launch."
                : "保留茶館首頁的照片 🍵\n請把菜單和營業時間排在一起，方便客人用手機查看。"
            var state = ProjectStates.state(index == 1 ? .executing : .plan) { flow in
                flow.id = id
                flow.planRequests = ["Keep the address", pending]
                flow.revisionPending = true
                if index == 1 {
                    flow.plan?.rounds[0].status = .accepted
                    flow.currentRound = 1
                }
            }
            state.rooms[0].projectID = id
            if index == 2 { state.settings.language = .english }
            let reopened = try await ProjectBench(state, key: id.uuidString)
            defer { reopened.close() }
            XCTAssertEqual(reopened.object("project")["pendingPlanChange"] as? String, pending)
            if index == 1 {
                XCTAssertEqual(reopened.object("round")["isPending"] as? Bool, true)
            } else {
                XCTAssertNotNil(reopened.value("plan"))
            }
            XCTAssertTrue(reopened.runner.calls.isEmpty)
            try await reopened.sample(sample)
        }
    }

    /// A round while members work, with one task in every column of the board.
    private func openRunning() async throws {
        var state = ProjectStates.running { flow in
            flow.reviewLevel = .deep
            ProjectStates.update(&flow, ProjectStates.layout) {
                $0.reviewer = .codex
                $0.returns = 1
                $0.findings = "- [f1][重要] style.css：手機寬度下標題會被切掉，請改成可換行"
                $0.summary = "首頁完成，手機改成一欄。\n- 主按鈕改成橘色\n- 標題換成暖色的版本"
            }
        }
        state.projectFlows[0].paused = true
        bench = try await ProjectBench(state, key: site)
        try FileManager.default.createDirectory(at: bench.site, withIntermediateDirectories: true)
        // The core copies the folder before a member starts, so it has to be a real one.
        bench.host.state.archive.projectFlows[0].folder = bench.site.path
        // A completed task must be present in the round copy. A missing copy restarts all its tasks.
        let workspace = try ProjectWorkspace(root: XCTUnwrap(bench.host.stateRoot), flowID: ProjectStates.siteID)
        let copy = try workspace.roundFolder(ProjectStates.plan().rounds[0].id, original: bench.site.path)
        try Data("[]".utf8).write(to: copy.appendingPathComponent("menu.json"))
        try await bench.project("resume")
        try await bench.wait("a member at work") { bench.runner.calls.count == 1 && (bench.value("activity") as? String ?? "").contains("首頁版面") }
        try await bench.wait("in progress") { bench.list("tasks").contains { $0["column"] as? Int == 1 } }
    }

    func testBoardAndReports() async throws {
        try await openRunning()
        XCTAssertEqual(Set(bench.list("tasks").compactMap { $0["column"] as? Int }), [0, 1, 2])
        try await bench.sample("projects-board", key: site + "/board")
        let text = try await bench.project("report", ["task": ProjectStates.menu.uuidString]) as? String
        XCTAssertEqual(text?.contains("38 項"), true)
        try await bench.sample("projects-reports", key: site + "/reports/" + ProjectStates.menu.uuidString, answers: ["projects.report": text ?? ""])
    }

    func testDispute() async throws {
        bench = try await ProjectBench(ProjectStates.running { flow in
            ProjectStates.update(&flow, ProjectStates.layout) {
                $0.status = .disputed
                $0.reviewer = .codex
                $0.summary = "標題已經能換行，複核看到的是舊版截圖。"
                $0.openFindings = [FlowFinding(id: "f1", severity: "重要", location: "style.css", request: "手機寬度下標題會被切掉，請改成可換行"),
                                   FlowFinding(id: "f2", severity: "一般", location: "index.html", request: "營業時間請放在頁首右側")]
                $0.disputes = [FlowDispute(findingID: "f1", reason: "標題已經會換行，截圖是舊版的"),
                               FlowDispute(findingID: "f2", reason: "這是另一項任務的範圍")]
            }
        }, key: site)
        XCTAssertEqual((bench.objects("disputes").first?["points"] as? [Any])?.count, 2)
        try await bench.sample("projects-dispute")
    }

    func testQuotaWait() async throws {
        bench = try await ProjectBench(ProjectStates.running { flow in
            flow.paused = true
            ProjectStates.update(&flow, ProjectStates.layout) {
                $0.status = .failed
                $0.failedAt = .running
                $0.error = "額度已用完"
            }
            var wait = FlowQuotaWait(agent: .claude, stage: "執行任務「首頁版面」", resetAt: ProjectStates.at(180), message: "5 小時額度已用完")
            wait.id = SampleTestCase.id(61)
            flow.quotaWaits = [wait]
        }, key: site)
        XCTAssertEqual(bench.objects("waits").first?["canHandOver"] as? Bool, true)
        try await bench.sample("projects-quota")
    }

    func testPaused() async throws {
        bench = try await ProjectBench(ProjectStates.running { flow in
            flow.paused = true
            ProjectStates.update(&flow, ProjectStates.layout) { $0.status = .done; $0.summary = "首頁完成。" }
        }, key: site)
        XCTAssertEqual(bench.object("project")["isPaused"] as? Bool, true)
        try await bench.sample("projects-paused")
    }

    func testAcceptance() async throws {
        bench = try await ProjectAcceptanceTests.waitingForTheOwner()
        XCTAssertEqual(bench.object("acceptance")["count"] as? Int, 3)
        try await bench.sample("projects-acceptance")
    }

    func testCompleted() async throws {
        bench = try await ProjectBench(ProjectStates.state(.completed) { flow in
            for index in flow.plan!.rounds.indices { flow.plan!.rounds[index].status = .accepted }
            for index in flow.plan!.tasks.indices { flow.plan!.tasks[index].status = .done }
            flow.currentRound = 1
            flow.completionReport = "首頁和菜單頁都上線了。\n- 菜單改由 `menu.json` 更新\n- 還沒處理：訂位頁的樣式"
        }, key: site)
        XCTAssertNotNil(bench.value("summary"))
        try await bench.sample("projects-completed")
    }

    func testOlder() async throws {
        var state = SampleTestCase.empty()
        state.projects = [ProjectRecord(id: SampleTestCase.id(71), title: "菜單翻譯", originalFolder: "C:/範例/menu", task: "把菜單翻成英文，品名保留中文。", createdAt: ProjectStates.at(-9_000)),
                          ProjectRecord(id: SampleTestCase.id(72), title: "店內海報", originalFolder: "C:/範例/poster", task: "做一張夏季海報", phase: .accepted, report: "海報做好了。", createdAt: ProjectStates.at(-9_900))]
        var workflow = TeamProjectWorkflow(id: SampleTestCase.id(71))
        workflow.discussion = [RoomEntry(id: SampleTestCase.id(73), speaker: .user, displayName: "使用者", body: "品名要不要音譯？", createdAt: ProjectStates.at(-8_999)),
                               RoomEntry(id: SampleTestCase.id(74), speaker: .assistant, agent: .claude, displayName: "Claude Code", body: "建議保留中文，旁邊加一行說明。", createdAt: ProjectStates.at(-8_998))]
        state.teamWorkflows = [workflow]
        bench = try await ProjectBench(state, key: "older")
        XCTAssertEqual(bench.list("olderProjects").count, 2)
        try await bench.sample("projects-older")
    }
}
