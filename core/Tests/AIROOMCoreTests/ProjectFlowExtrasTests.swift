import XCTest
@testable import AIROOMCore

final class ProjectFlowExtrasTests: XCTestCase {
    private func round(_ tasks: [FlowTask]) -> (FlowRound, FlowPlan) {
        let round = FlowRound(key: "r1", title: "第一輪", goal: "")
        return (round, FlowPlan(objective: "", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: tasks))
    }

    private func fixSection(_ task: FlowTask) -> String {
        ProjectFlowEngine.fixSection(task, rulings: FlowRulingsInForce(task), ownerName: "小明")
    }

    func testPlanFilesAreReadAndCleaned() throws {
        let text = #"""
        {"rounds":[{"key":"r1","title":"a","goal":"b"}],
         "tasks":[{"key":"t1","round":"r1","title":"頁面","member":"codex","goal":"g","files":["./src/app/","/index.html","src/app"]}]}
        """#
        let plan = try ProjectFlowEngine.parsePlan(text, members: [.claude, .codex])
        XCTAssertEqual(plan.tasks[0].files, ["src/app", "index.html"])
        XCTAssertEqual(ProjectFlowEngine.normalizedPaths(["", "./"]), ["."])
    }

    func testOverlapTreatsUnknownAndParentFoldersAsShared() {
        XCTAssertFalse(ProjectFlowEngine.filesOverlap(["src/a.swift"], ["src/b.swift"]))
        XCTAssertFalse(ProjectFlowEngine.filesOverlap(["src/app"], ["src/apple.swift"]), "a shared name prefix is not a parent folder")
        XCTAssertTrue(ProjectFlowEngine.filesOverlap(["src"], ["src/b.swift"]))
        XCTAssertTrue(ProjectFlowEngine.filesOverlap(["index.html"], ["index.html"]))
        XCTAssertTrue(ProjectFlowEngine.filesOverlap(["."], ["x"]))
        XCTAssertTrue(ProjectFlowEngine.filesOverlap([], ["x"]), "an unknown file list never runs alongside")
    }

    func testReadyTasksRunSideBySideOnlyWhenSafe() {
        var a = FlowTask(key: "t1", roundKey: "r1", title: "A", member: .claude, goal: "", files: ["a.txt"])
        let b = FlowTask(key: "t2", roundKey: "r1", title: "B", member: .codex, goal: "", files: ["b.txt"])
        let c = FlowTask(key: "t3", roundKey: "r1", title: "C", member: .codex, goal: "", files: ["c.txt"])
        let d = FlowTask(key: "t4", roundKey: "r1", title: "D", member: .claude, goal: "", dependencies: ["t1"], files: ["d.txt"])
        var (r, plan) = round([a, b, c, d])
        XCTAssertEqual(ProjectFlowEngine.readyTasks(in: r, plan: plan, active: [], maxParallel: 2).map(\.key), ["t1", "t2"],
                       "one task per member; t4 waits for t1")
        XCTAssertEqual(ProjectFlowEngine.readyTasks(in: r, plan: plan, active: [], maxParallel: 1).map(\.key), ["t1"])
        XCTAssertEqual(ProjectFlowEngine.readyTasks(in: r, plan: plan, active: [], maxParallel: 2, unavailable: [.codex]).map(\.key), ["t1"],
                       "a member out of quota gets nothing new")
        XCTAssertEqual(ProjectFlowEngine.readyTasks(in: r, plan: plan, active: [a.id], maxParallel: 2).map(\.key), ["t2"])

        a.files = []
        (r, plan) = round([a, b, c, d])
        XCTAssertEqual(ProjectFlowEngine.readyTasks(in: r, plan: plan, active: [], maxParallel: 3).map(\.key), ["t1"],
                       "a task without a file list runs alone")
        plan.tasks[0].status = .done
        plan.tasks[1].status = .disputed
        XCTAssertEqual(ProjectFlowEngine.readyTasks(in: r, plan: plan, active: [], maxParallel: 3).map(\.key), ["t3", "t4"],
                       "a disputed task waits for its ruling; others go on")

        plan.tasks[1].status = .reviewing
        plan.tasks[1].reviewer = .claude
        XCTAssertEqual(ProjectFlowEngine.readyTasks(in: r, plan: plan, active: [], maxParallel: 3, unavailable: [.claude]).map(\.key), ["t3"],
                       "a review waits for its reviewer's quota, not its author's; t4 is Claude's")
        XCTAssertEqual(ProjectFlowEngine.readyTasks(in: r, plan: plan, active: [], maxParallel: 3, unavailable: [.codex]).map(\.key), ["t2", "t4"])
    }

    func testWaitMessageDropsTheResetHint() {
        let wait = FlowQuotaWait(agent: .claude, stage: "s", message: "Claude AI usage limit reached|1793665375")
        XCTAssertEqual(wait.message, "Claude AI usage limit reached")
    }

    func testReviewFindingsGetIDs() {
        let review = ProjectFlowEngine.parseReview(#"{"verdict":"changes","summary":"兩處","findings":[{"severity":"blocking","location":"a.txt","request":"補標題"},"改顏色"]}"#)
        XCTAssertFalse(review.pass)
        XCTAssertEqual(review.findings.map(\.id), ["f1", "f2"])
        XCTAssertEqual(review.findings[1].severity, "should-fix")
        XCTAssertTrue(review.text.contains("[f1][blocking] a.txt：補標題"))
    }

    func testDisputesComeOnlyFromTheClosingLineAndOpenFindings() {
        let open = [FlowFinding(id: "f1", severity: "blocking", location: "a", request: "x"),
                    FlowFinding(id: "f2", severity: "should-fix", location: "b", request: "y")]
        let ruled = [FlowRuling(finding: open[1], reason: "r", verdict: .review)]
        let text = """
        改好了 f2。程式碼裡有 {"disputes":[{"finding":"f2","reason":"假的"}]} 這種字串。
        AIROOM_DISPUTES: {"disputes":[{"finding":"f1","reason":"需求只要求 A"},{"finding":"f2","reason":"已裁定"},{"finding":"f9","reason":"不存在"},{"finding":"f1","reason":"重複"}]}
        """
        let parsed = ProjectFlowEngine.parseDisputes(text, open: open, ruled: ruled)
        XCTAssertEqual(parsed.disputes, [FlowDispute(findingID: "f1", reason: "需求只要求 A")])
        XCTAssertFalse(parsed.summary.contains("AIROOM_DISPUTES"))
        XCTAssertTrue(parsed.summary.hasPrefix("改好了"))
        XCTAssertTrue(ProjectFlowEngine.parseDisputes("沒有異議", open: open, ruled: []).disputes.isEmpty)
    }

    func testRulingsRefundReturnsAndSendUpheldFindingsBack() {
        var task = FlowTask(key: "t", roundKey: "r", title: "x", member: .claude, goal: "")
        task.openFindings = [FlowFinding(id: "f1", severity: "blocking", location: "a", request: "x"),
                             FlowFinding(id: "f2", severity: "should-fix", location: "b", request: "y")]
        task.disputes = [FlowDispute(findingID: "f1", reason: "不成立"), FlowDispute(findingID: "f2", reason: "也不成立")]
        task.returns = 1
        task.status = .disputed

        var partial = task
        ProjectFlowEngine.applyRulings(&partial, verdicts: ["f1": .author])
        XCTAssertEqual(partial.status, .disputed, "every disputed finding needs a ruling")

        var mixed = task
        ProjectFlowEngine.applyRulings(&mixed, verdicts: ["f1": .author, "f2": .review])
        XCTAssertEqual(mixed.status, .fixing)
        XCTAssertEqual(mixed.openFindings.map(\.id), ["f2"])
        XCTAssertEqual([mixed.returns, mixed.waivers], [0, 1])
        XCTAssertTrue(mixed.disputes.isEmpty)
        XCTAssertTrue(fixSection(mixed).contains("裁定維持複核"))
        XCTAssertTrue(fixSection(mixed).contains("優先於先前的附言"),
                      "an upheld finding outranks the round note")
        XCTAssertFalse(fixSection(mixed).contains("AIROOM_DISPUTES"), "a ruled finding can't be disputed again")

        var cleared = task
        cleared.waivers = ProjectFlowEngine.maxWaivers
        ProjectFlowEngine.applyRulings(&cleared, verdicts: ["f1": .author, "f2": .author])
        XCTAssertEqual(cleared.status, .reviewing)
        XCTAssertEqual(cleared.returns, 1, "no refund past the limit")
        let review = ProjectFlowEngine.taskReviewPrompt(cleared, reviewer: .codex, names: [:], ownerName: "小明")
        XCTAssertTrue(review.contains("已裁定支持作者，不要再提") && review.contains("a：x"))
        var noted = FlowRound(key: "r", title: "r", goal: "")
        noted.startNote = "只改 a.txt"
        noted.userOpinion = "結尾要換行"
        let withNotes = ProjectFlowEngine.taskReviewPrompt(cleared, reviewer: .codex, names: [:], ownerName: "小明", round: noted)
        XCTAssertTrue(withNotes.contains("附言：只改 a.txt") && withNotes.contains("意見：結尾要換行"), "the reviewer checks the owner's notes too")
    }

    /// Every review numbers its findings from f1, so a ruling is about the finding it holds and not about the number.
    func testARulingSaysNothingAboutALaterFindingWithTheSameNumber() throws {
        let earlier = FlowFinding(id: "f1", severity: "should-fix", location: "a", request: "加標題")
        let later = FlowFinding(id: "f1", severity: "should-fix", location: "b", request: "改成藍色")
        let reply = #"沒有改。\nAIROOM_DISPUTES: {"disputes":[{"finding":"f1","reason":"設計稿是橘色"}]}"#.replacingOccurrences(of: "\\n", with: "\n")
        for verdict in [FlowVerdict.author, .review] {
            var saved = FlowTask(key: "t", roundKey: "r", title: "x", member: .claude, goal: "")
            saved.rulings = [FlowRuling(finding: earlier, reason: "r", verdict: verdict, note: "舊的理由")]
            saved.openFindings = [later]
            // Projects saved before this was told apart look the same.
            let task = try JSONDecoder().decode(FlowTask.self, from: JSONEncoder().encode(saved))
            let section = fixSection(task)
            XCTAssertTrue(section.contains("- [f1][should-fix] b：改成藍色") && section.contains("AIROOM_DISPUTES"), "\(verdict)")
            XCTAssertFalse(section.contains("已裁定維持複核") || section.contains("舊的理由"), "\(verdict)")
            XCTAssertEqual(ProjectFlowEngine.parseDisputes(reply, open: task.openFindings, ruled: task.rulings).disputes,
                           [FlowDispute(findingID: "f1", reason: "設計稿是橘色")], "\(verdict)")
        }
    }

    /// The last ruling on a finding is the one for the author, the reviewer and new disputes alike. The next review may
    /// give the same finding another number or weight.
    func testTheLastRulingOnAFindingCountsForEveryone() {
        let first = FlowFinding(id: "f1", severity: "should-fix", location: "a", request: "加標題")
        let again = [first, FlowFinding(id: "f2", severity: "should-fix", location: "a", request: "加標題"),
                     FlowFinding(id: "f1", severity: "blocking", location: "a", request: "加標題")]
        for finding in again {
            for verdicts in [[FlowVerdict.review], [.author], [.author, .review], [.review, .author], [.author, .review, .author]] {
                var task = FlowTask(key: "t", roundKey: "r", title: "x", member: .claude, goal: "")
                // Ruled on by turns under the first number and the later one, and open under either.
                task.rulings = verdicts.enumerated().map {
                    FlowRuling(finding: $0.offset.isMultiple(of: 2) ? first : finding, reason: "r", verdict: $0.element, note: "理由 \($0.offset)")
                }
                for open in [first, finding] {
                    task.openFindings = [open]
                    let upheld = verdicts.last == .review, name = "\(finding) \(verdicts) \(open.id)"
                    let reply = #"AIROOM_DISPUTES: {"disputes":[{"finding":"\#(open.id)","reason":"設計稿沒有"}]}"#
                    let section = fixSection(task)
                    XCTAssertEqual(section.contains("已裁定維持複核"), upheld, name)
                    XCTAssertEqual(section.contains("（裁定理由：理由 \(verdicts.count - 1)）"), upheld, name)
                    XCTAssertEqual(section.contains("AIROOM_DISPUTES"), !upheld, name)
                    XCTAssertEqual(ProjectFlowEngine.parseDisputes(reply, open: [open], ruled: task.rulings).disputes.isEmpty, upheld, name)
                    let review = ProjectFlowEngine.taskReviewPrompt(task, reviewer: .codex, names: [:])
                    XCTAssertEqual(review.components(separatedBy: "a：加標題").count - 1, upheld ? 0 : 1, name)
                }
            }
        }
    }

    private func review(_ findings: [(location: String, request: String, severity: String)]) throws -> [FlowFinding] {
        let items = findings.map { ["location": $0.location, "request": $0.request, "severity": $0.severity] }
        let data = try JSONSerialization.data(withJSONObject: ["verdict": "changes", "findings": items])
        return ProjectFlowEngine.parseReview(String(decoding: data, as: UTF8.self)).findings
    }

    /// Only the beginning of a very long finding is kept. What was decided about it says nothing about one that goes on
    /// differently.
    func testFindingsThatDifferInAPartThatIsNotKeptAreDifferent() throws {
        let long = String(repeating: "字", count: 1_600), path = String(repeating: "dir/", count: 80)
        let pairs = [(("a", long + "甲"), ("a", long + "乙")), ((path + "甲", "改"), (path + "乙", "改"))]
        for (first, second) in pairs {
            let ruled = try XCTUnwrap(review([(first.0, first.1, "blocking")]).first)
            let later = try review([("b", "別的", "blocking"), (second.0, second.1, "blocking"), (first.0, first.1, "should-fix")])
            XCTAssertEqual([ruled.location, ruled.request], [later[1].location, later[1].request])
            for verdict in [FlowVerdict.review, .author] {
                var saved = FlowTask(key: "t", roundKey: "r", title: "x", member: .claude, goal: "")
                saved.rulings = [FlowRuling(finding: ruled, reason: "r", verdict: verdict)]
                saved.openFindings = later
                let task = try JSONDecoder().decode(FlowTask.self, from: JSONEncoder().encode(saved))
                let inForce = FlowRulingsInForce(task)
                XCTAssertEqual(Array(inForce.upheld.keys), verdict == .review ? ["f3"] : [])
                XCTAssertTrue(inForce.settled.isEmpty, "f2 reads the same and is still open")
                let reply = #"AIROOM_DISPUTES: {"disputes":[{"finding":"f2","reason":"r"}]}"#
                XCTAssertEqual(ProjectFlowEngine.parseDisputes(reply, open: task.openFindings, ruled: task.rulings).disputes.map(\.findingID), ["f2"])
            }
        }
    }

    /// Findings that fit are saved as before, and what older versions saved can still be read.
    func testOnlyAnOverlongFindingGetsADigest() throws {
        func json(_ finding: FlowFinding) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(finding)) as? [String: Any])
        }
        let fits = FlowFinding(id: "f1", severity: "blocking", location: String(repeating: "a", count: 300), request: String(repeating: "字", count: 1_500))
        XCTAssertEqual(try json(fits).keys.sorted(), ["id", "location", "request", "severity"])
        let long = FlowFinding(id: "f1", severity: "blocking", location: fits.location, request: fits.request + "字")
        var older = try json(long)
        XCTAssertNotNil(older.removeValue(forKey: "digest"))
        let restored = try JSONDecoder().decode(FlowFinding.self, from: JSONSerialization.data(withJSONObject: older))
        XCTAssertEqual(restored, fits)
        XCTAssertFalse(restored.isSameMatter(as: long), "nobody knows how the older one went on, so the author may dispute it")
    }

    /// Listed twice in one review it is one finding, which can only be decided one way.
    func testAFindingListedTwiceIsOneFinding() throws {
        let long = String(repeating: "字", count: 1_600)
        let findings = try review([("a", "x", "optional"), ("b", "y", "blocking"), ("a", "x", "blocking"), ("b", "y", "should-fix"),
                                   ("a", long + "甲", "blocking"), ("a", long + "乙", "blocking"), ("a", "z", "blocking")])
        XCTAssertEqual(findings.map(\.id), ["f1", "f2", "f3", "f4", "f5"])
        XCTAssertEqual(findings.map { "\($0.location)\($0.request.prefix(1))" }, ["ax", "by", "a字", "a字", "az"])
        XCTAssertEqual(findings.map(\.severity), Array(repeating: "blocking", count: 5), "the heavier weight counts")
        let texts = ProjectFlowEngine.parseReview(#"{"verdict":"changes","findings":["甲","乙","甲"]}"#).findings
        XCTAssertEqual(texts.map(\.line), ["[f1][should-fix] 甲", "[f2][should-fix] 乙"])
    }

    /// Older versions kept both, and a project can be waiting for rulings on them. The order in which the author named
    /// them does not decide.
    func testOppositeRulingsOnASavedDuplicateMeanItIsFixed() {
        let twins = ["f1", "f2"].map { FlowFinding(id: $0, severity: "blocking", location: "a", request: "加標題") }
        for order in [["f1", "f2"], ["f2", "f1"]] {
            for verdicts in [["f1": FlowVerdict.review, "f2": .author], ["f1": .author, "f2": .review], ["f1": .review, "f2": .review], ["f1": .author, "f2": .author]] {
                var task = FlowTask(key: "t", roundKey: "r", title: "x", member: .claude, goal: "")
                task.status = .disputed; task.returns = 1
                task.openFindings = twins
                task.disputes = order.map { FlowDispute(findingID: $0, reason: "理由 \($0)") }
                ProjectFlowEngine.applyRulings(&task, verdicts: verdicts, notes: ["f1": "一", "f2": "二"])
                let name = "\(order) \(verdicts)", fixed = verdicts.values.contains(.review)
                XCTAssertEqual(task.rulings.count, 2, name)
                XCTAssertTrue(task.rulings.allSatisfy { $0.verdict == verdicts[$0.finding.id] && $0.reason == "理由 \($0.finding.id)" }, name)
                XCTAssertEqual(task.status, fixed ? .fixing : .reviewing, name)
                XCTAssertEqual([task.returns, task.waivers], fixed ? [1, 0] : [0, 1], name)
                XCTAssertEqual(fixSection(task).contains("已裁定維持複核"), fixed, name)
                XCTAssertFalse(fixSection(task).contains("AIROOM_DISPUTES"), name)
                XCTAssertEqual(ProjectFlowEngine.taskReviewPrompt(task, reviewer: .codex, names: [:]).contains("加標題"), !fixed, name)
            }
        }
    }

    /// A return is given back when at least one finding went to the author in the end.
    func testAReturnIsGivenBackOnlyForAFindingTheAuthorWon() {
        let long = String(repeating: "字", count: 1_500)
        func rule(_ findings: [(request: String, verdict: FlowVerdict)]) -> [Int] {
            var task = FlowTask(key: "t", roundKey: "r", title: "x", member: .claude, goal: "")
            task.status = .disputed; task.returns = 2
            // An earlier win was given back then.
            task.rulings = [FlowRuling(finding: FlowFinding(id: "f1", severity: "blocking", location: "a", request: "早先"), reason: "r", verdict: .author)]
            task.openFindings = findings.enumerated().map { FlowFinding(id: "f\($0 + 1)", severity: "blocking", location: "a", request: $1.request) }
            task.disputes = task.openFindings.map { FlowDispute(findingID: $0.id, reason: "r") }
            ProjectFlowEngine.applyRulings(&task, verdicts: Dictionary(uniqueKeysWithValues: findings.enumerated().map { ("f\($0 + 1)", $1.verdict) }))
            return [task.returns, task.waivers]
        }
        XCTAssertEqual(rule([("x", .review)]), [2, 0])
        XCTAssertEqual(rule([("x", .review), ("y", .author)]), [1, 1], "two different findings")
        XCTAssertEqual(rule([("x", .author), ("x", .review)]), [2, 0], "one finding, decided both ways")
        XCTAssertEqual(rule([("x", .author), ("x", .review), ("y", .author)]), [1, 1])
        XCTAssertEqual(rule([(long + "甲", .author), (long + "乙", .review)]), [1, 1], "they only read the same")
    }

    /// Cut short, two findings can read the same. Then the reviewer must not be told to leave out the one that still counts.
    func testAShortenedSettledFindingDoesNotCoverAnotherOne() {
        let start = String(repeating: "同", count: 500)
        let findings = ["甲", "乙", "丙"].map { FlowFinding(id: "f1", severity: "should-fix", location: "a", request: start + $0) }
        let other = FlowFinding(id: "f2", severity: "should-fix", location: "b", request: start)
        func settled(open: [FlowFinding], _ rulings: [(FlowFinding, FlowVerdict)], length: Int) -> [String] {
            FlowRulingsInForce(open: open, rulings: rulings.map { FlowRuling(finding: $0.0, reason: "r", verdict: $0.1) })
                .abridged(to: length).settled.map(\.location)
        }
        let author = [(findings[0], FlowVerdict.author), (other, .author)]
        XCTAssertEqual(settled(open: [], author, length: 150), ["a", "b"])
        XCTAssertEqual(settled(open: [findings[1]], author, length: 150), ["b"], "still open")
        XCTAssertEqual(settled(open: [], author + [(findings[2], .review)], length: 150), ["b"], "decided for the review")
        XCTAssertEqual(settled(open: [findings[1]], author + [(findings[2], .review)], length: 800), ["a", "b"], "nothing was cut")
        XCTAssertEqual(settled(open: [findings[0]], author, length: 150), ["a", "b"], "the very same finding stays settled")
    }

    func testAnUpheldFindingComesWithItsOwnReason() {
        let findings = ["加標題", "改成藍色"].map { FlowFinding(id: "f1", severity: "should-fix", location: "a", request: $0) }
        var task = FlowTask(key: "t", roundKey: "r", title: "x", member: .claude, goal: "")
        task.rulings = [FlowRuling(finding: findings[0], reason: "r", verdict: .review, note: "標題是必要的"),
                        FlowRuling(finding: findings[1], reason: "r", verdict: .review, note: "設計稿是藍色")]
        task.openFindings = [findings[0]]
        XCTAssertTrue(fixSection(task).contains("a：加標題（裁定理由：標題是必要的）"))
    }

    func testTaskPromptsStayOnFileTools() {
        // AGY headless refuses `command` and then ends the turn with no reply (agy 1.5.1).
        let flow = ProjectFlow(title: "網站", folder: "/tmp", members: [.claude, .codex])
        let task = FlowTask(key: "t1", roundKey: "r", title: "A", member: .claude, goal: "", files: ["a.txt"])
        let prompt = ProjectFlowEngine.taskPrompt(task, flow: flow, round: FlowRound(key: "r", title: "r", goal: ""), names: [:], ownerName: "小明")
        XCTAssertTrue(prompt.contains("只用檔案工具") && prompt.contains("不要用終端機指令"))
        XCTAssertFalse(ProjectFlowEngine.taskReviewPrompt(task, reviewer: .codex, names: [:], ownerName: "小明").contains("不要用終端機指令"),
                       "review prompts stay as they were, like Windows")
    }

    func testQuotaSignals() {
        XCTAssertTrue(QuotaSignal.isQuotaFailure("Codex 額度已用完：You’ve hit your usage limit."))
        XCTAssertTrue(QuotaSignal.isQuotaFailure("Claude AI usage limit reached|1900000000"))
        XCTAssertTrue(QuotaSignal.isQuotaFailure("5-hour limit reached ∙ resets 3pm"))
        XCTAssertFalse(QuotaSignal.isQuotaFailure("Claude 執行失敗：error_during_execution"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(QuotaSignal.resetHint("usage limit reached|1800003600", now: now), Date(timeIntervalSince1970: 1_800_003_600))
        XCTAssertNil(QuotaSignal.resetHint("usage limit reached|1700000000", now: now), "a past time is ignored")

        let later = now.addingTimeInterval(3_600), latest = now.addingTimeInterval(7_200)
        let quota = AccountQuota(agent: .codex, checkedAt: now, windows: [
            QuotaWindow(id: "5h", label: "5 小時", usedPercent: 100, resetsAt: later),
            QuotaWindow(id: "week", label: "每週", usedPercent: 100, resetsAt: latest),
            QuotaWindow(id: "other", label: "x", usedPercent: 40, resetsAt: now.addingTimeInterval(99_999))])
        XCTAssertEqual(QuotaSignal.resetAt(quota, now: now), latest)
        XCTAssertTrue(QuotaSignal.blocks(quota, now: now))
        XCTAssertFalse(QuotaSignal.blocks(quota, now: now.addingTimeInterval(20 * 60)), "a stale sample blocks nothing")
        let resetSoon = AccountQuota(agent: .codex, checkedAt: now, windows: [QuotaWindow(id: "5h", label: "5 小時", usedPercent: 100, resetsAt: now.addingTimeInterval(300))])
        XCTAssertFalse(QuotaSignal.blocks(resetSoon, now: now.addingTimeInterval(301)), "a window past its reset no longer blocks")

        var wait = FlowQuotaWait(agent: .codex, stage: "執行任務", since: now, resetAt: later, message: "")
        XCTAssertFalse(QuotaSignal.recovered(wait, quota: quota, now: now.addingTimeInterval(60)))
        XCTAssertTrue(QuotaSignal.recovered(wait, quota: nil, now: later))
        wait.resetAt = nil
        let fresh = AccountQuota(agent: .codex, checkedAt: now.addingTimeInterval(120),
                                 windows: [QuotaWindow(id: "5h", label: "5 小時", usedPercent: 3, resetsAt: nil)])
        XCTAssertTrue(QuotaSignal.recovered(wait, quota: fresh, now: now.addingTimeInterval(180)))
    }

    func testOldFlowsDecodeWithDefaults() throws {
        var flow = ProjectFlow(title: "舊", folder: "/tmp", members: [.claude, .codex])
        flow.plan = FlowPlan(objective: "", scope: "", deliverables: [], acceptance: [], rounds: [FlowRound(key: "r1", title: "a", goal: "")],
                             tasks: [FlowTask(key: "t1", roundKey: "r1", title: "x", member: .claude, goal: "")])
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(flow)) as! [String: Any]
        json.removeValue(forKey: "maxParallel"); json.removeValue(forKey: "quotaWaits")
        var plan = json["plan"] as! [String: Any]
        var task = (plan["tasks"] as! [[String: Any]])[0]
        for key in ["files", "openFindings", "disputes", "rulings", "waivers", "failedAt"] { task.removeValue(forKey: key) }
        plan["tasks"] = [task]; json["plan"] = plan
        let decoded = try JSONDecoder().decode(ProjectFlow.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded.maxParallel, 2)
        XCTAssertTrue(decoded.quotaWaits.isEmpty)
        XCTAssertEqual(decoded.plan?.tasks.first?.files, [])
        XCTAssertEqual(decoded.plan?.tasks.first?.waivers, 0)
        XCTAssertEqual(try JSONDecoder().decode(ProjectFlow.self, from: JSONEncoder().encode(flow)), flow)
    }

    func testParallelCopiesMergeUnlessTheyTouchTheSameFile() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("airoom-parallel-\(UUID())")
        defer { try? fm.removeItem(at: base) }
        let project = base.appendingPathComponent("project")
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        for name in ["a.txt", "b.txt"] { try Data("v1".utf8).write(to: project.appendingPathComponent(name)) }
        let space = try ProjectWorkspace(root: base.appendingPathComponent("store"), flowID: UUID())
        let roundID = UUID()
        _ = try space.roundFolder(roundID, original: project.path)
        let (one, two, three) = (UUID(), UUID(), UUID())
        let first = try space.taskFolder(one, round: roundID)
        let second = try space.taskFolder(two, round: roundID)
        let third = try space.taskFolder(three, round: roundID)
        try Data("claude".utf8).write(to: first.appendingPathComponent("a.txt"))
        try Data("codex".utf8).write(to: second.appendingPathComponent("b.txt"))
        try Data("clash".utf8).write(to: third.appendingPathComponent("a.txt"))
        try space.mergeTask(one, round: roundID)
        try space.mergeTask(two, round: roundID)
        XCTAssertThrowsError(try space.mergeTask(three, round: roundID), "the same file changed under it")
        XCTAssertEqual(Set(try space.roundChanges(roundID).map(\.path)), ["a.txt", "b.txt"])
        XCTAssertNotNil(space.existingTaskFolder(three), "a conflicted copy stays for a look")
    }
}
