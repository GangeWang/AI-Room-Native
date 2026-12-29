@testable import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// What the project page sends, and what every call on it does or refuses.
@MainActor
final class ProjectsPageTests: XCTestCase {
    private var bench: ProjectBench!
    override func tearDown() async throws { bench?.close() }

    private let site = ProjectStates.siteID.uuidString
    private static let claude = MemberID.claude.rawValue, codex = MemberID.codex.rawValue
    private static let plan = """
    {"objective":"換成暖色","scope":"首頁","deliverables":["首頁"],"acceptance":["看得清楚"],
     "rounds":[{"key":"r1","title":"首頁","goal":"先做首頁"},{"key":"r2","title":"菜單","goal":"接資料"}],
     "tasks":[{"key":"t1","round":"r1","title":"版面","member":"claude","goal":"做版面","files":["index.html"]},
              {"key":"t2","round":"r1","title":"資料","member":"codex","goal":"整理資料","files":["menu.json"]},
              {"key":"t3","round":"r2","title":"菜單頁","member":"codex","goal":"排菜單","files":["menu.html"]}]}
    """
    /// Lets members write only where the core gives them a copy of a task.
    private static func edits(_ files: (name: String, text: String)...) -> (URL) throws -> Void {
        let left = Files(files)
        return { folder in
            let stages = folder.deletingLastPathComponent().deletingLastPathComponent()
            let tasks = WorkspacePaths.stages(in: stages.deletingLastPathComponent(), tasks: true)
            guard folder.lastPathComponent == "work", stages.path == tasks.path,
                  let (name, text) = left.next() else { return }
            try Data(text.utf8).write(to: folder.appendingPathComponent(name))
        }
    }

    // MARK: From the first idea to the summary

    func testAProjectGoesFromTheFormToTheSummary() async throws {
        bench = try await ProjectBench(SampleTestCase.empty(), key: "new")
        try Data("舊的首頁".utf8).write(to: bench.site.appendingPathComponent("index.html"))
        let made = try await bench.call("projects.create", ["title": " ", "folder": bench.site.path, "members": [Self.claude, Self.codex], "level": "fast"]) as? [String: Any]
        let id = try XCTUnwrap(made?["id"] as? String)
        try await bench.open(id)
        XCTAssertEqual(bench.object("project")["title"] as? String, "site", "Without a name the folder's is used.")
        XCTAssertEqual(bench.step, "discussion")

        // Everybody answers once.
        try await bench.project("send", ["text": "首頁換成暖色", "purpose": "ask"])
        try await bench.wait("talking") { bench.value("isTalking") as? Bool == true && bench.list("messages").contains { $0["state"] as? String == "replying" } }
        try await bench.refused("chooseLead", ["member": Self.claude], code: "talking")
        try await bench.answer("我看過了", call: 1)
        try await bench.answer("沒問題", call: 2)
        try await bench.wait("discussed") { bench.value("isTalking") as? Bool == false && bench.list("messages").count == 3 }
        XCTAssertEqual(bench.list("messages").map { $0["member"] as? String }, [nil, Self.claude, Self.codex])

        try await bench.project("chooseLead", ["member": Self.claude])
        try await bench.wait("planning") { (bench.value("activity") as? String ?? "").contains("正在寫方案") }
        try await bench.refused("chooseLead", ["member": Self.codex], code: "running")
        try await bench.answer(Self.plan, call: 3)
        try await bench.wait("plan") { bench.step == "plan" && bench.value("isRunning") as? Bool == false }
        XCTAssertEqual(bench.object("plan")["lead"] as? String, "Claude Code")
        XCTAssertNil(bench.value("activity"))

        try await bench.project("changePlan", ["note": "資料先做"])
        try await bench.answer(Self.plan, call: 4)
        try await bench.wait("second plan") { bench.object("plan")["version"] as? Int == 2 }

        bench.runner.edits = Self.edits(("index.html", "暖色的首頁"), ("menu.json", "[]"))
        try await bench.wait("free") { bench.value("isRunning") as? Bool == false }
        try await bench.project("confirmPlan", ["level": "fast", "note": "小心一點"])
        try await bench.wait("two at once") { bench.runner.calls.count == 6 && (bench.value("activity") as? String ?? "").contains("\n") }
        XCTAssertTrue(bench.runner.calls[4].prompt.contains("小心一點"))
        try await bench.answer("版面好了", call: 6)
        try await bench.answer("資料好了", call: 6)
        try await bench.answer("這一輪做完了", call: 7)
        try await bench.wait("acceptance") { bench.step == "acceptance" && bench.value("isRunning") as? Bool == false }
        XCTAssertEqual(bench.object("acceptance")["report"] as? String, "這一輪做完了")
        XCTAssertEqual((bench.object("acceptance")["files"] as? [[String: Any]])?.map { $0["path"] as? String }, ["index.html", "menu.json"])
        let sides = try await bench.project("preview", ["path": "menu.json"]) as? [String: String]
        XCTAssertEqual(sides?["after"], "[]")
        try await bench.refused("preview", ["path": "README.md"], code: "noSuchFile")
        XCTAssertFalse(FileManager.default.fileExists(atPath: bench.site.appendingPathComponent("menu.json").path), "Nothing is written before the owner agrees.")

        try await bench.refused("accept", ["files": [[String: Any]]()], code: "filesChanged")
        let files = try await bench.project("changes") as? [[String: Any]] ?? []
        try await bench.project("accept", ["files": files])
        XCTAssertEqual(try String(contentsOf: bench.site.appendingPathComponent("menu.json"), encoding: .utf8), "[]")
        try await bench.wait("next round") { bench.object("round")["number"] as? Int == 2 }
        XCTAssertEqual(bench.object("round")["isPending"] as? Bool, true)

        bench.runner.edits = Self.edits(("menu.html", "<ul>"))
        try await bench.project("startRound", ["note": ""])
        try await bench.answer("菜單頁好了", call: 8)
        try await bench.answer("第二輪好了", call: 9)
        try await bench.wait("second acceptance") { bench.step == "acceptance" && bench.value("isRunning") as? Bool == false }
        try await bench.project("accept", ["files": try await bench.project("changes")])
        try await bench.answer("都做完了", call: 10)
        try await bench.wait("completed") { bench.step == "completed" && bench.value("isRunning") as? Bool == false }
        XCTAssertEqual(bench.value("summary") as? String, "都做完了")
        XCTAssertTrue(bench.list("tasks").allSatisfy { $0["column"] as? Int == 2 })

        try await bench.project("newSegment")
        try await bench.wait("next segment") { bench.step == "discussion" }
        XCTAssertEqual(bench.object("project")["segment"] as? Int, 2)
        try await bench.refused("newSegment", code: "otherStep")
        XCTAssertEqual(bench.notices, [], "Nothing went wrong on the way.")
    }

