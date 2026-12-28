import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// Records of the earlier project page: every step they can still take, and what is refused.
@MainActor
final class OlderProjectsTests: XCTestCase {
    private var bench: ProjectBench!
    override func tearDown() async throws { bench?.close() }

    private static let claude = MemberID.claude.rawValue

    private func open(_ record: ProjectRecord, workflow: TeamProjectWorkflow? = nil) async throws {
        var state = SampleTestCase.empty()
        state.projects = [record]
        state.teamWorkflows = workflow.map { [$0] } ?? []
        bench = try await ProjectBench(state, key: "older")
    }
    private func old(_ name: String, _ with: [String: Any] = [:]) async throws -> Any { try await bench.project("older." + name, with) }
    private var step: String? { bench.object("workflow")["step"] as? String }
    private var phase: String? { bench.object("older")["phase"] as? String }

    func testARecordGoesFromItsFormToTheOwnersFolder() async throws {
        bench = try await ProjectBench(SampleTestCase.empty(), key: "older")
        XCTAssertNil(bench.value("older"))
        try await bench.refused("older.create", ["title": " ", "folder": bench.site.path], code: "failed")
        _ = try await old("create", ["title": "海報", "folder": bench.site.path])
        try await bench.wait("record") { step == "discussion" }
        try await bench.refused("older.approve", code: "otherStep")
        try await bench.refused("older.run", code: "otherStep")

        let kept = try await old("setTask", ["text": "做一張海報"]) as? [String: Any]
        XCTAssertEqual(kept?["text"] as? String, "做一張海報")
        try await bench.refused("older.discuss", ["text": String(repeating: "字", count: 3_001)], code: "tooLong")
        _ = try await old("discuss", ["text": "要多大？"])
        try await bench.wait("asked") { bench.runner.calls.count == 1 && bench.value("isRunning") as? Bool == true }
        try await bench.refused("older.chooseLead", ["member": Self.claude], code: "running")
        try await bench.answer("A3", call: 1)
        try await bench.answer("同意", call: 2)
        try await bench.wait("discussed") { bench.value("isRunning") as? Bool == false && (bench.object("workflow")["discussion"] as? [Any])?.count == 3 }

        _ = try await old("chooseLead", ["member": Self.claude])
        _ = try await old("plan")
        try await bench.answer("先畫草稿", call: 3)
        try await bench.wait("plan") { step == "proposal" && bench.value("isRunning") as? Bool == false }
        XCTAssertEqual(bench.object("workflow")["proposal"] as? String, "先畫草稿")

        bench.runner.edits = { try Data("海報".utf8).write(to: $0.appendingPathComponent("poster.txt")) }
        _ = try await old("approve")
        try await bench.answer("畫好了", call: 4)
        try await bench.wait("done") { phase == "reviewing" && bench.object("older")["count"] as? Int == 1 }
        bench.runner.edits = { _ in }
        let sides = try await old("preview", ["path": "poster.txt"]) as? [String: String]
        XCTAssertEqual(sides?["after"], "海報")
        try await bench.refused("older.preview", ["path": "../data"], code: "failed")
        _ = try await old("review")
        try await bench.answer("沒有問題", call: 5)
        try await bench.wait("reviewed") { bench.object("older")["review"] as? String == "沒有問題" && bench.value("isRunning") as? Bool == false }

        try await bench.refused("older.accept", ["files": [[String: Any]]()], code: "filesChanged")
        _ = try await old("accept", ["files": try await old("changes")])
        XCTAssertEqual(try String(contentsOf: bench.site.appendingPathComponent("poster.txt"), encoding: .utf8), "海報")
        try await bench.wait("accepted") { phase == "accepted" && step == "completed" }
        for name in ["reject", "review", "changes"] { try await bench.refused("older." + name, code: "otherStep") }
    }

    func testARunIsStoppedAndSaysSo() async throws {
        try await open(ProjectRecord(title: "海報", originalFolder: "C:/nowhere"))
        try await bench.refused("older.run", code: "failed")
        bench.host.state.archive.projects[0].originalFolder = bench.site.path
        bench.host.state.archive.projects[0].task = "做一張海報"
        try await bench.refused("older.stop", code: "notRunning")
        _ = try await old("run")
        try await bench.wait("at work") { bench.runner.calls.count == 1 && phase == "executing" }
        _ = try await old("stop")
        try await bench.wait("stopped") { phase == "failed" && !(bench.object("older")["report"] as? String ?? "").isEmpty }
        try await bench.refused("older.setTask", ["text": "別的"], code: "otherStep")
    }

    func testARejectedRunGoesBackToItsPlan() async throws {
        let id = SampleTestCase.id(71)
        try await open(ProjectRecord(id: id, title: "海報", originalFolder: "C:/nowhere", task: "畫", phase: .reviewing),
                       workflow: TeamProjectWorkflow(id: id, step: .review, leader: .claude, proposal: "先畫草稿", approved: true))
        _ = try await old("reject")
        try await bench.wait("back") { step == "proposal" && phase == "rejected" }
        XCTAssertEqual(bench.object("workflow")["wasRejected"] as? Bool, true)
    }
}
