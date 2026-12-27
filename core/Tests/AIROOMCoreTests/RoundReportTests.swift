import Foundation
import XCTest
@testable import AIROOMCore

@MainActor
final class RoundReportTests: ProjectFlowBenchCase {
    func testOwnerInputsReachTheReportInAllFourCombinations() async throws {
        let b = try await atAcceptance()
        var round = try XCTUnwrap(b.flow.activeRound)
        let tasks = try XCTUnwrap(b.flow.plan?.tasks)
        for note in ["", "NOTE-X"] {
            for opinion in ["", "OPINION-Z"] {
                round.startNote = note
                round.userOpinion = opinion
                let prompt = ProjectFlowEngine.roundCheckPrompt(round, flow: b.flow, tasks: tasks, checker: .claude, names: [:], verify: true)
                XCTAssertEqual(prompt.contains("NOTE-X"), !note.isEmpty)
                XCTAssertEqual(prompt.contains("OPINION-Z"), !opinion.isEmpty)
                XCTAssertEqual(prompt.contains("逐條核對"), !note.isEmpty || !opinion.isEmpty)
                XCTAssertLessThanOrEqual(prompt.count, CLIRunOptions.promptLimit)
            }
        }
    }

    func testReportKeepsTheOwnerTextAndClosingInstructionsWhenSummariesAreLong() async throws {
        let b = try await atAcceptance()
        var r = try XCTUnwrap(b.flow.activeRound)
        r.startNote = String(repeating: "甲", count: 3_999) + "終"
        r.userOpinion = String(repeating: "乙", count: 3_999) + "點"
        let tasks = (0..<60).map { i -> FlowTask in
            var t = FlowTask(key: "t\(i)", roundKey: r.key, title: "TASK-\(i)",
                             member: i.isMultiple(of: 2) ? .codex : .claude, goal: "Check")
            t.status = i.isMultiple(of: 3) ? .done : .pending
            t.summary = String(repeating: "s", count: 1_200)
            if i < 16 { t.supplements = ["BEGIN-\(i)-" + String(repeating: "字", count: 1_970) + "-END-\(i)"] }
            if i == 59 { t.supplements = ["CHECK-LAST-TASK"] }
            return t
        }
        let prompt = RoundReportPrompt(r, flow: b.flow, tasks: tasks, checker: .claude,
                                       names: [.codex: "甲組", .claude: "乙組"], verify: false, persona: "")
        var offset = 0, batches: [String] = []
        while offset < prompt.count {
            let batch = try prompt.next(from: offset, limit: CLIRunOptions.promptLimit)
            guard batch.end > offset else { return XCTFail("No progress at supplement \(offset)") }
            offset = batch.end
            batches.append(batch.text)
            XCTAssertLessThanOrEqual(batch.text.count, CLIRunOptions.promptLimit)
            XCTAssertTrue(batch.text.contains(r.startNote) && batch.text.contains(r.userOpinion))
            XCTAssertTrue(batch.text.contains("直接輸出報告正文"))
            let lines = batch.text.split(separator: "\n").filter { $0.hasPrefix("- TASK-") }
            XCTAssertEqual(lines.count, tasks.count)
            for (i, line) in lines.enumerated() {
                let name = i.isMultiple(of: 2) ? "甲組" : "乙組"
                let status = i.isMultiple(of: 3) ? "完成" : "未完成"
                XCTAssertTrue(line.hasPrefix("- TASK-\(i)（\(name)，\(status)）："), "Task \(i) in batch \(batches.count)")
            }
        }
        XCTAssertGreaterThan(batches.count, 1)
        XCTAssertEqual(offset, 17)
        for item in tasks.flatMap(\.supplements) {
            XCTAssertEqual(batches.reduce(0) { $0 + $1.components(separatedBy: item).count - 1 }, 1)
        }
    }