    func testUnfinishedChangeIsBoundToTheDisplayedRequestAndRetriesOnce() async throws {
        let request = "改成藍色，保留新舊兩份菜單"
        for stage: FlowStep in [.plan, .executing] {
            let session = try await ProjectBench(ProjectStates.state(stage), key: site)
            defer { session.close() }
            XCTAssertNil(session.object("project")["pendingPlanChange"] as? String)
            try await session.refused("retryPlanChange", ["note": request], code: "otherStep")
            try await session.project("changePlan", ["note": "  " + request + "\n"])
            try await session.wait("change started") { session.value("isRunning") as? Bool == true }
            try await session.answer("not a plan", call: 1)
            try await session.wait("failed change") { session.value("isRunning") as? Bool == false && !session.host.activity.flowRunning }
            let saved = session.host.archive
            XCTAssertEqual(saved.projectFlows.first?.pendingPlanChange, request)
            XCTAssertEqual(session.object("project")["pendingPlanChange"] as? String, request)

            let reopened = try await ProjectBench(saved, key: site)
            defer { reopened.close() }
            XCTAssertEqual(reopened.object("project")["pendingPlanChange"] as? String, request)
            try await reopened.refused("retryPlanChange", ["note": "earlier request"], code: "otherStep")
            try await reopened.refused("retryPlanChange", ["note": request, "project": ProjectStates.menuID.uuidString], code: "otherStep")
            XCTAssertTrue(reopened.runner.calls.isEmpty)
            try await reopened.project("retryPlanChange", ["note": request])
            try await reopened.wait("retry started") { reopened.value("isRunning") as? Bool == true }
            XCTAssertNil(reopened.object("project")["pendingPlanChange"] as? String)
            try await reopened.refused("retryPlanChange", ["note": request], code: "running")
            try await reopened.answer(Self.plan, call: 1)
            try await reopened.wait("retried plan") { reopened.object("plan")["version"] as? Int == 2 && !reopened.host.activity.flowRunning }
            XCTAssertNil(reopened.object("project")["pendingPlanChange"] as? String)
            XCTAssertEqual(reopened.host.archive.projectFlows.first?.planRequests, [request])
            try await reopened.refused("retryPlanChange", ["note": request], code: "otherStep")
            XCTAssertEqual(reopened.runner.calls.count, 1)
        }
    }

