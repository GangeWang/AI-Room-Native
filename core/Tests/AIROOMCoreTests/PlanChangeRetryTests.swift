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

    func testLongBackgroundKeepsRevisionAndRemainingPlanThroughFailureAndReload() async throws {
        let b = try await atAcceptance(plan: twoRounds)
        b.flows.acceptRound(b.id)
        try await waitUntil { !running }
        let room = TeamRoom(entries: (0..<20).map { i in
            RoomEntry(speaker: .user, displayName: "QA", body: String(repeating: "談", count: 980) + "END-TALK-\(i)")
        })
        b.state.archive.rooms.append(room)
        var flow = b.flow
        flow.roomID = room.id
        flow.materials = ["MATERIAL-START" + String(repeating: "材", count: 8_000)]
        flow.previousSummary = "PREVIOUS-START" + String(repeating: "總", count: 4_000)
        let next = try XCTUnwrap(flow.activeRound)
        var current = try XCTUnwrap(flow.plan)
        let accepted = try XCTUnwrap(current.rounds.first)
        for i in 0..<19 {
            let goal = String(repeating: "目", count: 300) + "END-GOAL-\(i)"
            let prerequisites = i < 2 ? ["next"] : ["x\(i - 2)", "x\(i - 1)"]
            current.tasks.append(FlowTask(key: "x\(i)", roundKey: next.key, title: "Task \(i)", member: .codex,
                                          goal: goal, criteria: ["verify-\(i)", "accept-\(i)"], dependencies: prerequisites))
        }
        current.tasks[current.tasks.count - 1].supplements = ["SUPPLEMENT-" + String(repeating: "補", count: 1_980) + "-END"]
        flow.plan = current
        b.state.archive.projectFlows[0] = flow
        try write("synthetic", to: b.source.appendingPathComponent(".env"))
        let start = b.runner.requests.count
        b.runner.script = { _ in "invalid plan" }
        XCTAssertTrue(b.flows.requestPlanChange(b.id, note: "改"))
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.count - start, 1)
        XCTAssertEqual(b.flow.pendingPlanChange, "改")
        XCTAssertEqual(b.flow.plan, current)

        let store = try XCTUnwrap(b.state.persistence)
        try store.save(b.state.archive)
        b.state.archive = try store.load()
        let restarted = coordinator(b.state, b.runner)
        let valid = plan
        b.runner.script = { _ in valid }
        XCTAssertTrue(restarted.retryPlanChange(b.id))
        try await waitUntil { !running }
        let sent = b.runner.requests.dropFirst(start)
        XCTAssertEqual(sent.count, 2)
        let extra = try XCTUnwrap(current.tasks.last?.supplements.first)
        for call in sent {
            XCTAssertEqual(call.agent, .claude)
            XCTAssertEqual(call.access, .readFiles)
            let text = call.prompt
            XCTAssertLessThanOrEqual(text.count, CLIRunOptions.promptLimit)
            XCTAssertTrue(text.contains(".env"))
            XCTAssertTrue(text.contains("要求修改：改\n"))
            XCTAssertTrue(text.contains("已完成並通過驗收") && text.contains(accepted.title))
            XCTAssertFalse(text.contains("Edit the fixture"))
            XCTAssertTrue(text.contains("END-TALK-19") && text.contains("MATERIAL-START") && text.contains("PREVIOUS-START"))
            XCTAssertTrue(text.contains(LoungeEngine.quoteRule))
            let json = try XCTUnwrap(text.components(separatedBy: "版）：").last?.split(separator: "\n").first)
            let sketch = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            let tasks = try XCTUnwrap(sketch["tasks"] as? [[String: Any]])
            XCTAssertEqual(tasks.count, 20)
            for (sent, expected) in zip(tasks, current.tasks(in: next)) {
                XCTAssertEqual(sent["key"] as? String, expected.key)
                XCTAssertEqual(sent["goal"] as? String, expected.goal)
                XCTAssertEqual(sent["criteria"] as? [String], expected.criteria, expected.key)
                XCTAssertEqual(sent["dependencies"] as? [String], expected.dependencies, expected.key)
            }
            XCTAssertEqual(tasks.flatMap { $0["files"] as? [String] ?? [] }, ["second.txt"])
            XCTAssertEqual(tasks.last?["supplements"] as? [String], [extra])
        }
        XCTAssertNil(b.flow.pendingPlanChange)
        XCTAssertEqual(b.flow.planRequests, ["改"])
        XCTAssertEqual(b.flow.plan?.rounds.first, accepted)
        XCTAssertEqual(b.flow.currentRound, 1)
        XCTAssertEqual(b.flow.plan?.version, current.version + 1)
        XCTAssertEqual(b.flow.step, .plan)
    }

    func testPlanRevisionAccountsForFolderNoticeAtExactlyThirtyThousandCharacters() async throws {
        let b = try await planned()
        try write("synthetic", to: b.source.appendingPathComponent(".env"))
        let withheld = await WorkspaceStaging.withheldNote(folder: b.flow.folder)
        XCTAssertTrue(withheld.contains(".env"))
        let limit = CLIRunOptions.promptLimit - withheld.count - 2
        var flow = b.flow
        var current = try XCTUnwrap(flow.plan)
        let round = try XCTUnwrap(current.rounds.first)
        for i in 0..<7 {
            current.tasks.append(FlowTask(key: "t\(i)", roundKey: round.key, title: "Task \(i)", member: .codex,
                                          goal: String(repeating: "字", count: 3_700)))
        }
        flow.plan = current
        flow.previousSummary = String(repeating: "背景", count: 2_000)
        b.state.archive.projectFlows[0] = flow
        let archive = b.state.archive
        func prompt(_ note: String) -> ProjectPlanPrompt {
            var pending = flow
            pending.revisionPending = true
            pending.planRequests = [note]
            return ProjectPlanPrompt(pending, discussion: "discussion", names: MemberPersona.names(in: archive),
                                     ownerName: archive.settings.ownerName, persona: "long persona")
        }
        let emoji = "👩🏽‍💻"
        let spare = limit - (try prompt(emoji).preview(limit: 0)).count
        guard (1..<3_999).contains(spare) else { return XCTFail("Unexpected fixture size: \(spare)") }
        let exact = String(repeating: "改", count: spare) + emoji
        XCTAssertEqual(try prompt(exact).request(limit: limit).count, limit)
        XCTAssertThrowsError(try prompt(exact).request(limit: limit - 1))
        let start = b.runner.requests.count
        b.runner.script = { _ in "invalid plan" }
        XCTAssertTrue(b.flows.requestPlanChange(b.id, note: exact))
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.count, start + 1)
        let sent = try XCTUnwrap(b.runner.requests.last?.prompt)
        XCTAssertEqual(sent.count, CLIRunOptions.promptLimit)
        XCTAssertTrue(sent.contains("要求修改：\(exact)\n"))
        XCTAssertTrue(sent.hasSuffix("\n\n" + withheld))

        let tooLong = exact + "末"
        XCTAssertTrue(b.flows.requestPlanChange(b.id, note: tooLong))
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.count, start + 1)
        XCTAssertEqual(b.flow.pendingPlanChange, tooLong)
        XCTAssertEqual(b.flow.plan, current)
        guard case .paused(let detail)? = said.last else { return XCTFail("Expected a usable error") }
        XCTAssertEqual(detail, FailureNote.planRevisionTooLong.text())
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
