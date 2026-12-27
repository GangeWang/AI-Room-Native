@testable import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// The document offer is scoped to the wait the owner saw. It must not
/// silently become an ordinary assignment, even if the same member is stuck.
@MainActor
final class ProjectWritingPageTests: XCTestCase {
    private var bench: ProjectBench!
    private let claude = MemberID.claude.rawValue, codex = MemberID.codex.rawValue
    private var archive: SavedState { bench.host.archive }

    override func tearDown() async throws {
        if let bench, let active = bench.host.projectFlow.runningProjectID {
            bench.host.projectFlow.stop(active)
            try await bench.wait("writer stopped") { !bench.host.activity.flowRunning }
        }
        bench?.close()
    }

    private func open(summary: Bool = false, shared: Bool = false) async throws {
        bench = try await ProjectAcceptanceTests.waitingForTheOwner()
        var flow = archive.projectFlows[0]
        flow.paused = true
        if summary {
            flow.plan!.rounds.removeLast()
            flow.plan!.rounds[0].status = .accepted
        } else {
            flow.step = .executing
            flow.plan!.rounds[0].status = .checking
            flow.plan!.rounds[0].report = ""
        }
        let stage = summary ? ProjectStage.summarizing(lead: "Claude Code") : ProjectStage.reporting(lead: "Claude Code")
        flow.quotaWaits = [FlowQuotaWait(id: SampleTestCase.id(61), agent: .claude,
            stage: stage.quotaLabel, since: ProjectStates.at(80), message: "5 小時額度已用完")]
        if shared {
            let index = try XCTUnwrap(archive.members.firstIndex { $0.agent == .codex })
            bench.host.state.archive.members[index].executor = .claude
        }
        bench.host.state.archive.projectFlows[0] = flow
        bench.host.state.persist()
        try await bench.open(ProjectStates.siteID.uuidString)
    }

    private func request(_ kind: String, candidates: [String]? = nil) throws -> [String: Any] {
        let status = try XCTUnwrap(bench.objects("waits").first)
        XCTAssertEqual(status["canHandOver"] as? Bool, false)
        var offer = try XCTUnwrap(status["writing"] as? [String: Any])
        XCTAssertEqual(offer.removeValue(forKey: "candidates") as? [String], candidates ?? [codex])
        XCTAssertEqual(offer["kind"] as? String, kind)
        XCTAssertEqual(offer["step"] as? String, archive.projectFlows[0].step.rawValue)
        XCTAssertEqual(offer["wait"] as? String, archive.projectFlows[0].quotaWaits[0].id.uuidString)
        XCTAssertEqual(offer["round"] as? String, archive.projectFlows[0].activeRound?.id.uuidString)
        offer["from"] = claude
        offer["to"] = codex
        return offer
    }

    func testDelegateOnlyTheRoundReport() async throws {
        try await open()
        let offer = try request("round")
        try await bench.sample("projects-writer-round")
        try await bench.refused("handOver", ["from": claude, "to": codex], code: "nothingToHandOver")
        try await bench.project("delegateWriting", offer)
        try await bench.wait("asked for report") { bench.runner.calls.count == 1 }
        XCTAssertEqual(bench.runner.calls[0].agent, .codex)
        try await bench.refused("delegateWriting", offer, code: "running")
        try await bench.answer("代寫的本輪報告", call: 1)
        try await bench.wait("reported") { bench.step == "acceptance" && !bench.host.activity.flowRunning }
        let flow = archive.projectFlows[0]
        XCTAssertEqual(flow.lead, .claude)
        XCTAssertEqual(flow.activeRound?.report, "代寫的本輪報告")
        XCTAssertEqual(flow.plan?.tasks.map(\.member), ProjectStates.plan().tasks.map(\.member))
        XCTAssertEqual(bench.runner.calls.count, 1)
        try await bench.refused("delegateWriting", offer, code: "writingChanged")
        XCTAssertEqual(try String(contentsOf: bench.site.appendingPathComponent("index.html"), encoding: .utf8), "<h1>舊</h1>")
    }

