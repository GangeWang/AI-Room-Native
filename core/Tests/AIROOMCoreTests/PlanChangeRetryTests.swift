import Foundation
import XCTest
@testable import AIROOMCore

@MainActor
final class PlanChangeRetryTests: ProjectFlowBenchCase {
    private func planned() async throws -> Bench {
        let source = try makeSource()
        let state = try FailingState(root: root.appendingPathComponent("state"))
        let runner = members(plan: plan, edit: { _ in })
        let flows = coordinator(state, runner)
        let id = try XCTUnwrap(flows.create(title: "Fixture project", folder: source.path, members: [.claude, .codex], reviewLevel: .standard))
        flows.chooseLead(id, agent: .claude)
        try await waitUntil { !running }
        let b = Bench(id: id, state: state, runner: runner, flows: flows, source: source)
        XCTAssertEqual(b.flow.step, .plan)
        return b
    }

    private func fail(_ b: Bench, text: String = "OLD-REQUEST") async throws {
        b.runner.script = { _ in "not a plan" }
        XCTAssertTrue(b.flows.requestPlanChange(b.id, note: text))
        XCTAssertEqual(b.state.saves.last?.projectFlows.first?.pendingPlanChange, text)
        try await waitUntil { !running }
        XCTAssertEqual(b.flow.pendingPlanChange, text)
    }

