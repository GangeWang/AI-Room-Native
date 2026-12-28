#if os(Windows)
import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// Exercise the Windows host's real state file and dispatch boundary. DeskRunner
/// records runDetailed separately from reserve, without starting any program.
@MainActor
final class WindowsProjectSaveTests: XCTestCase {
    private let note = "只更換合成首頁配色，保留菜單內容"
    private let revised = """
    {"objective":"合成暖色版","scope":"首頁","deliverables":["首頁"],"acceptance":["文字易讀"],
     "rounds":[{"key":"r1","title":"首頁","goal":"先做首頁"},{"key":"r2","title":"菜單","goal":"接資料"}],
     "tasks":[{"key":"t1","round":"r1","title":"版面","member":"claude","goal":"做版面","files":["index.html"]},
              {"key":"t2","round":"r1","title":"資料","member":"codex","goal":"整理資料","files":["menu.json"]},
              {"key":"t3","round":"r2","title":"菜單頁","member":"codex","goal":"排菜單","files":["menu.html"]}]}
    """

    private func makeBench(_ step: FlowStep = .plan) async throws -> ProjectBench {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var sample = ProjectStates.state(step, folder: site.path)
        sample.projectFlows.removeLast()
        sample.rooms.removeLast()
        let b = try await ProjectBench(sample, key: ProjectStates.siteID.uuidString)
        b.host.state.archive.projectFlows[0].folder = b.site.path
        b.host.state.archive.rooms[0].readFolder = b.site.path
        do { try b.host.state.saveArchive() }
        catch { b.close(); throw error }
        XCTAssertTrue(b.host.state.storageAvailable)
        XCTAssertFalse(b.host.state.lastSaveFailed)
        return b
    }

    // Do not toggle storageAvailable. The real file replacement must fail.
    private func obstruct(_ b: ProjectBench) throws -> () throws -> Void {
        let path = b.data.appendingPathComponent("state.aesgcm")
        let held = b.root.appendingPathComponent("held-state")
        let obstacle = b.root.appendingPathComponent("obstacle")
        try FileManager.default.moveItem(at: path, to: held)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        return {
            try FileManager.default.moveItem(at: path, to: obstacle)
            try FileManager.default.moveItem(at: held, to: path)
        }
    }

    private func expectNoDispatch(_ command: String, on b: ProjectBench, input: [String: Any]? = nil, code: String = "notCarriedOut") async throws {
        let prior = b.host.archive
        let before = b.runner.calls.count
        let reserved = b.runner.reservations
        var refusal: HostError?
        do { try await b.project(command, input ?? ["note": note]) }
        catch let error as HostError { refusal = error }
        try await b.wait("dispatch or idle") { b.runner.calls.count > before || !b.host.activity.flowRunning }
        let calls = b.runner.calls
        let trace = "\(command) refusal=\(refusal?.code ?? "none") lastSaveFailed=\(b.host.state.lastSaveFailed) "
            + "reserve=\(b.runner.reservations - reserved) runDetailed=\(calls.count - before) "
            + "containsRequest=\(calls.dropFirst(before).contains { $0.prompt.contains(note) })"
        // Drain an unexpected call before reporting failures on the unfixed host.
        if calls.count > before {
            b.host.projectFlow.stop()
            try await b.wait("unexpected dispatch settled") { !b.host.activity.flowRunning }
        }
        XCTAssertTrue(b.host.state.lastSaveFailed, trace)
        XCTAssertEqual(refusal?.code, code, trace)
        XCTAssertFalse(refusal?.message.isEmpty ?? true, trace)
        XCTAssertEqual(b.runner.reservations, reserved, trace)
        XCTAssertEqual(calls.count, before, trace)
        XCTAssertTrue(b.host.archive.projectFlows == prior.projectFlows, "No unsaved decision may become the next step. " + trace)
        XCTAssertTrue(b.host.archive.rooms == prior.rooms, "No orphaned decision card. " + trace)
    }