    func testOverlongOwnerInputFailsBeforeSubmittingAnyJob() async throws {
        let input = String(repeating: "長", count: 4001)
        for stage: FlowStep in [.plan, .executing, .acceptance] {
            let state = ProjectStates.state(stage) { project in
                if stage == .acceptance { project.plan?.rounds[0].status = .awaitingAcceptance }
            }
            let session = try await ProjectBench(state, key: site)
            defer { session.close() }
            let previous = session.host.archive.projectFlows
            let actions = stage == .plan ? ["confirmPlan", "changePlan"] : stage == .executing ? ["startRound", "changePlan"] : ["return"]
            for action in actions {
                let message = try await session.refused(action, ["note": input, "level": "fast"], code: "failed")
                XCTAssertTrue(message.contains("4000") || message.contains("4,000"), message)
                XCTAssertTrue(session.runner.calls.isEmpty)
                XCTAssertEqual(session.host.archive.projectFlows, previous)
                XCTAssertEqual(session.value("isRunning") as? Bool, false)
            }
        }
    }

    func testAProjectNeedsAFolderAndTwoMembers() async throws {
        bench = try await ProjectBench(SampleTestCase.empty(), key: "new")
        XCTAssertEqual((bench.value("levels") as? [[String: Any]])?.map { $0["id"] as? String }, ["deep", "standard", "fast"])
        for with in [["folder": bench.root.path + "/nowhere", "members": [Self.claude, Self.codex]], ["folder": bench.site.path, "members": [Self.claude]]] as [[String: Any]] {
            try await bench.refused("create", with.merging(["title": "", "level": "standard"]) { $1 }, code: "failed")
        }
        XCTAssertTrue(bench.host.archive.projectFlows.isEmpty)
    }

    // MARK: Which project

    func testThePageKeepsTheProjectShownLast() async throws {
        bench = try await ProjectBench(ProjectStates.state(.discussion))
        XCTAssertEqual(bench.object("project")["id"] as? String, site, "The first one, when none was shown yet.")
        XCTAssertEqual(bench.list("projects").map { $0["folder"] as? String }, ["tea-shop-site", "menu"])
        try await bench.open(ProjectStates.menuID.uuidString)
        try await bench.open("new")
        try await bench.open("")
        XCTAssertEqual(bench.object("project")["id"] as? String, ProjectStates.menuID.uuidString)
        try await bench.open(UUID().uuidString)
        XCTAssertEqual(bench.object("project")["id"] as? String, site)
        try await bench.refused("resume", ["project": UUID().uuidString], code: "noSuchProject")
    }

    // MARK: The meeting room

    func testAMessageThatNamesAMemberCanBeWork() async throws {
        bench = try await ProjectBench(ProjectStates.running { flow in
            flow.paused = true
            ProjectStates.update(&flow, ProjectStates.layout) { $0.status = .failed; $0.failedAt = .running; $0.error = "斷線了" }
        }, key: site)
        func named(_ text: String) async throws -> String? { (try await bench.project("named", ["text": text]) as? [String: Any])?["member"] as? String }
        var member = try await named("@Codex 菜單加上價格")
        XCTAssertEqual(member, Self.codex)
        member = try await named("菜單加上價格")
        XCTAssertNil(member)
        try await bench.project("send", ["text": "@Codex 菜單加上價格", "purpose": "task"])
        try await bench.wait("one more") { bench.list("tasks").contains { $0["title"] as? String == "菜單加上價格" && $0["member"] as? String == Self.codex } }
        try await bench.project("send", ["text": "@Codex 用整數", "purpose": "supplement"])
        XCTAssertEqual(bench.host.archive.projectFlows[0].plan?.tasks.flatMap(\.supplements), ["用整數"])
        try await bench.refused("send", ["text": "沒有點名", "purpose": "task"], code: "noOneNamed")
        try await bench.refused("send", ["text": "@Codex", "purpose": "task"], code: "failed")
        try await bench.refused("send", ["text": " ", "purpose": "ask"], code: "nothingWritten")
        try await bench.refused("send", ["text": String(repeating: "字", count: 8_001), "purpose": "ask"], code: "failed")
        try await bench.refused("stopTalking", code: "notTalking")
        try await bench.open(ProjectStates.menuID.uuidString)
        member = try await named("@Codex 早安")
        XCTAssertNil(member, "In a discussion a name only says who should answer.")
    }