    func testFailedChangeRemainsRetryableAfterReloadAndSuccessfulRetryConsumesItOnce() async throws {
        let b = try await planned()
        try await fail(b)
        let store = try XCTUnwrap(b.state.persistence)
        try store.save(b.state.archive)
        b.state.archive = try store.load()
        let restart = coordinator(b.state, b.runner)
        let calls = b.runner.requests.count
        let valid = plan
        b.runner.script = { _ in valid }
        XCTAssertEqual(b.flow.pendingPlanChange, "OLD-REQUEST")
        XCTAssertTrue(restart.retryPlanChange(b.id))
        XCTAssertFalse(restart.retryPlanChange(b.id))
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.count, calls + 1)
        XCTAssertTrue(try XCTUnwrap(b.runner.requests.last).prompt.contains("OLD-REQUEST"))
        XCTAssertEqual(b.flow.planRequests, ["OLD-REQUEST"])
        XCTAssertNil(b.flow.pendingPlanChange)
        XCTAssertEqual(b.flow.plan?.version, 2)
        XCTAssertFalse(b.flow.paused)
        XCTAssertFalse(restart.retryPlanChange(b.id))
        try store.save(b.state.archive)
        XCTAssertNil(try store.load().projectFlows.first?.pendingPlanChange)
    }

    func testChangingTheFailedRequestReplacesThePendingTextAndKeepsHistory() async throws {
        let b = try await planned()
        try await fail(b)
        try await fail(b, text: "UPDATED-REQUEST")
        let last = try XCTUnwrap(b.runner.requests.last?.prompt)
        XCTAssertTrue(last.contains("UPDATED-REQUEST"))
        XCTAssertFalse(last.contains("OLD-REQUEST"))
        XCTAssertEqual(b.flow.planRequests, ["OLD-REQUEST", "UPDATED-REQUEST"])
        let old = b.flow
        b.state.storageAvailable = false
        XCTAssertFalse(b.flows.retryPlanChange(b.id))
        XCTAssertFalse(b.flows.requestPlanChange(b.id, note: "NEW"))
        XCTAssertEqual(b.flow, old)
    }

    func testRevisionBetweenRoundsRetriesWithoutRedoingAcceptedWork() async throws {
        let b = try await atAcceptance(plan: twoRounds)
        b.flows.acceptRound(b.id)
        let done = try XCTUnwrap(b.flow.plan?.rounds.first)
        b.runner.script = { _ in throw CocoaError(.fileReadUnknown) }
        XCTAssertTrue(b.flows.requestPlanChange(b.id, note: "KEEP-FIRST"))
        try await waitUntil { !running }
        XCTAssertEqual(b.flow.pendingPlanChange, "KEEP-FIRST")
        let valid = plan
        b.runner.script = { _ in valid }
        XCTAssertTrue(b.flows.retryPlanChange(b.id))
        try await waitUntil { !running }
        XCTAssertEqual(b.flow.plan?.rounds.first, done)
        XCTAssertEqual(b.flow.currentRound, 1)
        XCTAssertNil(b.flow.pendingPlanChange)
        XCTAssertEqual(b.flow.step, .plan)
    }

    func testOlderHistoryDoesNotInventPendingWorkAndStartingAsPlannedClearsIt() async throws {
        let b = try await planned()
        b.state.archive.projectFlows[0].planRequests = ["Historical"]
        let restored = try JSONDecoder().decode(ProjectFlow.self, from: JSONEncoder().encode(b.flow))
        XCTAssertNil(restored.pendingPlanChange)
        XCTAssertFalse(b.flows.retryPlanChange(b.id))
        try await fail(b)
        b.runner.script = { _ in "Done" }
        b.flows.confirmPlan(b.id, reviewLevel: .standard)
        try await waitUntil { !running }
        XCTAssertNil(b.flow.revisionPending)
        XCTAssertFalse(b.flows.retryPlanChange(b.id))
    }

    func testCancelDuringRevisionDoesNotConsumeTheRequestIfTheLeadStillReplies() async throws {
        let b = try await planned()
        let gate = hold(b.runner) { $0.access == .readFiles }
        defer { gate.finish() }
        XCTAssertTrue(b.flows.requestPlanChange(b.id, note: "LATE-REPLY"))
        try await waitUntil { b.runner.requests.last?.prompt.contains("LATE-REPLY") == true }
        b.flows.stop()
        gate.finish()
        try await waitUntil { !running }
        XCTAssertEqual(b.flow.pendingPlanChange, "LATE-REPLY")
        XCTAssertEqual(b.flow.plan?.version, 1)
        XCTAssertTrue(b.flows.retryPlanChange(b.id))
        try await waitUntil { !running }
        XCTAssertNil(b.flow.pendingPlanChange)
        XCTAssertEqual(b.flow.plan?.version, 2)
    }

    func testOversizedPlanChangeIsNotSentOrLostOnRetry() async throws {
        let b = try await atAcceptance(plan: twoRounds)
        b.flows.acceptRound(b.id)
        try await waitUntil { !running }
        // Build a large, valid remaining plan without relying on an out-of-range task field.
        let next = try XCTUnwrap(b.flow.activeRound)
        var current = try XCTUnwrap(b.flow.plan)
        for i in 0..<8 {
            current.tasks.append(FlowTask(key: "large-\(i)", roundKey: next.key, title: "Task \(i)",
                                          member: .codex, goal: String(repeating: "長", count: 4_000)))
        }
        b.state.archive.projectFlows[0].plan = current
        let calls = b.runner.requests.count
        XCTAssertTrue(b.flows.requestPlanChange(b.id, note: "KEEP-THIS-REQUEST"))
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.count, calls)
        XCTAssertEqual(b.flow.pendingPlanChange, "KEEP-THIS-REQUEST")
        XCTAssertEqual(b.flow.plan, current)
        XCTAssertTrue(b.flows.retryPlanChange(b.id))
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.count, calls)
        XCTAssertEqual(b.flow.planRequests, ["KEEP-THIS-REQUEST"])
        XCTAssertEqual(b.state.saves.last?.projectFlows.first?.pendingPlanChange, "KEEP-THIS-REQUEST")
        XCTAssertEqual(b.flow.plan, current)
    }

    func testQuotaFailureKeepsTheRequestButDoesNotAutoRetry() async throws {
        let b = try await planned()
        b.runner.script = { _ in throw NativeCLIError.processFailed("quota exceeded") }
        let count = b.runner.requests.count
        XCTAssertTrue(b.flows.requestPlanChange(b.id, note: "QUOTA-RETRY"))
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.count, count + 1)
        XCTAssertEqual(b.flow.pendingPlanChange, "QUOTA-RETRY")
        XCTAssertEqual(b.flow.plan?.version, 1)
    }

    private var boundary: String { String(repeating: "字", count: 3_999) + "👩🏽‍💻" }

    private func checkRefusal(_ b: Bench, file: StaticString = #filePath, line: UInt = #line,
                              _ action: () -> Bool) {
        let archive = b.state.archive, saves = b.state.saves.count, calls = b.runner.requests.count
        reports.removeAll()
        XCTAssertFalse(action(), file: file, line: line)
        guard case .ownerInputTooLong(limit: 4_000)? = reports.last else {
            return XCTFail("Missing 4,000-character limit", file: file, line: line)
        }
        XCTAssertFalse(running, file: file, line: line)
        XCTAssertEqual(b.state.archive, archive, file: file, line: line)
        XCTAssertEqual(b.state.saves.count, saves, file: file, line: line)
        XCTAssertEqual(b.runner.requests.count, calls, file: file, line: line)
    }

    func testPlanChangeRejects4001WithoutLosingTheEarlierRetry() async throws {
        let b = try await planned()
        try await fail(b)
        checkRefusal(b) { b.flows.requestPlanChange(b.id, note: boundary + "末") }
        XCTAssertEqual(b.flow.pendingPlanChange, "OLD-REQUEST")
        try await fail(b, text: boundary)
        XCTAssertTrue(try XCTUnwrap(b.runner.requests.last?.prompt).contains(boundary))
    }

    func testFirstRoundNoteDoesNotChangeReviewLevelOnRefusal() async throws {
        let b = try await planned()
        checkRefusal(b) { b.flows.confirmPlan(b.id, reviewLevel: .fast, note: boundary + "末") }
        XCTAssertEqual(b.flow.reviewLevel, .standard)
        XCTAssertTrue(b.flows.confirmPlan(b.id, reviewLevel: .fast, note: boundary))
        try await waitUntil { !running }
        XCTAssertEqual(b.flow.reviewLevel, .fast)
        XCTAssertEqual(b.flow.activeRound?.startNote, boundary)
        XCTAssertTrue(try XCTUnwrap(b.runner.requests.last?.prompt).contains(boundary))
    }

    func testLaterRoundNoteKeepsAll4000Characters() async throws {
        let b = try await atAcceptance(plan: twoRounds)
        b.flows.acceptRound(b.id)
        checkRefusal(b) { b.flows.startRound(b.id, note: boundary + "末") }
        XCTAssertTrue(b.flows.startRound(b.id, note: boundary))
        try await waitUntil { !running }
        XCTAssertEqual(b.flow.activeRound?.startNote, boundary)
    }

    func testReturnRejects4001BeforeReopeningAndKeeps4000InFixTask() async throws {
        let b = try await atAcceptance()
        checkRefusal(b) { b.flows.returnRound(b.id, opinion: boundary + "末") }
        XCTAssertEqual(b.flow.step, .acceptance)
        XCTAssertTrue(b.flows.returnRound(b.id, opinion: boundary))
        try await waitUntil { !running }
        XCTAssertEqual(b.flow.activeRound?.userOpinion, boundary)
        XCTAssertEqual(b.flow.plan?.tasks.last?.goal, boundary)
    }

}