    func testOtherOwnerDecisionsDoNotStartWorkOrLeaveMeetingEntriesAfterAWriteFailure() async throws {
        let cases: [(String, FlowStep, [String: Any])] = [
            ("chooseLead", .discussion, ["member": MemberID.claude.rawValue]),
            ("confirmPlan", .plan, ["level": "fast", "note": note]),
            ("startRound", .executing, ["note": note]),
            ("return", .acceptance, ["note": note])
        ]
        for (command, step, arguments) in cases {
            let b: ProjectBench
            if step == .acceptance {
                b = try await ProjectAcceptanceTests.waitingForTheOwner()
            } else {
                b = try await makeBench(step)
            }
            defer { b.close() }
            b.host.state.archive.projectFlows[0].maxParallel = 1
            try b.host.state.saveArchive()
            let prior = b.host.archive
            let restore = try obstruct(b)
            try await expectNoDispatch(command, on: b, input: arguments)
            try restore()
            try b.host.state.saveArchive()
            let disk = try XCTUnwrap(b.host.state.persistence).load()
            XCTAssertTrue(disk.projectFlows == prior.projectFlows, command)
            XCTAssertTrue(disk.rooms == prior.rooms, command)
            XCTAssertTrue(b.runner.calls.isEmpty, command)
        }
    }

    /// A failed edit may neither cancel the running member nor leak into their next prompt.
    func testUnsavedTaskAndSupplementLeaveTheInFlightMemberAlone() async throws {
        let b = try await makeBench()
        defer { b.runner.answer(.failure(NativeCLIError.cancelled)); b.close() }
        b.host.state.archive.projectFlows[0].maxParallel = 1
        try await b.project("confirmPlan", ["level": "fast", "note": ""])
        try await b.wait("first task entered") { b.runner.calls.count == 1 }
        let member = try XCTUnwrap(b.runner.calls.first?.agent)
        let name = try XCTUnwrap(b.host.archive.members.first { $0.agent == member }?.name)
        let before = b.host.archive
        let reserved = b.runner.reservations
        let restore = try obstruct(b)
        for purpose in ["task", "supplement"] {
            let input = ["text": "@\(name) \(note)", "purpose": purpose]
            try await b.refused("send", input, code: "notCarriedOut")
            XCTAssertTrue(b.host.state.lastSaveFailed, purpose)
            XCTAssertEqual(b.runner.calls.count, 1, purpose)
            XCTAssertEqual(b.runner.reservations, reserved, purpose)
            XCTAssertTrue(b.host.activity.flowRunning, "Do not stop existing work: \(purpose)")
            XCTAssertTrue(b.host.archive.projectFlows == before.projectFlows, purpose)
            XCTAssertTrue(b.host.archive.rooms == before.rooms, purpose)
        }
        try restore()
        try b.host.state.saveArchive()
        let disk = try XCTUnwrap(b.host.state.persistence).load()
        XCTAssertTrue(disk.projectFlows == before.projectFlows)
        guard b.host.activity.flowRunning, b.host.archive.projectFlows == before.projectFlows else {
            b.host.projectFlow.stop()
            try await b.wait("unexpected edit settled") { !b.host.activity.flowRunning }
            return
        }
        try await b.project("send", ["text": "@\(name) \(note)", "purpose": "supplement"])
        let saved = try XCTUnwrap(b.host.state.persistence).load()
        XCTAssertEqual(saved.projectFlows[0].plan?.tasks.flatMap(\.supplements), [note])
        XCTAssertEqual(b.runner.calls.count, 1)
        b.host.projectFlow.stop()
        try await b.wait("stopped explicitly") { !b.host.activity.flowRunning }
    }

    private func failedAction(_ b: ProjectBench, _ command: String, _ input: [String: Any] = [:]) async throws {
        b.host.state.archive.projectFlows[0].maxParallel = 1
        b.host.state.archive.rooms[0].readFolder = b.site.path
        try b.host.state.saveArchive()
        let before = b.host.archive
        let restore = try obstruct(b)
        try await expectNoDispatch(command, on: b, input: input, code: command == "send" ? "notCarriedOut" : "failed")
        try restore()
        try b.host.state.saveArchive()
        let disk = try XCTUnwrap(b.host.state.persistence).load()
        XCTAssertTrue(disk.projectFlows == before.projectFlows, command)
        XCTAssertTrue(disk.rooms == before.rooms, command)
        XCTAssertTrue(b.runner.calls.isEmpty, command)
    }