    func testSummaryBudgetSharesSpareCharactersAndNeverDropsRequiredHeadings() async throws {
        let b = try await atAcceptance()
        var flow = b.flow
        flow.plan?.acceptance = []
        var round = try XCTUnwrap(flow.activeRound)
        round.changes = []
        let emoji = "👩🏽‍💻"
        let summaries = [String(repeating: emoji, count: 80), "短句", String(repeating: "丙", count: 80)]
        func makePrompt(_ texts: [String]) -> RoundReportPrompt {
            let tasks = texts.enumerated().map { i, summary in
                var task = FlowTask(key: "k\(i)", roundKey: round.key, title: "T\(i)", member: .codex, goal: "Check")
                task.summary = summary
                return task
            }
            return RoundReportPrompt(round, flow: flow, tasks: tasks, checker: .claude,
                                     names: [.codex: "QA"], verify: false, persona: "")
        }
        let prompt = makePrompt(summaries)
        let full = try prompt.next(from: 0, limit: CLIRunOptions.promptLimit).text
        XCTAssertEqual(try prompt.next(from: 0, limit: full.count).text, full)
        XCTAssertTrue(summaries.allSatisfy { full.contains($0) })
        let shorter = try prompt.next(from: 0, limit: full.count - 1).text
        XCTAssertLessThan(shorter.count, full.count)
        XCTAssertTrue(summaries.allSatisfy { shorter.contains($0) }, "Background must yield before short summaries")
        let base = try makePrompt(["", "", ""]).next(from: 0, limit: CLIRunOptions.promptLimit).text
        let required = base.replacingOccurrences(of: "專案驗收標準：\n\n", with: "")
                           .replacingOccurrences(of: "變更的檔案：\n", with: "")
        let shared = try prompt.next(from: 0, limit: required.count + 16).text
        XCTAssertEqual(shared.count, required.count + 16)
        XCTAssertTrue(shared.contains("- T0（QA，未完成）：" + String(repeating: emoji, count: 6) + "…\n"))
        XCTAssertTrue(shared.contains("- T1（QA，未完成）：短句\n"))
        XCTAssertTrue(shared.contains("- T2（QA，未完成）：丙丙丙丙丙丙…\n"))
        XCTAssertEqual(try prompt.next(from: 0, limit: required.count).text, required)
        XCTAssertThrowsError(try prompt.next(from: 0, limit: required.count - 1))
    }

    func testLongPersonaAndFileListYieldBeforeTaskSummaries() async throws {
        let b = try await atAcceptance()
        var r = try XCTUnwrap(b.flow.activeRound)
        r.startNote = String(repeating: "甲", count: 2_000)
        r.userOpinion = String(repeating: "乙", count: 2_000)
        r.changes = (0..<300).map { FileChange(path: "src/feature/long/path/module-number-\($0).swift", kind: .modified) }
        let persona = String(repeating: "人", count: 8_000)
        for n in [8, 11, 12] {
            let tasks = (0..<12).map { i -> FlowTask in
                var task = FlowTask(key: "k\(i)", roundKey: r.key, title: "Task \(i)", member: .codex, goal: "Goal")
                task.summary = String(repeating: "S", count: 1_200)
                if i < n { task.supplements = [String(repeating: "補", count: 1_000)] }
                return task
            }
            let prompt = RoundReportPrompt(r, flow: b.flow, tasks: tasks, checker: .claude,
                                           names: [.codex: "QA"], verify: true, persona: persona)
            let batch = try prompt.next(from: 0, limit: CLIRunOptions.promptLimit)
            XCTAssertEqual(batch.end, n)
            XCTAssertLessThanOrEqual(batch.text.count, CLIRunOptions.promptLimit)
            XCTAssertTrue(batch.text.contains(r.startNote) && batch.text.contains(r.userOpinion))
            let lines = batch.text.split(separator: "\n").filter { $0.hasPrefix("- Task ") }
            XCTAssertEqual(lines.count, tasks.count)
            for line in lines {
                let summary = try XCTUnwrap(line.split(separator: "：", omittingEmptySubsequences: false).last)
                XCTAssertGreaterThanOrEqual(summary.count, 200, "\(n) supplements")
            }
        }
    }