    func testTheDiscussionCanBeStopped() async throws {
        bench = try await ProjectBench(ProjectStates.state(.discussion), key: site)
        try await bench.project("send", ["text": "還有什麼？", "purpose": "ask"])
        try await bench.wait("asked") { bench.runner.calls.count == 1 }
        try await bench.refused("send", ["text": "快點", "purpose": "ask"], code: "talking")
        try await bench.project("stopTalking")
        try await bench.wait("silent") { bench.value("isTalking") as? Bool == false && bench.list("messages").count > 3 }
        XCTAssertNotEqual(bench.list("messages").last?["state"] as? String, "replying")
    }

    func testAMemberAnswersAboutTheirWork() async throws {
        bench = try await ProjectBench(ProjectStates.running { $0.paused = true }, key: site)
        try await bench.refused("ask", ["member": Self.codex, "text": " "], code: "nothingWritten")
        try await bench.refused("ask", ["member": "zcode", "text": "？"], code: "noSuchMember")
        try await bench.project("ask", ["member": Self.codex, "text": "價格哪裡來的？"])
        try await bench.wait("answering") { (bench.value("activity") as? String ?? "").contains("正在回答") }
        try await bench.answer("照現有頁面", call: 1)
        try await bench.wait("answer") { bench.list("answers").first?["text"] as? String == "照現有頁面" }
        try await bench.wait("free") { bench.value("isRunning") as? Bool == false }
        try await bench.project("ask", ["member": Self.codex, "text": "還有嗎？"])
        try await bench.wait("second call") { bench.runner.calls.count == 2 }
        bench.runner.answer(.failure(NativeCLIError.processFailed("斷線了")))
        try await bench.wait("told") { bench.notices.contains { $0.contains("斷線了") } }
    }

    // MARK: A round

    func testARoundIsPausedStoppedAndContinued() async throws {
        bench = try await ProjectBench(ProjectStates.running { $0.paused = true }, key: site)
        bench.host.state.archive.projectFlows[0].folder = bench.site.path
        for name in ["pause", "stop"] { try await bench.refused(name, code: "notRunning") }
        try await bench.project("setParallel", ["count": 1])
        try await bench.wait("one at a time") { bench.object("project")["maxParallel"] as? Int == 1 }
        try await bench.refused("setParallel", ["count": 4], code: "badCall")
        try await bench.project("resume")
        try await bench.wait("running") { bench.runner.calls.count == 1 && bench.object("project")["isPaused"] as? Bool == false }
        try await bench.refused("resume", code: "running")
        try await bench.refused("delete", code: "running")
        try await bench.project("pause")
        try await bench.wait("pausing") { bench.object("project")["isPaused"] as? Bool == true && (bench.value("activity") as? String ?? "").contains("不再派新任務") }
        try await bench.refused("pause", code: "notRunning")
        try await bench.project("stop")
        try await bench.wait("stopped") { bench.value("isRunning") as? Bool == false && bench.list("tasks").contains { $0["status"] as? String == "failed" } }
        for name in ["startRound", "changePlan"] { try await bench.refused(name, ["note": "x"], code: "otherStep") }
        try await bench.refused("confirmPlan", ["note": "", "level": "fast"], code: "otherStep")
    }