    func testAddingATaskCannotReopenAnAwaitingRoundUntilTheRequestIsSaved() async throws {
        let b = try await ProjectAcceptanceTests.waitingForTheOwner()
        defer { b.runner.answer(.failure(NativeCLIError.cancelled)); b.close() }
        let input = ["text": "@Codex \(note)", "purpose": "task"]
        try await failedAction(b, "send", input)
        guard b.runner.calls.isEmpty else { return }
        try await b.project("send", input)
        try await b.wait("explicit add task") { !b.runner.calls.isEmpty || !b.host.activity.flowRunning }
        XCTAssertEqual(b.runner.calls.count, 1)
        XCTAssertEqual(b.runner.calls.first?.agent, .codex)
        XCTAssertTrue(b.runner.calls.first?.prompt.contains(note) == true)
        b.host.projectFlow.stop()
        try await b.wait("new task stopped") { !b.host.activity.flowRunning }
    }

    func testAppliedLastRoundWaitsForConfirmedSaveAndExplicitSummaryWithoutReapplying() async throws {
        let b = try await ProjectAcceptanceTests.waitingForTheOwner()
        defer { b.runner.answer(.failure(NativeCLIError.cancelled)); b.close() }
        b.host.state.archive.projectFlows[0].plan!.rounds.removeLast()
        try b.host.state.saveArchive()
        let store = try XCTUnwrap(b.host.state.persistence)
        let flow = b.host.archive.projectFlows[0]
        let round = try XCTUnwrap(flow.activeRound?.id)
        let workspace = try ProjectWorkspace(root: store.root, flowID: flow.id)
        let changes = try await b.project("changes")
        let original = b.site.appendingPathComponent("index.html")
        let restore = try obstruct(b)
        XCTAssertFalse(b.host.state.lastSaveFailed)
        let message = try await b.refused("accept", ["files": changes], code: "failed")
        XCTAssertTrue(message.contains("檔案已套用"), message)
        XCTAssertTrue(message.contains("已保留副本"), message)
        XCTAssertTrue(message.contains("再寫一次總結"), message)
        try await b.wait("no summary dispatched") { !b.host.activity.flowRunning || !b.runner.calls.isEmpty }
        if b.host.activity.flowRunning {
            b.host.projectFlow.stop()
            try await b.wait("unexpected summary stopped") { !b.host.activity.flowRunning }
        }
        XCTAssertTrue(b.host.state.lastSaveFailed)
        XCTAssertEqual(b.runner.reservations, 0)
        XCTAssertEqual(b.runner.calls.count, 0)
        XCTAssertTrue(workspace.hasWholeRound(round))
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "<h1>暖色</h1>")
        XCTAssertTrue(FileManager.default.fileExists(atPath: b.site.appendingPathComponent("menu.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.site.appendingPathComponent("old.css").path))
        XCTAssertTrue(b.host.archive.projectFlows[0].lacksSummary)
        XCTAssertTrue(b.host.archive.projectFlows[0].canContinue)
        guard b.runner.calls.isEmpty else { return }

        // Retrying the save can never mean "apply these files again".
        try Data("owner edit".utf8).write(to: original)
        try await b.refused("accept", ["files": changes], code: "otherStep")
        try await b.refused("resume", code: "failed")
        XCTAssertTrue(b.runner.calls.isEmpty)
        try restore()
        XCTAssertEqual(try store.load().projectFlows[0].activeRound?.status, .awaitingAcceptance)
        try b.host.state.saveArchive()
        XCTAssertTrue(try store.load().projectFlows[0].lacksSummary)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "owner edit")
        XCTAssertEqual(b.runner.reservations, 0)

        try await b.project("resume")
        try await b.answer("Summary after recovery", call: 1)
        try await b.wait("summary written once") { !b.host.activity.flowRunning }
        XCTAssertEqual(b.runner.calls.count, 1)
        XCTAssertEqual(b.runner.reservations, 1)
        XCTAssertEqual(try store.load().projectFlows[0].completionReport, "Summary after recovery")
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "owner edit")
    }

