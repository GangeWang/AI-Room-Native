import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// The task button represents a specific quota wait. A command without a
/// button can still assign an ordinary failed task directly.
@MainActor
final class ProjectTaskHandoffTests: XCTestCase {
    private var bench: ProjectBench!
    private let source = MemberID.claude.rawValue, target = MemberID.codex.rawValue
    private let id = ProjectStates.siteID.uuidString
    private var flow: ProjectFlow {
        get { bench.host.archive.projectFlows[0] }
        set { bench.host.state.archive.projectFlows[0] = newValue }
    }
    private var wait: [String: Any] {
        bench.objects("waits").first { $0["agent"] as? String == source } ?? [:]
    }
    private var offer: [String: Any] { wait["handoff"] as? [String: Any] ?? [:] }

    override func tearDown() async throws {
        if let bench, let active = bench.host.projectFlow.runningProjectID {
            bench.host.projectFlow.stop(active)
            try await bench.wait("project stopped") { !bench.host.activity.flowRunning }
        }
        bench?.close()
    }

    private func open(quota: (any AccountQuotaReading)? = nil,
                      change: (inout SavedState) -> Void = { _ in }) async throws {
        var state = ProjectStates.running {
            $0.paused = true
            $0.quotaWaits = [FlowQuotaWait(agent: .claude, stage: "執行任務", message: "")]
        }
        change(&state)
        bench = try await ProjectBench(state, key: id, quotaReader: quota)
        flow.folder = bench.site.path
    }

    private func answer(ticket: String? = nil, to: String? = nil) -> [String: Any] {
        var input: [String: Any] = ["from": source, "to": to ?? target]
        if let ticket { input["ticket"] = ticket }
        return input
    }

    @discardableResult
    private func refuse(_ input: [String: Any], _ code: String = "handoffChanged", line: UInt = #line) async throws -> String {
        let prior = flow
        let message = try await bench.refused("handOver", input, code: code, line: line)
        XCTAssertTrue(flow == prior, line: line)
        XCTAssertEqual(bench.runner.reservations, 0, line: line)
        XCTAssertTrue(bench.runner.calls.isEmpty, line: line)
        return message
    }

    func testOnlyAvailableMembersCanTakeTheDisplayedTasks() async throws {
        let off = MemberID(rawValue: "off"), alias = MemberID(rawValue: "alias")
        try await open { state in
            state.settings.language = .english
            var disabled = MemberCard(agent: off, executor: .codex)
            disabled.enabled = false
            state.members += [disabled, MemberCard(agent: alias, executor: .claude)]
            state.projectFlows[0].members += [off, alias]
        }
        XCTAssertEqual(wait["canHandOver"] as? Bool, true)
        XCTAssertEqual(offer["candidates"] as? [String], [target])
        let ticket = try XCTUnwrap(offer["ticket"] as? String)
        for other in [off, alias] {
            let text = try await refuse(answer(ticket: ticket, to: other.rawValue), "handoffUnavailable")
            XCTAssertTrue(text.contains("cannot take over"), text)
        }
        let input = answer(ticket: ticket.lowercased()) // System.Text.Json writes lowercase GUIDs.
        try await bench.project("handOver", input)
        XCTAssertFalse(flow.plan!.tasks.contains { $0.roundKey == "r1" && $0.member == .claude })
        try await bench.refused("handOver", input, code: "handoffChanged")
        try await bench.wait("replacement contacted") { !bench.runner.calls.isEmpty }
        XCTAssertTrue(bench.runner.calls.allSatisfy { $0.agent == .codex })
    }

    private func unavailable(_ change: (inout SavedState) -> Void) async throws {
        try await open(change: change)
        XCTAssertEqual(wait["canHandOver"] as? Bool, false)
        XCTAssertEqual(offer["candidates"] as? [String], [])
        try await refuse(answer(ticket: try XCTUnwrap(offer["ticket"] as? String)), "handoffUnavailable")
        let message = try await refuse(answer(), "handoffUnavailable")
        XCTAssertTrue(message.contains("接手"), message)
    }

    func testASecondQuotaWaitDoesNotOfferOrDispatch() async throws {
        try await unavailable { state in
            state.projectFlows[0].quotaWaits.append(FlowQuotaWait(agent: .codex, stage: "複核", message: ""))
        }
    }