    func testBatchNoticeAndContextAreKeptOnlyWhenNeeded() async throws {
        let b = try await atAcceptance()
        let round = try XCTUnwrap(b.flow.activeRound)
        let persona = String(repeating: "人", count: 3_200)
        func request(_ extras: [String]) -> RoundReportPrompt {
            var task = FlowTask(key: "k", roundKey: round.key, title: "Test", member: .codex, goal: "Goal")
            task.supplements = extras
            return RoundReportPrompt(round, flow: b.flow, tasks: [task], checker: .claude,
                                     names: [:], verify: false, persona: persona)
        }
        let marker = "本次只核對本批列出的補充要求"
        let short = request(["One", "Two"])
        let full = try short.next(from: 0, limit: CLIRunOptions.promptLimit).text
        let exact = try short.next(from: 0, limit: full.count)
        XCTAssertEqual(exact.text, full)
        XCTAssertEqual(exact.end, 2)
        XCTAssertFalse(exact.text.contains(marker))
        XCTAssertTrue(exact.text.contains(persona))
        let long = request((0..<6).map { "P\($0)-" + String(repeating: "字", count: 1_800) })
        let first = try long.next(from: 0, limit: 5_500)
        XCTAssertTrue(first.end > 0 && first.end < long.count)
        XCTAssertTrue(first.text.contains(marker))
        XCTAssertTrue(first.text.contains(String(repeating: "人", count: 1_000) + "…（背景省略）"))
        XCTAssertFalse(first.text.contains(String(repeating: "人", count: 1_001)))
        let last = try long.next(from: first.end, limit: CLIRunOptions.promptLimit)
        XCTAssertEqual(last.end, long.count)
        XCTAssertTrue(last.text.contains(marker))
        XCTAssertTrue(last.text.contains(persona))
    }

    func testOneWholeRequirementCanUseSummarySpaceButNeverBeCut() async throws {
        let b = try await atAcceptance()
        var flow = b.flow
        flow.plan?.acceptance = []
        var round = try XCTUnwrap(flow.activeRound)
        round.changes = []
        let first = String(repeating: "甲", count: 1_997) + "尾\r"
        let second = String(repeating: "乙", count: 1_998)
        func request(summary: String) -> RoundReportPrompt {
            var task = FlowTask(key: "x", roundKey: round.key, title: "Task", member: .codex, goal: "Check")
            task.summary = summary
            task.supplements = [first, second]
            return RoundReportPrompt(round, flow: flow, tasks: [task], checker: .claude,
                                     names: [:], verify: true, persona: "")
        }
        let bare = try request(summary: "").next(from: 0, limit: 3_000)
        XCTAssertEqual(bare.end, 1)
        let minimum = bare.text.replacingOccurrences(of: "專案驗收標準：\n\n", with: "")
                               .replacingOccurrences(of: "變更的檔案：\n", with: "")
        let prompt = request(summary: String(repeating: "文", count: 1_200))
        let exact = try prompt.next(from: 0, limit: minimum.count)
        XCTAssertEqual(exact.end, 1)
        XCTAssertEqual(exact.text, minimum)
        XCTAssertTrue(exact.text.contains(first + "\n"))
        XCTAssertThrowsError(try prompt.next(from: 0, limit: minimum.count - 1))
        let last = try prompt.next(from: exact.end, limit: 3_000)
        XCTAssertEqual(last.end, 2)
        XCTAssertTrue(last.text.contains(second))
    }

    func testSummaryAllowanceNeverAddsBatchesToAnAlreadySplitReport() async throws {
        let b = try await atAcceptance()
        let round = try XCTUnwrap(b.flow.activeRound)
        func request(_ size: Int) -> RoundReportPrompt {
            let tasks = (0..<12).map { i -> FlowTask in
                var t = FlowTask(key: "k\(i)", roundKey: round.key, title: "Task \(i)", member: .codex, goal: "Check")
                t.summary = String(repeating: "S", count: size)
                if i < 6 { t.supplements = ["P\(i)-" + String(repeating: "字", count: 1_800)] }
                return t
            }
            return RoundReportPrompt(round, flow: b.flow, tasks: tasks, checker: .claude, names: [:],
                                     verify: false, persona: String(repeating: "人", count: 3_200))
        }
        let empty = request(0), full = request(1_200)
        var offset = 0
        while offset < full.count {
            let baseline = try empty.next(from: offset, limit: 5_500)
            let batch = try full.next(from: offset, limit: 5_500)
            XCTAssertEqual(batch.end, baseline.end)
            XCTAssertLessThanOrEqual(batch.text.count, 5_500)
            guard batch.end > offset else { return XCTFail("No progress") }
            offset = batch.end
        }
    }