    func testExplicitSummaryRetrySavesTheAppliedRoundBeforeCallingTheLead() async throws {
        let b = try await ProjectAcceptanceTests.waitingForTheOwner()
        defer { b.runner.answer(.failure(NativeCLIError.cancelled)); b.close() }
        b.host.state.archive.settings.language = .english
        b.host.state.archive.projectFlows[0].plan!.rounds.removeLast()
        try b.host.state.saveArchive()
        let changes = try await b.project("changes")
        let restore = try obstruct(b)
        let message = try await b.refused("accept", ["files": changes], code: "failed")
        XCTAssertTrue(message.contains("Write the summary again"), message)
        XCTAssertTrue(b.runner.calls.isEmpty)
        try restore()
        let store = try XCTUnwrap(b.host.state.persistence)
        XCTAssertEqual(try store.load().projectFlows[0].activeRound?.status, .awaitingAcceptance)

        // The actual WinUI button sends resume, without a separate "save" command.
        try await b.project("resume")
        try await b.wait("summary requested") { !b.runner.calls.isEmpty }
        XCTAssertFalse(b.host.state.lastSaveFailed)
        XCTAssertTrue(try store.load().projectFlows[0].lacksSummary)
        try await b.answer("Recovered", call: 1)
        try await b.wait("complete") { !b.host.activity.flowRunning }
        XCTAssertEqual(try store.load().projectFlows[0].completionReport, "Recovered")
        XCTAssertEqual(b.runner.calls.count, 1)
    }

    func testAppliedEarlierRoundReportsSaveFailureAndKeepsNextRoundPending() async throws {
        let b = try await ProjectAcceptanceTests.waitingForTheOwner()
        defer { b.close() }
        b.host.state.archive.settings.language = .english
        let changes = try await b.project("changes")
        let restore = try obstruct(b)
        let message = try await b.refused("accept", ["files": changes], code: "failed")
        XCTAssertTrue(message.contains("files were applied"), message)
        XCTAssertTrue(message.contains("Fix the storage problem"), message)
        XCTAssertFalse(message.contains("summary"), message)
        XCTAssertTrue(b.host.state.lastSaveFailed)
        XCTAssertEqual(b.host.archive.projectFlows[0].currentRound, 1)
        XCTAssertEqual(b.host.archive.projectFlows[0].plan?.rounds.first?.status, .accepted)
        XCTAssertEqual(b.runner.reservations, 0)
        try restore()
        try b.host.state.saveArchive()
        let saved = try XCTUnwrap(b.host.state.persistence).load()
        XCTAssertEqual(saved.projectFlows[0].currentRound, 1)
        XCTAssertEqual(saved.projectFlows[0].plan?.rounds.first?.status, .accepted)
        XCTAssertEqual(b.runner.calls.count, 0)
    }

    func testUnstoredResumeNeverStartsANewCallAtAnyResumePoint() async throws {
        for point in ["executing", "checking", "openTasks", "summary"] {
            let b = try await ProjectAcceptanceTests.waitingForTheOwner()
            defer { b.close() }
            var flow = b.host.archive.projectFlows[0]
            flow.paused = true
            switch point {
            case "summary":
                flow.plan!.rounds.removeLast()
                flow.plan!.rounds[0].status = .accepted
            case "openTasks":
                flow.plan!.tasks[0].status = .pending
            case "checking":
                flow.step = .executing
                flow.plan!.rounds[0].status = .checking
            default:
                flow.step = .executing
                flow.plan!.rounds[0].status = .executing
                flow.plan!.tasks[0].status = .failed
                flow.plan!.tasks[0].failedAt = .running
            }
            XCTAssertTrue(flow.canContinue, point)
            b.host.state.archive.projectFlows[0] = flow
            try await failedAction(b, "resume")
        }
    }

