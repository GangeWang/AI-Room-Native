import XCTest
@testable import AIROOMCore

final class ProjectFlowTests: XCTestCase {
    let both: [MemberID] = [.claude, .codex]
    let plan = #"""
    ```json
    {"objective":"做開場白頁","scope":"只改 index.html","deliverables":["index.html"],"acceptance":["打開能看到開場白"],
     "rounds":[{"key":"r1","title":"草稿","goal":"寫出頁面"},{"key":"r2","title":"潤飾","goal":"調整樣式"},{"key":"r3","title":"空輪","goal":"x"}],
     "tasks":[{"key":"t1","round":"r1","title":"寫 HTML","member":"codex","goal":"建立頁面","criteria":["有標題"],"dependencies":[]},
              {"key":"t2","round":"r1","title":"寫文案","member":"Claude Code","goal":"台詞","dependencies":["t1","t9"]},
              {"key":"t3","round":"r2","title":"樣式","member":"claude","goal":"CSS","dependencies":["t2"]}]}
    ```
    """#

    private func revisingAfterKeepingFiles(_ note: String) throws -> ProjectPlanPrompt {
        var flow = ProjectFlow(title: "網站", folder: "/tmp", members: both)
        flow.lead = .claude
        var current = try ProjectFlowEngine.parsePlan(plan, members: both)
        current.rounds[0].status = .accepted
        current.rounds[0].report = "已刪除 old.css" + String(repeating: "文", count: 4_000)
        current.rounds[0].retainedFilesNote = note
        current.rounds[1].status = .accepted
        current.rounds[1].report = "頁面完成"
        flow.plan = current
        flow.planRequests = ["加 footer"]
        return ProjectPlanPrompt(flow, discussion: "", names: [:], ownerName: "小明")
    }

    func testPlanRevisionUsesActualRetentionInsteadOfClaimedDeletion() throws {
        let note = "實際結果以此為準。已保留 1 個檔案，未刪除。\n- \"old.css\" (硬連結)"
        let prompt = try revisingAfterKeepingFiles(note).request(limit: 20_000)
        XCTAssertTrue(prompt.contains(note))
        XCTAssertFalse(prompt.contains("已刪除 old.css"))
        XCTAssertFalse(prompt.contains("已寫進專案"))
        XCTAssertTrue(prompt.contains("潤飾：頁面完成"))
        XCTAssertTrue(prompt.contains("加 footer"))
    }

    func testLongRetentionListInPlanRevisionKeepsWholeRowsAndSignalsOmissions() throws {
        let rows = (1...400).map { "- \"🎨/long file \($0).css\" (hard links)" }
        let note = (["Kept 400 files."] + rows).joined(separator: "\n")
        let request = try revisingAfterKeepingFiles(note)
        let text = try request.request(limit: 20_000)
        let start = try XCTUnwrap(text.range(of: "Kept 400 files.")?.lowerBound)
        let end = try XCTUnwrap(text.range(of: "\n- 潤飾：")?.lowerBound)
        let excerpt = String(text[start..<end])
        XCTAssertLessThanOrEqual(excerpt.count, 600)
        let lines = excerpt.components(separatedBy: "\n")
        XCTAssertEqual(lines.last, "…")
        XCTAssertTrue(lines.contains(rows[0]))
        XCTAssertEqual(Array(lines.dropFirst().dropLast()), Array(rows.prefix(max(0, lines.count - 2))))
        let minimum = try request.preview(limit: 0)
        XCTAssertTrue(minimum.contains("草稿") && minimum.contains("保留"))
        XCTAssertTrue(minimum.contains("加 footer"))
        XCTAssertThrowsError(try request.request(limit: minimum.count - 1))
        let tight = try request.request(limit: minimum.count + 59)
        XCTAssertLessThanOrEqual(tight.count, minimum.count + 59)
        XCTAssertTrue(tight.contains("Kept 400 files."))
        XCTAssertFalse(tight.contains("已刪除 old.css"))
        let excerptStart = try XCTUnwrap(tight.range(of: "Kept 400 files.")?.lowerBound)
        let excerptEnd = try XCTUnwrap(tight.range(of: "\n- 潤飾：")?.lowerBound)
        let limited = tight[excerptStart..<excerptEnd].components(separatedBy: "\n")
        XCTAssertEqual(limited.last, "…")
        XCTAssertEqual(Array(limited.dropFirst().dropLast()), Array(rows.prefix(max(0, limited.count - 2))))
    }

    func testAcceptedFilesStayInTheCardAndWithinTheSummaryBudget() throws {
        var round = FlowRound(key: "r", title: "Review", goal: "g")
        round.report = String(repeating: "🧋", count: 4_000)
        let legacy = try JSONEncoder().encode(round)
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("retainedFilesNote"))
        XCTAssertEqual(try JSONDecoder().decode(FlowRound.self, from: legacy).summaryContext, String(round.report.prefix(3_000)))
        let rows = (1...400).map { "- \"folder/\($0).txt\" (hard links)" }
        round.retainedFilesNote = (["Kept 400 files."] + rows).joined(separator: "\n")
        let saved = try JSONDecoder().decode(FlowRound.self, from: JSONEncoder().encode(round))
        let card = ProjectFlowEngine.acceptanceCard(saved, accepted: true)
        XCTAssertTrue(card.contains(rows[399]))
        XCTAssertEqual(saved.summaryContext.count, 3_000)
        XCTAssertTrue(saved.summaryContext.contains("Kept 400 files."))
        XCTAssertTrue(saved.summaryContext.contains(rows[0]))
        XCTAssertTrue(saved.summaryContext.hasSuffix("\n…"))
        let last = saved.summaryContext.split(separator: "\n").dropLast().last
        XCTAssertTrue(rows.contains(String(try XCTUnwrap(last))))
    }

    func testParsesPlanAndDropsEmptyRoundsAndUnknownDependencies() throws {
        let parsed = try ProjectFlowEngine.parsePlan(plan, members: both)
        XCTAssertEqual(parsed.rounds.map(\.key), ["r1", "r2"])
        XCTAssertEqual(parsed.tasks.map(\.member), [.codex, .claude, .claude])
        XCTAssertEqual(parsed.tasks[1].dependencies, ["t1"], "t9 does not exist earlier")
        XCTAssertEqual(parsed.acceptance, ["打開能看到開場白"])
    }

    func testRejectsAbsentMembersAndUnreadablePlans() {
        XCTAssertThrowsError(try ProjectFlowEngine.parsePlan(plan, members: [.claude])) { error in
            XCTAssertEqual(error as? FlowPlanError, .unknownMember("codex"))
        }
        XCTAssertThrowsError(try ProjectFlowEngine.parsePlan("好的，我來規劃", members: both))
    }

    func testDependenciesGateTheNextTask() throws {
        var parsed = try ProjectFlowEngine.parsePlan(plan, members: both)
        let first = parsed.rounds[0]
        func ready(_ active: Set<UUID> = []) -> [String] {
            ProjectFlowEngine.readyTasks(in: first, plan: parsed, active: active, maxParallel: 3).map(\.key)
        }
        XCTAssertEqual(ready(), ["t1"], "t2 depends on t1")
        parsed.tasks[0].status = .running
        XCTAssertEqual(ready([parsed.tasks[0].id]), [], "t2 waits for t1")
        parsed.tasks[0].status = .done
        XCTAssertEqual(ready(), ["t2"])
    }

    func testOnlyAnExplicitReviewVerdictCanPass() {
        for reply in ["不通過", "未通過", "沒有通過", "通過", "verdict: changes", "verdict: pass",
                      "not verdict: pass", "verdict: passed", "", "{}", #"{"summary":"通過"}"#,
                      #"{"verdict":true}"#, #"{"verdict":"unknown"}"#,
                      #"不通過，例如 {"verdict":"pass"}"#, #"[{"verdict":"pass"}]"#,
                      #"{"verdict":"pass"} 不通過"#, #"{"verdict":"pass","summary":"通過""#] {
            let review = ProjectFlowEngine.parseReview(reply)
            XCTAssertFalse(review.pass, reply)
            XCTAssertEqual(review.verdict, .unreadable, reply)
            XCTAssertEqual(review.summary, reply)
        }
        for reply in [#"{"verdict":"pass"}"#, " \n{\"verdict\":\"PASS\"}\n ",
                      "```json\n{\"verdict\":\"pass\"}\n```", "```\r\n{\"verdict\":\"pass\"}\r\n```"] {
            XCTAssertTrue(ProjectFlowEngine.parseReview(reply).pass, reply)
        }
        for reply in [#"{"verdict":"changes"}"#, #"{"verdict":"fail"}"#] {
            XCTAssertEqual(ProjectFlowEngine.parseReview(reply).verdict, .changes)
        }
    }

    func testReviewRepairsUnescapedQuotesInSummaryAndFinding() throws {
        let reply = #"{"verdict":"changes","summary":"請檢查 "Hello" 字樣","findings":[{"location":"index.html","request":"把 "Hello" 改成 "Hi"。"}]}"#
        let review = ProjectFlowEngine.parseReview(reply)
        XCTAssertEqual(review.verdict, .changes)
        XCTAssertEqual(review.summary, #"請檢查 "Hello" 字樣"#)
        let finding = try XCTUnwrap(review.findings.first)
        XCTAssertEqual(finding.location, "index.html")
        XCTAssertEqual(finding.request, #"把 "Hello" 改成 "Hi"。"#)
    }

    func testReviewRepairsLiteralLineBreaksButKeepsValidEscapes() {
        for separator in ["\n", "\r", "\r\n"] {
            let summary = "line one\(separator)line two"
            let review = ProjectFlowEngine.parseReview("{\"verdict\":\"pass\",\"summary\":\"\(summary)\"}")
            XCTAssertEqual(review.verdict, .pass)
            XCTAssertEqual(review.summary, summary)
        }
        let escaped = ProjectFlowEngine.parseReview(#"{"verdict":"pass","summary":"One\n\"Two\"\\three"}"#)
        XCTAssertTrue(escaped.pass)
        XCTAssertEqual(escaped.summary, "One\n\"Two\"\\three")
    }

    func testReviewAllowsWhitespaceOnFenceWithoutAcceptingSurroundingText() {
        let json = #"{"verdict":"pass","summary":"use "Hello" here"}"#
        for opening in ["```json ", "```JSON\t", "```  "] {
            let review = ProjectFlowEngine.parseReview("\(opening)\n\(json)\n```\n")
            XCTAssertTrue(review.pass)
            XCTAssertEqual(review.summary, #"use "Hello" here"#)
        }
        XCTAssertTrue(ProjectFlowEngine.parseReview("```json \n{\"verdict\":\"pass\"}\n```").pass)
        for text in ["說明\n```json\n\(json)\n```", "\(json) 以上。", "```json\n\(json)\n```\n不通過",
                     "```json 不通過\n\(json)\n```", "```json\n\(json)", "[\(json)]", "\(json)\n\(json)",
                     #"{"verdict":"pass 不通過","summary":"有 "引號" 錯誤"}"#] {
            XCTAssertEqual(ProjectFlowEngine.parseReview(text).verdict, .unreadable, text)
        }
    }

    func testReviewerIsAnotherMemberAndVerdictsParse() {
        let task = FlowTask(key: "t", roundKey: "r", title: "x", member: .claude, goal: "")
        XCTAssertEqual(ProjectFlowEngine.reviewer(for: task, lead: .claude, members: both), .codex)
        XCTAssertEqual(ProjectFlowEngine.reviewer(for: task, lead: .codex, members: both), .codex)
        let changes = ProjectFlowEngine.parseReview(#"{"verdict":"changes","findings":[{"severity":"blocking","location":"index.html","request":"補標題"}]}"#)
        XCTAssertFalse(changes.pass)
        XCTAssertTrue(changes.text.contains("補標題"))
        XCTAssertTrue(ProjectFlowEngine.parseReview(#"{"verdict":"pass","summary":"ok"}"#).pass)
    }
}

final class ProjectWorkspaceTests: XCTestCase {
    func testTaskEditsReachTheProjectOnlyThroughMergeAndAcceptance() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("airoom-flow-\(UUID())")
        defer { try? fm.removeItem(at: base) }
        let project = base.appendingPathComponent("project")
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("v1".utf8).write(to: project.appendingPathComponent("a.txt"))
        let space = try ProjectWorkspace(root: base.appendingPathComponent("store"), flowID: UUID())
        let round = UUID(), task = UUID()
        _ = try space.roundFolder(round, original: project.path)
        let taskFolder = try space.taskFolder(task, round: round)
        try Data("v2".utf8).write(to: taskFolder.appendingPathComponent("a.txt"))
        try Data("new".utf8).write(to: taskFolder.appendingPathComponent("b.txt"))
        XCTAssertEqual(space.taskChanges(task).map(\.path), ["a.txt", "b.txt"])
        XCTAssertEqual(try space.roundChanges(round), [], "nothing merged yet")
        try space.mergeTask(task, round: round)
        XCTAssertEqual(try space.roundChanges(round).count, 2)
        XCTAssertEqual(String(decoding: try Data(contentsOf: project.appendingPathComponent("a.txt")), as: UTF8.self), "v1")
        try space.acceptRound(round, original: project.path)
        XCTAssertEqual(String(decoding: try Data(contentsOf: project.appendingPathComponent("a.txt")), as: UTF8.self), "v2")
        XCTAssertTrue(fm.fileExists(atPath: project.appendingPathComponent("b.txt").path))
    }

    func testReadFilesModeGivesClaudeReadToolsOnly() {
        let args = CommandPlan.arguments(for: .claude, access: .readFiles)
        XCTAssertEqual(args[args.firstIndex(of: "--tools")! + 1], "Read,Glob,Grep")
        XCTAssertFalse(args.contains("acceptEdits"))
        XCTAssertTrue(CommandPlan.arguments(for: .codex, access: .readFiles).contains("read-only"))
    }

    func testAttentionAsksForPlanAndAcceptance() throws {
        var flow = ProjectFlow(title: "網站", folder: "/tmp", members: [.claude, .codex])
        flow.plan = try ProjectFlowEngine.parsePlan(#"{"rounds":[{"key":"r1","title":"一","goal":"g"}],"tasks":[{"key":"t1","round":"r1","title":"x","member":"claude","goal":"g"}]}"#, members: flow.members)
        flow.step = .plan
        var state = SavedState(); state.projectFlows = [flow]
        XCTAssertEqual(AttentionBuilder.items(state: state, cli: [:]).first?.kind, .decision)
        state.projectFlows[0].step = .acceptance
        state.projectFlows[0].plan!.rounds[0].status = .awaitingAcceptance
        let item = try XCTUnwrap(AttentionBuilder.items(state: state, cli: [:]).first)
        XCTAssertEqual(item.kind, .acceptance)
        XCTAssertEqual(item.target, .project(flow.id))
    }

    func testAttentionNamesTheMemberWhoseQuotaRanOut() throws {
        let added = MemberID(rawValue: "m-3fa2b1")
        var state = SavedState()
        state.addMember(MemberCard(agent: added, executor: .codex, name: "小茶"))
        for (member, name) in [(added, "小茶"), (.codex, "Codex")] {
            var flow = ProjectFlow(title: "網站", folder: "/tmp", members: [.claude, member])
            flow.step = .executing
            flow.quotaWaits = [FlowQuotaWait(agent: member, stage: "Build", message: "Usage limit")]
            state.projectFlows = [flow]
            XCTAssertEqual(AttentionBuilder.items(state: state, cli: [:]).map(\.reason), [.quotaExhausted(project: "網站", member: name)])
            state.projectFlows[0].quotaWaits[0].ready = true
            XCTAssertEqual(AttentionBuilder.items(state: state, cli: [:]).map(\.reason), [.quotaRecovered(project: "網站", member: name)])
        }
    }
}

final class PlanRevisionTests: XCTestCase {
    func testRevisionPromptMarksAcceptedRoundsAsDone() throws {
        var flow = ProjectFlow(title: "網站", folder: "/tmp", members: [.claude, .codex])
        flow.lead = .claude
        var plan = try ProjectFlowEngine.parsePlan(#"{"rounds":[{"key":"r1","title":"建立頁面","goal":"g"},{"key":"r2","title":"加樣式","goal":"g"}],"tasks":[{"key":"t1","round":"r1","title":"寫頁面","member":"codex","goal":"g"},{"key":"t2","round":"r2","title":"寫CSS","member":"claude","goal":"g"}]}"#, members: flow.members)
        plan.rounds[0].status = .accepted
        plan.rounds[0].report = "page.html 已完成"
        flow.plan = plan
        flow.planRequests = ["加 footer"]
        let prompt = ProjectFlowEngine.planPrompt(flow, discussion: "", names: [:], ownerName: "小明")
        XCTAssertTrue(prompt.contains("已完成並通過驗收的輪次（已寫進專案，不要再規劃、不要重複列出）"))
        XCTAssertTrue(prompt.contains("建立頁面：page.html 已完成"))
        XCTAssertFalse(prompt.contains("\"寫頁面\""), "the accepted round's tasks are not offered for re-planning")
        XCTAssertTrue(prompt.contains("寫CSS"))
    }
}
