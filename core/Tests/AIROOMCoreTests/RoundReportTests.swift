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
        let tasks = (0..<60).map { i in
            var t = FlowTask(key: "t\(i)", roundKey: r.key, title: "Test", member: .codex, goal: "Check")
            t.summary = String(repeating: "s", count: 1_200)
            if i == 59 { t.supplements = ["CHECK-LAST-TASK"] }
            return t
        }
        let text = ProjectFlowEngine.roundCheckPrompt(r, flow: b.flow, tasks: tasks, checker: .claude, names: [:], verify: false)
        XCTAssertLessThanOrEqual(text.count, CLIRunOptions.promptLimit)
        XCTAssertTrue(text.contains(r.startNote))
        XCTAssertTrue(text.contains(r.userOpinion))
        XCTAssertTrue(text.contains("CHECK-LAST-TASK"))
        XCTAssertTrue(text.contains("直接輸出報告正文"))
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