    func testUnstoredRulingCannotChangeTheDisputeOrDispatchAnotherTask() async throws {
        let b = try await makeBench(.executing)
        defer { b.close() }
        var flow = b.host.archive.projectFlows[0]
        flow.plan!.rounds[0].status = .executing
        ProjectStates.update(&flow, ProjectStates.layout) {
            $0.status = .disputed
            $0.returns = 1
            $0.openFindings = [FlowFinding(id: "f1", severity: "重要", location: "index.html", request: "改")]
            $0.disputes = [FlowDispute(findingID: "f1", reason: "不用改")]
        }
        b.host.state.archive.projectFlows[0] = flow
        try await failedAction(b, "rule", ["task": ProjectStates.layout.uuidString, "verdicts": ["f1": "review"]])
    }

    func testUnstoredHandoverCannotChangeOwnershipOrAssignNewWork() async throws {
        let b = try await makeBench(.executing)
        defer { b.close() }
        var flow = b.host.archive.projectFlows[0]
        flow.paused = true
        flow.plan!.rounds[0].status = .executing
        flow.quotaWaits = [FlowQuotaWait(agent: .claude, stage: "合成任務", resetAt: ProjectStates.at(180), message: "")]
        b.host.state.archive.projectFlows[0] = flow
        // Wait for the real button so the request reaches the obstructed save.
        try await b.wait("replacement offered") { b.objects("waits").first?["canHandOver"] as? Bool == true }
        let offer = try XCTUnwrap(b.objects("waits").first?["handoff"] as? [String: Any])
        let ticket = try XCTUnwrap(offer["ticket"] as? String)
        try await failedAction(b, "handOver", ["from": MemberID.claude.rawValue, "to": MemberID.codex.rawValue, "ticket": ticket])
    }

    func testProjectMeetingKeepsTheOwnersQuestionUntilSavedBeforeTalking() async throws {
        let b = try await makeBench(.discussion)
        defer { b.runner.answer(.failure(NativeCLIError.cancelled)); b.close() }
        let input = ["text": note, "purpose": "ask"]
        let before = b.host.archive
        let restore = try obstruct(b)
        var refusal: HostError?
        do { try await b.project("send", input) }
        catch let error as HostError { refusal = error }
        // Meeting work uses roomRunning, independently of flowRunning.
        try await b.wait("meeting dispatch or idle") { !b.runner.calls.isEmpty || !b.host.roomRunning }
        let calls = b.runner.calls
        let trace = "meeting refusal=\(refusal?.code ?? "none") lastSaveFailed=\(b.host.state.lastSaveFailed) "
            + "reserve=\(b.runner.reservations) runDetailed=\(calls.count) "
            + "containsQuestion=\(calls.contains { $0.prompt.contains(note) })"
        if b.host.roomRunning {
            b.host.lounge.stop()
            try await b.wait("unexpected meeting stopped") { !b.host.roomRunning }
        }
        XCTAssertFalse(refusal?.message.isEmpty ?? true, trace)
        XCTAssertTrue(b.host.state.lastSaveFailed, trace)
        XCTAssertEqual(b.runner.reservations, 0, trace)
        XCTAssertTrue(calls.isEmpty, trace)
        XCTAssertTrue(b.host.archive.rooms == before.rooms, trace)
        XCTAssertTrue(b.host.archive.projectFlows == before.projectFlows, trace)
        try restore()
        try b.host.state.saveArchive()
        let store = try XCTUnwrap(b.host.state.persistence)
        XCTAssertTrue(try store.load().rooms == before.rooms)
        XCTAssertTrue(b.runner.calls.isEmpty)
        guard calls.isEmpty else { return }
        try await b.project("send", input)
        try await b.wait("explicit question started") { !b.runner.calls.isEmpty || !b.host.roomRunning }
        XCTAssertEqual(b.runner.calls.count, 1)
        XCTAssertTrue(b.runner.calls.first?.prompt.contains(note) == true)
        let accepted = try store.load().rooms[0].entries.filter { $0.body == note && $0.speaker == .user }
        XCTAssertEqual(accepted.count, 1)
        b.host.lounge.stop()
        try await b.wait("meeting stopped explicitly") { !b.host.roomRunning }
    }