    func testADisabledMemberCannotTakeOver() async throws {
        try await unavailable { state in
            let index = state.members.firstIndex { $0.agent == .codex }!
            state.members[index].enabled = false
        }
    }

    func testAnotherNameForTheSameAccountCannotTakeOver() async throws {
        try await unavailable { state in
            let index = state.members.firstIndex { $0.agent == .codex }!
            state.members[index].executor = .claude
        }
    }

    func testFreshQuotaIsReadWithoutQueryingOrCreatingWaitsFromThePage() async throws {
        let reader = MadeUpQuotas { program in
            AccountQuota(agent: program, windows: QuotaProjection.codex(["rateLimits": ["primary": ["usedPercent": 100]]]))
        }
        try await open(quota: reader)
        let original = answer(ticket: try XCTUnwrap(offer["ticket"] as? String))
        XCTAssertTrue(reader.questions.isEmpty)
        _ = await bench.host.quotas.queryForRecovery(.codex, settings: bench.host.archive.settings)
        try await refuse(original, "handoffUnavailable")
        try await bench.wait("quota reflected") { self.wait["canHandOver"] as? Bool == false }
        XCTAssertEqual(offer["candidates"] as? [String], [])
        XCTAssertEqual(reader.questions, [.codex])
        XCTAssertEqual(flow.quotaWaits.map(\.agent), [.claude])
    }

    /// Hold a real host command and a card at the instant the sample was still
    /// blocking the third account. Submission uses the current clock, without
    /// waiting 15 minutes or manufacturing a quota refresh or a redraw.
    private func datedCard(reset: Bool, previousWait: Bool = false) async throws -> (HostCommands, String, MemberID) {
        let other = MemberID(rawValue: "other")
        let shownAt = Date.now.addingTimeInterval(reset ? -120 : -960)
        let reader = MadeUpQuotas { program in
            var window: [String: Any] = ["usedPercent": 100]
            if reset { window["resetsAt"] = shownAt.addingTimeInterval(60).timeIntervalSince1970 }
            return AccountQuota(agent: program, checkedAt: shownAt,
                                windows: QuotaProjection.codex(["rateLimits": ["primary": window]]))
        }
        try await open(quota: reader) { state in
            state.members.append(MemberCard(agent: other, executor: .antigravity))
            state.projectFlows[0].members.append(other)
        }
        let sample = await bench.host.quotas.queryForRecovery(.antigravity, settings: bench.host.archive.settings)
        XCTAssertTrue(QuotaSignal.blocks(sample, now: shownAt))
        XCTAssertFalse(QuotaSignal.blocks(sample))
        let commands = HostCommands()
        let offers = ProjectTaskOffers(door: ProjectDoor(host: bench.host, reports: HostReports()))
        offers.add(to: commands)
        var previous: ProjectTaskOffers.Offer?
        if previousWait {
            var earlier = flow
            earlier.quotaWaits.append(FlowQuotaWait(agent: other, stage: "review", message: ""))
            previous = try XCTUnwrap(offers.offers(earlier, key: id, at: shownAt)[.claude])
        }
        let button = try XCTUnwrap(offers.offers(flow, key: id, at: shownAt)[.claude])
        if let previous { XCTAssertEqual(previous, button) }
        XCTAssertEqual(button.candidates, [.codex])
        XCTAssertEqual(reader.questions, [.antigravity])
        return (commands, button.ticket.uuidString, other)
    }

    private func handOver(_ commands: HostCommands, ticket: String?, to: MemberID = .codex) throws {
        guard case .now(let call) = commands.handler(for: "projects.handOver") else {
            return XCTFail("Missing project handoff handler")
        }
        var input = answer(ticket: ticket, to: to.rawValue)
        input["project"] = id
        _ = try call(JSONSerialization.data(withJSONObject: ["with": input]))
    }

