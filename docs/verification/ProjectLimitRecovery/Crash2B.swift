import Darwin
import Foundation
import XCTest
@testable import AIROOMCore

@MainActor final class Crash2B: ProjectFlowBenchCase {
    func testStopInRecovery() async throws {
        let vars = ProcessInfo.processInfo.environment
        let folder = URL(fileURLWithPath: try XCTUnwrap(vars["QA2B_CASE"]), isDirectory: true)
        let flow = try JSONDecoder().decode(ProjectFlow.self, from: Data(contentsOf: folder.appendingPathComponent("plan.json")))
        let state = try FailingState(root: folder)
        state.archive.projectFlows = [flow]
        let engine = coordinator(state, members(plan: plan) { _ in XCTFail("Unexpected dispatch before resume") })
        let question = try XCTUnwrap(engine.reviewRoundLimit(flow.id))
        guard question.uncertain, question.items.count == 3 else { throw WorkspaceError.invalidPhase }
        if vars["QA2B_STOP"] == "prompt" { Darwin._exit(89) }
        try engine.resolveRoundLimit(question, action: .withdraw)
        if vars["QA2B_STOP"] == "settled" { Darwin._exit(89) }
        XCTFail("Did not reach the requested checkpoint")
    }
}