    func testEveryDisputeNeedsARuling() async throws {
        bench = try await ProjectBench(ProjectStates.running { flow in
            flow.paused = true
            ProjectStates.update(&flow, ProjectStates.layout) {
                $0.status = .disputed
                $0.returns = 1
                $0.openFindings = ["f1", "f2"].map { FlowFinding(id: $0, severity: "重要", location: $0 == "f1" ? "index.html" : "style.css", request: "改") }
                $0.disputes = ["f1", "f2"].map { FlowDispute(findingID: $0, reason: "不用改") }
            }
        }, key: site)
        let task = ProjectStates.layout.uuidString
        try await bench.refused("rule", ["task": task, "verdicts": ["f1": "author"]], code: "failed")
        try await bench.refused("rule", ["task": ProjectStates.hours.uuidString, "verdicts": ["f1": "author"]], code: "otherStep")
        try await bench.refused("rule", ["task": UUID().uuidString, "verdicts": [String: String]()], code: "noSuchTask")
        try await bench.project("rule", ["task": task, "verdicts": ["f1": "author", "f2": "review"]])
        try await bench.wait("ruled") { bench.objects("disputes").isEmpty && bench.list("tasks").contains { $0["status"] as? String == "fixing" } }
        XCTAssertEqual(bench.list("tasks").first { $0["status"] as? String == "fixing" }?["waivers"] as? Int, 1)
    }

    func testWorkOfAMemberWithoutQuotaIsHandedOver() async throws {
        bench = try await ProjectBench(ProjectStates.running { flow in
            flow.paused = true
            flow.quotaWaits = [FlowQuotaWait(agent: .claude, stage: "執行任務「首頁版面」", resetAt: ProjectStates.at(180), message: "")]
        }, key: site, quotaReader: SlowQuotas())
        bench.host.state.archive.projectFlows[0].folder = bench.site.path
        XCTAssertEqual(bench.objects("waits").first?["stoppedAt"] as? String, "停在：執行任務「首頁版面」。")
        try await bench.project("checkQuota", ["member": Self.claude])
        try await bench.wait("checking") { bench.objects("waits").first?["isChecking"] as? Bool == true }
        try await bench.refused("checkQuota", ["member": Self.claude], code: "alreadyChecking")
        try await bench.refused("handOver", ["from": Self.codex, "to": Self.claude], code: "nothingToHandOver")
        try await bench.refused("handOver", ["from": Self.claude, "to": "zcode"], code: "noSuchMember")
        try await bench.project("handOver", ["from": Self.claude, "to": Self.codex])
        try await bench.wait("handed over") { bench.list("tasks").filter { $0["member"] as? String == Self.claude }.isEmpty }
        XCTAssertEqual(bench.objects("waits").first?["canHandOver"] as? Bool, false)
    }

    /// Reports and unreadable reviews are long; the board says only that there is one.
    func testLongTextsAreSentOnRequest() async throws {
        let long = String(repeating: "很長的匯報。", count: 2_000)
        bench = try await ProjectBench(ProjectStates.running { flow in
            ProjectStates.update(&flow, ProjectStates.hours) { $0.summary = long }
            ProjectStates.update(&flow, ProjectStates.layout) { $0.status = .failed; $0.failedAt = .reviewing; $0.error = "複核讀不懂\n" + long }
        }, key: site)
        let sent = try JSONSerialization.data(withJSONObject: bench.client.views("projects")[0])
        XCTAssertLessThan(sent.count, 20_000)
        let report = try await bench.project("report", ["task": ProjectStates.hours.uuidString]) as? String
        XCTAssertEqual(report, long)
        let failed = try XCTUnwrap(bench.list("tasks").first { $0["status"] as? String == "failed" })
        XCTAssertEqual(failed["failure"] as? String, "複核讀不懂")
        XCTAssertEqual(failed["hasReview"] as? Bool, true)
        let review = try await bench.project("review", ["task": ProjectStates.layout.uuidString]) as? String
        XCTAssertEqual(review, long)
        try await bench.refused("report", ["task": UUID().uuidString], code: "noSuchTask")
    }
}

/// One file for each task, in the order the members start.
private final class Files: @unchecked Sendable {
    private let lock = NSLock()
    private var left: [(name: String, text: String)]
    init(_ files: [(name: String, text: String)]) { left = files }
    func next() -> (name: String, text: String)? { lock.withLock { left.isEmpty ? nil : left.removeFirst() } }
}

/// An account check that never comes back.
private struct SlowQuotas: AccountQuotaReading {
    func query(agent: Executor, settings: NativeSettings, timeout: TimeInterval) async -> AccountQuota {
        try? await Task.sleep(for: .seconds(60))
        return AccountQuota(agent: agent, windows: [])
    }
}