    func testFirstActualWriteFailureRefusesBeforeRunnerAndAllowsExplicitResubmit() async throws {
        let b = try await makeBench()
        defer { b.close() }
        let restore = try obstruct(b)
        XCTAssertFalse(b.host.state.lastSaveFailed)
        try await expectNoDispatch("changePlan", on: b)
        try restore()
        let store = try XCTUnwrap(b.host.state.persistence)
        XCTAssertNil(try store.load().projectFlows.first?.pendingPlanChange)
        try b.host.state.saveArchive()
        XCTAssertFalse(b.host.state.lastSaveFailed)
        XCTAssertTrue(b.runner.calls.isEmpty, "Retrying storage alone must not replay the request.")
        guard b.runner.calls.isEmpty else { return }
        try await b.project("changePlan", ["note": note])
        try await b.answer(revised, call: 1)
        try await b.wait("explicit resubmit") { !b.host.activity.flowRunning }
        XCTAssertEqual(b.runner.calls.count, 1)
        XCTAssertEqual(try store.load().projectFlows.first?.plan?.version, 2)
        XCTAssertEqual(b.host.archive.projectFlows[0].planRequests, [note])
    }

    func testPreviouslyFailedWriteDoesNotDispatchPendingRetryWhileBlocked() async throws {
        let b = try await makeBench()
        defer { b.close() }
        try await b.project("changePlan", ["note": note])
        try await b.answer("not a plan", call: 1)
        try await b.wait("retry offered") { !b.host.activity.flowRunning }
        XCTAssertEqual(b.host.archive.projectFlows.first?.pendingPlanChange, note)
        let restore = try obstruct(b)
        XCTAssertFalse(b.host.state.persistConfirmed())
        XCTAssertTrue(b.host.state.lastSaveFailed)
        try await expectNoDispatch("retryPlanChange", on: b)
        try restore()
        try b.host.state.saveArchive()
        XCTAssertFalse(b.host.state.lastSaveFailed)
        XCTAssertEqual(b.runner.calls.count, 1)
        XCTAssertEqual(b.host.archive.projectFlows.first?.pendingPlanChange, note)
        guard b.runner.calls.count == 1 else { return }
        try await b.project("retryPlanChange", ["note": note])
        try await b.answer(revised, call: 2)
        try await b.wait("explicit retry") { !b.host.activity.flowRunning }
        XCTAssertEqual(b.runner.calls.count, 2)
        XCTAssertNil(b.host.archive.projectFlows.first?.pendingPlanChange)
        XCTAssertEqual(b.host.archive.projectFlows[0].planRequests, [note])
    }

    func testFailureAfterDispatchKeepsResultForSaveRetryWithoutResending() async throws {
        let b = try await makeBench()
        defer { b.runner.answer(.failure(NativeCLIError.cancelled)); b.close() }
        let store = try XCTUnwrap(b.host.state.persistence)
        try await b.project("changePlan", ["note": note])
        try await b.wait("runner entered") { b.runner.calls.count == 1 }
        XCTAssertTrue(b.runner.calls[0].prompt.contains(note))
        XCTAssertEqual(try store.load().projectFlows.first?.pendingPlanChange, note)
        try await b.refused("retryPlanChange", ["note": note], code: "running")
        let restore = try obstruct(b)
        try await b.answer(revised, call: 1)
        try await b.wait("result in memory") { !b.host.activity.flowRunning }
        XCTAssertTrue(b.host.state.lastSaveFailed)
        XCTAssertEqual(b.host.archive.projectFlows.first?.plan?.version, 2)
        XCTAssertNil(b.host.archive.projectFlows.first?.pendingPlanChange)
        try restore()
        XCTAssertEqual(try store.load().projectFlows.first?.pendingPlanChange, note)
        try b.host.state.saveArchive()
        XCTAssertFalse(b.host.state.lastSaveFailed)
        let saved = try store.load()
        XCTAssertEqual(saved.projectFlows.first?.plan?.version, 2)
        XCTAssertNil(saved.projectFlows.first?.pendingPlanChange)
        try await b.refused("retryPlanChange", ["note": note], code: "otherStep")
        XCTAssertEqual(b.runner.calls.count, 1)
    }
}
#endif