    func testAnotherMembersResetDoesNotInvalidateAnOfferedReplacement() async throws {
        let (commands, ticket, other) = try await datedCard(reset: true)
        let original = flow
        XCTAssertThrowsError(try handOver(commands, ticket: ticket, to: other)) {
            XCTAssertEqual(($0 as? HostError)?.code, "handoffUnavailable")
        }
        XCTAssertTrue(flow == original)
        XCTAssertEqual(bench.runner.reservations, 0)
        try handOver(commands, ticket: ticket)
        XCTAssertTrue(ProjectTaskOffers.transferred(original, from: .claude, to: .codex, in: bench.host.archive))
        XCTAssertThrowsError(try handOver(commands, ticket: ticket)) {
            XCTAssertEqual(($0 as? HostError)?.code, "handoffChanged")
        }
        try await bench.wait("only the original replacement") { !bench.runner.calls.isEmpty }
        XCTAssertTrue(bench.runner.calls.allSatisfy { $0.agent == .codex })
    }

    func testAnotherMembersExpiredSampleDoesNotInvalidateAnOfferedReplacement() async throws {
        let (commands, ticket, _) = try await datedCard(reset: false)
        try handOver(commands, ticket: ticket)
        try await bench.wait("replacement after sample expiry") { !bench.runner.calls.isEmpty }
        XCTAssertTrue(bench.runner.calls.allSatisfy { $0.agent == .codex })
    }

    func testUnticketedCallerCanStillChooseTheOriginallyOfferedMemberAfterAReset() async throws {
        let (commands, _, _) = try await datedCard(reset: true)
        try handOver(commands, ticket: nil)
        try await bench.wait("legacy handoff after reset") { !bench.runner.calls.isEmpty }
        XCTAssertTrue(bench.runner.calls.allSatisfy { $0.agent == .codex })
    }

    func testAnUnchangedButtonUsesTheLastRenderedProjectAfterAnotherWaitClears() async throws {
        let (commands, ticket, _) = try await datedCard(reset: true, previousWait: true)
        try handOver(commands, ticket: ticket)
        try await bench.wait("handoff after a redraw and a reset") { !bench.runner.calls.isEmpty }
        XCTAssertTrue(bench.runner.calls.allSatisfy { $0.agent == .codex })
    }

    func testAnUnrelatedResetCannotAuthorizeADifferentTask() async throws {
        let (commands, ticket, _) = try await datedCard(reset: true)
        flow.plan!.tasks[0].id = UUID()
        let changed = flow
        for supplied in [ticket, nil] {
            XCTAssertThrowsError(try handOver(commands, ticket: supplied)) {
                XCTAssertEqual(($0 as? HostError)?.code, "handoffChanged")
            }
        }
        XCTAssertTrue(flow == changed)
        XCTAssertEqual(bench.runner.reservations, 0)
    }

    func testTheNextWaitRoundOrTaskCannotReuseTheTicket() async throws {
        try await open()
        for change in ["wait", "round", "task", "pause", "status"] {
            let ticket = try XCTUnwrap(offer["ticket"] as? String)
            switch change {
            case "wait": flow.quotaWaits[0].id = UUID()
            case "round": flow.plan!.rounds[0].id = UUID()
            case "task": flow.plan!.tasks[0].id = UUID()
            case "pause": flow.paused.toggle()
            default: flow.plan!.rounds[0].status = .checking
            }
            try await refuse(answer(ticket: ticket))
            try await bench.wait("replaced \(change)") {
                guard let next = self.offer["ticket"] as? String else { return false }
                return next != ticket
            }
            try await refuse(answer(ticket: ticket))
            try await refuse(answer())
        }
    }

    func testAClosedPageAndAWithdrawnWaitCannotTransferOrDelegateWriting() async throws {
        try await open { $0.settings.language = .english }
        let ticket = try XCTUnwrap(offer["ticket"] as? String)
        try await bench.open(id)
        let text = try await refuse(answer(ticket: ticket))
        XCTAssertTrue(text.contains("changed"), text)
        let current = try XCTUnwrap(offer["ticket"] as? String)
        flow.quotaWaits.removeAll()
        try await refuse(answer(ticket: current))
        try await bench.wait("no quota card") { self.bench.objects("waits").isEmpty }
        try await refuse(answer())
    }

    func testPreviousTaskCannotBecomeARequestForAReport() async throws {
        try await open()
        let task = answer(ticket: try XCTUnwrap(offer["ticket"] as? String))
        var next = flow
        next.plan!.rounds[0].status = .checking
        for index in 0..<3 { next.plan!.tasks[index].status = .done }
        flow = next
        try await bench.wait("only a report remains") { self.wait["writing"] is [String: Any] }
        try await refuse(task)
        XCTAssertNil(wait["handoff"])
        XCTAssertEqual(wait["canHandOver"] as? Bool, false)
    }

