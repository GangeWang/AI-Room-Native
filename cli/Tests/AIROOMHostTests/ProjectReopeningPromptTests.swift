@testable import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import XCTest

@MainActor
final class ProjectReopeningPromptTests: XCTestCase {
    private var bench: ProjectBench!
    private let note = "請調整其他檔案"
    private var stage: URL!

    override func setUp() async throws {
        bench = try await ProjectAcceptanceTests.waitingForTheOwner()
        let root = try XCTUnwrap(bench.host.stateRoot)
        let round = try XCTUnwrap(bench.host.archive.projectFlows.first?.activeRound)
        let workspace = try ProjectWorkspace(root: root, flowID: ProjectStates.siteID)
        stage = workspace.rounds.stageDirectory(round.id)
        try FileManager.default.removeItem(at: stage)
        bench.host.state.archive.projectFlows[0].plan?.rounds[0].changes = [FileChange(path: "index.html", kind: .modified)]
        bench.host.state.persist()
    }

    override func tearDown() async throws { bench?.close() }

    private func ask(_ action: String, text: String? = nil) async throws -> String {
        var request = ["action": action]
        request["text"] = text
        let answer = try await bench.project("checkReopening", request)
        let prompt = try XCTUnwrap(answer as? [String:Any])
        XCTAssertEqual(prompt["ready"] as? Bool, false)
        let message = try XCTUnwrap(prompt["message"] as? String)
        XCTAssertTrue(message.contains("index.html"))
        XCTAssertTrue(message.contains(bench.site.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
        return try XCTUnwrap(prompt["number"] as? String)
    }

    private func answer(_ number: String, _ choice: String = "repeatTasks") -> [String:String] {
        ["number": number, "choice": choice]
    }

    func testCancellationAndChangedOrReplayedOpinionsNeverStartWork() async throws {
        let initial = bench.host.archive.projectFlows
        try await bench.refused("return", ["note": note], code: "failed")
        let first = try await ask("revise", text: note)
        try await bench.project("cancelReopening", ["number": first])
        try await bench.refused("return", ["note": note, "reopening": answer(first)], code: "badCall")
        let next = try await ask("revise", text: note)
        try await bench.refused("return", ["note": "另一件事", "reopening": answer(next)], code: "badCall")
        try await bench.refused("return", ["note": note, "reopening": answer(next)], code: "badCall")
        XCTAssertEqual(bench.host.archive.projectFlows, initial)
        XCTAssertTrue(bench.runner.calls.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
    }

    func testAnAnswerCannotCrossActionsOrSurviveAFileChange() async throws {
        let first = try await ask("addTask", text: note)
        try await bench.refused("return", ["note": note, "reopening": answer(first)], code: "badCall")
        let next = try await ask("revise", text: note)
        try Data("Later".utf8).write(to: bench.site.appendingPathComponent("index.html"))
        try await bench.refused("return", ["note": note, "reopening": answer(next, "useCurrentFolder")], code: "failed")
        XCTAssertEqual(bench.host.archive.projectFlows[0].step, .acceptance)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
    }

    func testTheReturnActionCanRepeatTheOriginalTasks() async throws {
        let token = try await ask("revise", text: note)
        try await bench.project("return", ["note": note, "reopening": answer(token)])
        try await bench.wait("restarted") { bench.step == "executing" && !bench.runner.calls.isEmpty }
        let flow = bench.host.archive.projectFlows[0]
        XCTAssertEqual(flow.activeRound?.userOpinion, note)
        XCTAssertFalse(flow.plan!.tasks.prefix(3).contains(where: { $0.status == .done }))
    }

    func testAddingATaskCanKeepAlreadyCompletedWork() async throws {
        let text = "@Codex 菜單加上價格"
        let token = try await ask("addTask", text: text)
        try await bench.project("send", ["text": text, "purpose": "task", "reopening": answer(token, "useCurrentFolder")])
        try await bench.wait("owner approved the existing files") { bench.step == "executing" && !bench.runner.calls.isEmpty }
        let plan = try XCTUnwrap(bench.host.archive.projectFlows[0].plan)
        XCTAssertTrue(plan.tasks.prefix(3).allSatisfy { $0.status == .done })
        XCTAssertEqual(plan.tasks.last?.goal, "菜單加上價格")
    }

    func testContinuingAnOlderPlanWithOpenTasksAlsoRequiresAnAnswer() async throws {
        bench.host.state.archive.projectFlows[0].plan?.tasks[0].status = .pending
        try await bench.refused("resume", code: "failed")
        let token = try await ask("finishTasks")
        try await bench.project("resume", ["reopening": answer(token)])
        try await bench.wait("resumed") { bench.step == "executing" && !bench.runner.calls.isEmpty }
        XCTAssertFalse(bench.host.archive.projectFlows[0].plan!.tasks.prefix(3).contains(where: { $0.status == .done }))
    }
}