    func testADelegateCanFinishOnlyTheMissingSummary() async throws {
        try await open(summary: true)
        let offer = try request("summary")
        try await bench.sample("projects-writer-summary")
        try await bench.project("delegateWriting", offer)
        try await bench.answer("代寫的整段總結", call: 1)
        try await bench.wait("summarized") { bench.step == "completed" && !bench.host.activity.flowRunning }
        XCTAssertEqual(bench.runner.calls.map(\.agent), [.codex])
        XCTAssertEqual(archive.projectFlows[0].lead, .claude)
        XCTAssertEqual(archive.projectFlows[0].completionReport, "代寫的整段總結")
        XCTAssertEqual(archive.projectFlows[0].activeRound?.status, .accepted)
        XCTAssertTrue(archive.projectFlows[0].quotaWaits.isEmpty)
        try await bench.refused("delegateWriting", offer, code: "writingChanged")
    }

    func testSharedAccountLeavesNoWriterAndDoesNotStartAnything() async throws {
        try await open(shared: true)
        let offer = try request("round", candidates: [])
        try await bench.sample("projects-writer-none")
        try await bench.refused("delegateWriting", offer, code: "writingChanged")
        XCTAssertTrue(bench.runner.calls.isEmpty)
        XCTAssertEqual(archive.projectFlows[0].quotaWaits.count, 1)
    }

    func testAChoiceOfWritersUsesTheOneNamedInTheMenu() async throws {
        try await open(summary: true)
        let alias = MemberID(rawValue: "writer-example")
        var writer = MemberCard(agent: alias, executor: .codex)
        writer.name = "Jun"
        writer.id = SampleTestCase.id(77)
        bench.host.state.archive.members.append(writer)
        bench.host.state.archive.projectFlows[0].members.append(alias)
        bench.host.state.archive.projectFlows[0].quotaWaits[0].message = "Usage limit reached."
        bench.host.state.archive.settings.language = .english
        bench.host.state.persist()
        try await bench.open(ProjectStates.siteID.uuidString)
        var offer = try request("summary", candidates: [codex, alias.rawValue])
        XCTAssertTrue((bench.objects("waits").first?["stoppedAt"] as? String)?.contains("summarizing") == true)
        try await bench.sample("projects-writer-menu")
        offer["to"] = alias.rawValue
        try await bench.project("delegateWriting", offer)
        try await bench.answer("One summary", call: 1)
        try await bench.wait("completed") { bench.step == "completed" && !bench.host.activity.flowRunning }
        XCTAssertEqual(bench.runner.calls.map(\.agent), [alias])
        XCTAssertEqual(archive.projectFlows[0].lead, .claude)
        XCTAssertEqual(archive.projectFlows[0].completionReport, "One summary")
    }

    func testStaleWaitRoundStepAndKindCannotDispatch() async throws {
        try await open()
        let offer = try request("round")
        for (key, invalid) in [("step", "acceptance"), ("kind", "summary"), ("round", UUID().uuidString),
                               ("wait", UUID().uuidString), ("to", claude), ("from", codex)] {
            var stale = offer
            stale[key] = invalid
            try await bench.refused("delegateWriting", stale, code: "writingChanged")
        }
        let writer = try XCTUnwrap(archive.members.firstIndex { $0.agent == .codex })
        bench.host.state.archive.members[writer].enabled = false
        try await bench.refused("delegateWriting", offer, code: "writingChanged")
        bench.host.state.archive.members[writer].enabled = true
        bench.host.state.archive.projectFlows[0].quotaWaits[0].id = UUID()
        try await bench.refused("delegateWriting", offer, code: "writingChanged")
        XCTAssertTrue(bench.runner.calls.isEmpty)
    }

    func testAStaleReportCannotAssignAnUnfinishedTask() async throws {
        try await open()
        let offer = try request("round")
        let before = archive.projectFlows[0].plan!.tasks[0].member
        bench.host.state.archive.projectFlows[0].plan!.tasks[0].status = .pending
        try await bench.refused("delegateWriting", offer, code: "writingChanged")
        XCTAssertEqual(archive.projectFlows[0].plan?.tasks[0].member, before)
        XCTAssertTrue(bench.runner.calls.isEmpty)
    }
}