    func testOnePageClosingKeepsTheOtherPagesUnchangedTicketValid() async throws {
        try await open()
        let original = try XCTUnwrap(offer["ticket"] as? String)
        let board = ["view": "projects", "key": id + "/board"]
        try await bench.call("open", board)
        try await bench.wait("second page") { self.offer["ticket"] as? String != original }
        let second = try XCTUnwrap(offer["ticket"] as? String)
        try await bench.call("close", board)
        try await refuse(answer(ticket: second))
        flow.calls += 1
        try await bench.wait("unrelated redraw") { self.bench.object("project")["calls"] as? Int == self.flow.calls }
        try await bench.project("handOver", answer(ticket: original))
        try await bench.wait("original request accepted") { !bench.runner.calls.isEmpty }
        XCTAssertTrue(bench.runner.calls.allSatisfy { $0.agent == .codex })
    }

    func testClosingTheLastPageInvalidatesUnticketedQuotaCommands() async throws {
        try await open()
        XCTAssertNotNil(offer["ticket"])
        try await bench.call("close", ["view": "projects", "key": id])
        let message = try await refuse(answer())
        XCTAssertTrue(message.contains("接手條件已改變"), message)
    }

    func testTicketCannotBeUsedInAnotherProjectWithTheSameWaitAndTasks() async throws {
        try await open()
        var request = answer(ticket: try XCTUnwrap(offer["ticket"] as? String))
        var other = flow
        other.id = ProjectStates.menuID
        bench.host.state.archive.projectFlows[1] = other
        request["project"] = other.id.uuidString
        try await refuse(request)
        XCTAssertTrue(bench.host.archive.projectFlows[1] == other)
    }

    func testEveryOfferedTaskMustReachTheNamedReplacementByID() async throws {
        try await open { state in
            ProjectStates.update(&state.projectFlows[0], ProjectStates.page) { $0.member = .claude }
        }
        var result = bench.host.archive
        func transferred() -> Bool {
            ProjectTaskOffers.transferred(flow, from: .claude, to: .codex, in: result)
        }
        XCTAssertFalse(transferred())
        ProjectStates.update(&result.projectFlows[0], ProjectStates.layout) { $0.member = .codex }
        XCTAssertFalse(transferred(), "Only one task was assigned")
        ProjectStates.update(&result.projectFlows[0], ProjectStates.hours) { $0.member = MemberID(rawValue: "other") }
        XCTAssertFalse(transferred(), "The second task went to a different member")
        ProjectStates.update(&result.projectFlows[0], ProjectStates.hours) { $0.member = .codex }
        XCTAssertTrue(transferred(), "The next round stays with the original member")
        result.projectFlows[0].plan!.tasks.reverse()
        XCTAssertTrue(transferred(), "The same tasks may be listed in a different order")
    }

    func testARefusalByTheCoordinatorCannotBeReportedAsSuccess() async throws {
        // No wait on the task owner: core offers manual assignment, but its
        // final dispatch check still excludes a replacement with a quota wait.
        try await open { state in
            state.projectFlows[0].quotaWaits = [FlowQuotaWait(agent: .codex, stage: "複核", message: "")]
            ProjectStates.update(&state.projectFlows[0], ProjectStates.layout) {
                $0.status = .failed
                $0.failedAt = .running
            }
        }
        try await refuse(answer(), "notCarriedOut")
    }

    func testAnOrdinaryFailureCanStillBeAssignedWithoutAQuotaCard() async throws {
        try await open { state in
            state.projectFlows[0].quotaWaits = []
            ProjectStates.update(&state.projectFlows[0], ProjectStates.layout) {
                $0.status = .failed
                $0.failedAt = .running
            }
        }
        XCTAssertTrue(wait.isEmpty)
        try await bench.call("close", ["view": "projects", "key": id])
        try await bench.project("handOver", answer())
        try await bench.wait("manual replacement") { !bench.runner.calls.isEmpty }
        XCTAssertTrue(bench.runner.calls.allSatisfy { $0.agent == .codex })
        XCTAssertTrue(flow.plan!.tasks(in: flow.activeRound!).allSatisfy { $0.member == .codex })
    }
}