    func testRejectedRoundKeepsEveryTaskInTheRequestToTheLead() async throws {
        let b = try await atAcceptance { folder in
            for i in 0..<60 {
                try Data("change".utf8).write(to: folder.appendingPathComponent("src-module-file\(i).swift"))
            }
        }
        let round = try XCTUnwrap(b.flow.activeRound)
        let tasks = (0..<9).map { i -> FlowTask in
            var task = FlowTask(key: "t\(i)", roundKey: round.key, title: "TASK-\(i)", member: .codex, goal: "Check")
            task.status = .done
            task.summary = String(repeating: "s", count: 1_200)
            if i < 8 { task.supplements = ["S\(i)" + String(repeating: "丙", count: 1_998)] }
            task.supplementsSent = task.supplements.count
            return task
        }
        let note = String(repeating: "甲", count: 500), opinion = String(repeating: "乙", count: 500)
        b.state.archive.projectFlows[0].plan?.tasks = tasks
        b.state.archive.projectFlows[0].plan?.rounds[0].startNote = note
        try write("test", to: b.source.appendingPathComponent(".env"))
        let start = b.runner.requests.count
        XCTAssertTrue(b.flows.returnRound(b.id, opinion: opinion))
        try await waitUntil { !running }
        let calls = b.runner.requests.dropFirst(start).filter { $0.agent == .claude && $0.access == .readFiles }
        XCTAssertEqual(calls.count, 1)
        let text = try XCTUnwrap(calls.first?.prompt)
        let finished = try XCTUnwrap(b.flow.plan?.tasks(in: round))
        XCTAssertEqual(finished.count, 10) // Nine original tasks and the requested revision.
        XCTAssertEqual(b.flow.step, .acceptance)
        XCTAssertTrue(text.contains(note) && text.contains(opinion) && text.contains(".env"))
        XCTAssertLessThanOrEqual(text.count, CLIRunOptions.promptLimit)
        for task in finished {
            let name = b.state.archive.memberName(task.member)
            XCTAssertTrue(text.contains("- \(task.title)（\(name)，完成）："), task.title)
            for extra in task.supplements { XCTAssertTrue(text.contains(extra)) }
        }
        XCTAssertTrue(text.contains("Updated the fixture."), "A short summary should fit without being cut.")
    }

    func testLateReportAfterStopIsDiscardedAndCanBeRetried() async throws {
        let b = try await atAcceptance()
        let normal = b.runner.script
        b.runner.script = { request in
            if request.access == .readFiles { return "LATE-REPORT" }
            return try await normal(request)
        }
        let gate = hold(b.runner) { $0.access == .readFiles }
        defer { gate.finish() }
        let calls = b.runner.requests.count
        XCTAssertTrue(b.flows.returnRound(b.id, opinion: "OPINION-Z"))
        try await waitUntil { b.runner.requests.dropFirst(calls).contains { $0.access == .readFiles } }
        b.flows.stop()
        gate.finish()
        try await waitUntil { !running }
        XCTAssertEqual(b.flow.step, .executing)
        XCTAssertTrue(b.flow.paused && b.flow.canContinue)
        XCTAssertFalse(try XCTUnwrap(b.flow.activeRound).report.contains("LATE-REPORT"))
        let retry = b.runner.requests.count
        b.runner.script = normal
        b.flows.resume(b.id)
        try await waitUntil { !running }
        XCTAssertEqual(b.flow.step, .acceptance)
        XCTAssertEqual(b.flow.activeRound?.report, "FIXTURE-REPORT")
        XCTAssertEqual(b.runner.requests.dropFirst(retry).map(\.access), [.readFiles])
    }

