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

    private func expectNoDispatch(_ command: String, on b: ProjectBench, input: [String: Any]? = nil) async throws {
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
        XCTAssertEqual(refusal?.code, "notCarriedOut", trace)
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