    func testRevisionAndSupplementsReachTheActualLeadWithSpaceForWithheldPaths() async throws {
        let b = try await atAcceptance()
        b.state.archive.projectFlows[0].plan?.rounds[0].startNote = "NOTE-X"
        let extra = (0..<16).map { "BEGIN\($0)-" + String(repeating: "字", count: 1_970) + "-END\($0)" }
        b.state.archive.projectFlows[0].plan?.tasks[0].supplements = extra
        b.state.archive.projectFlows[0].plan?.tasks[0].supplementsSent = extra.count
        try write("test", to: b.source.appendingPathComponent(".env"))
        let start = b.runner.requests.count
        XCTAssertTrue(b.flows.returnRound(b.id, opinion: "OPINION-Z"))
        try await waitUntil { !running }
        let calls = b.runner.requests.dropFirst(start).filter { $0.access == .readFiles && $0.agent == .claude }
        XCTAssertGreaterThan(calls.count, 1)
        XCTAssertEqual(b.flow.step, .acceptance)
        for call in calls {
            XCTAssertLessThanOrEqual(call.prompt.count, CLIRunOptions.promptLimit)
            XCTAssertTrue(call.prompt.contains("NOTE-X") && call.prompt.contains("OPINION-Z"))
            XCTAssertTrue(call.prompt.contains("逐條核對") && call.prompt.contains(".env"))
        }
        for requirement in extra { XCTAssertEqual(calls.filter { $0.prompt.contains(requirement) }.count, 1) }
        let report = try XCTUnwrap(b.flow.activeRound?.report)
        XCTAssertEqual(report.components(separatedBy: "FIXTURE-REPORT").count - 1, calls.count)
    }

    private func longReport() async throws -> Bench {
        let b = try await atAcceptance()
        let extra = (0..<16).map { "PART-\($0)-" + String(repeating: "字", count: 1_980) }
        b.state.archive.projectFlows[0].plan?.tasks[0].supplements = extra
        b.state.archive.projectFlows[0].plan?.tasks[0].supplementsSent = extra.count
        return b
    }

    func testFailureOfALaterReportBatchNeverPublishesAnIncompleteReport() async throws {
        let b = try await longReport()
        let normal = b.runner.script
        let count = Counter()
        b.runner.script = { request in
            if request.access == .readFiles {
                if count.next() == 2 { throw CocoaError(.fileReadUnknown) }
                return "partial result"
            }
            return try await normal(request)
        }
        XCTAssertTrue(b.flows.returnRound(b.id, opinion: "try again"))
        try await waitUntil { !running }
        XCTAssertTrue(b.flow.paused && b.flow.canContinue)
        XCTAssertEqual(b.flow.step, .executing)
        XCTAssertFalse(try XCTUnwrap(b.flow.activeRound).report.contains("partial result"))
        let calls = b.runner.requests.count
        b.runner.script = normal
        b.flows.resume(b.id)
        try await waitUntil { !running }
        XCTAssertEqual(b.flow.step, .acceptance)
        let retry = b.runner.requests.dropFirst(calls)
        XCTAssertTrue(retry.allSatisfy { $0.access == .readFiles })
        XCTAssertTrue(retry.contains { $0.prompt.contains("PART-0-") })
        XCTAssertTrue(retry.contains { $0.prompt.contains("PART-15-") })
    }

    func testPauseDuringFirstBatchDefersTheRestUntilResume() async throws {
        let b = try await longReport()
        let gate = hold(b.runner) { $0.access == .readFiles }
        defer { gate.finish() }
        let calls = b.runner.requests.count
        XCTAssertTrue(b.flows.returnRound(b.id, opinion: "review"))
        try await waitUntil { b.runner.requests.dropFirst(calls).contains { $0.access == .readFiles } }
        b.flows.pause(b.id)
        gate.finish()
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.dropFirst(calls).filter { $0.access == .readFiles }.count, 1)
        XCTAssertEqual(b.flow.step, .executing)
        XCTAssertTrue(b.flow.paused && b.flow.canContinue)
        b.flows.resume(b.id)
        try await waitUntil { !running }
        XCTAssertEqual(b.flow.step, .acceptance)
    }

}
