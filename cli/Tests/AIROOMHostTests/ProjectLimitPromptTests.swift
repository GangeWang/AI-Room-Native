import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

@MainActor
final class ProjectLimitPromptTests: XCTestCase {
    func testUnknownOwnerIsConfirmedBeforeResumingAndOnlyOnce() async throws {
        let fm = FileManager.default
        let owner = fm.temporaryDirectory.appendingPathComponent("owner-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: owner, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: owner) }
        var flow = ProjectFlow(title: "Interrupted", folder: owner.path, members: [.claude, .codex])
        flow.step = .executing
        flow.paused = true
        flow.lead = .claude
        var round = FlowRound(key: "q", title: "Work", goal: "Goal")
        round.status = .executing
        var first = FlowTask(key: "first", roundKey: round.key, title: "First", member: .claude, goal: "Keep")
        first.status = .done
        var task = FlowTask(key: "task", roundKey: round.key, title: "Second", member: .codex, goal: "Reduce")
        task.status = .running
        flow.plan = FlowPlan(objective: "Test", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [first, task])
        let state = SavedState(settings: NativeSettings(language: .english), projectFlows: [flow])
        let bench = try await ProjectBench(state, key: flow.id.uuidString) { disk in
            let ws = try ProjectWorkspace(root: disk.root, flowID: flow.id)
            let target = try ws.roundFolder(round.id, original: owner.path)
            let work = try ws.taskFolder(task.id, round: round.id)
            try Data("partial".utf8).write(to: target.appendingPathComponent("same.txt"))
            try Data("partial".utf8).write(to: work.appendingPathComponent("same.txt"))
            try Data("new".utf8).write(to: work.appendingPathComponent("next.txt"))
            let prior = target.appendingPathComponent("prior.bin")
            try Data([65]).write(to: prior)
            let handle = try FileHandle(forWritingTo: prior)
            try handle.truncate(atOffset: 256 * 1024 * 1024 - 7)
            try handle.close()
            try Data().write(to: ws.tasks.stageDirectory(task.id).appendingPathComponent("write-back.json"))
        }
        defer { bench.close() }
        let workspace = try ProjectWorkspace(root: bench.data, flowID: flow.id)
        let file = workspace.rounds.workingDirectory(round.id).appendingPathComponent("same.txt")
        func ask() async throws -> String {
            let result = try await bench.project("reviewLimit")
            let prompt = try XCTUnwrap(result as? [String: Any])
            let panel = try XCTUnwrap(prompt["panel"] as? [String: Any])
            XCTAssertEqual(panel["uncertain"] as? Bool, true)
            XCTAssertTrue((panel["title"] as? String)?.contains("interrupted") == true)
            XCTAssertEqual((panel["choices"] as? [String])?.count, 1)
            let path = try XCTUnwrap(panel["backup"] as? String)
            XCTAssertTrue(fm.fileExists(atPath: URL(fileURLWithPath: path).appendingPathComponent("files.json").path))
            return try XCTUnwrap(prompt["number"] as? String)
        }
        func withdraw(_ number: String) -> [String: Any] {
            ["number": number, "action": "withdraw", "indices": [Int]()]
        }
        let canceled = try await ask()
        try await bench.project("cancelLimit", ["number": canceled])
        try await bench.refused("resolveLimit", withdraw(canceled), code: "badCall")
        XCTAssertEqual(try Data(contentsOf: file), Data("partial".utf8))
        // A late answer must not take the place of another outstanding question.
        let current = try await ask()
        XCTAssertNotEqual(current, canceled)
        try await bench.refused("resolveLimit", withdraw(canceled), code: "badCall")
        XCTAssertEqual(try Data(contentsOf: file), Data("partial".utf8))
        try await bench.refused("resolveLimit", withdraw(current), code: "badCall")
        let cancelCheck = try await ask()
        try await bench.project("cancelLimit", ["number": canceled])
        try await bench.project("resolveLimit", withdraw(cancelCheck))
        try await bench.refused("resolveLimit", withdraw(cancelCheck), code: "badCall")
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        let result = try await bench.project("reviewLimit")
        XCTAssertEqual((result as? [String: Any])?["ready"] as? Bool, true)
        try await bench.project("resume")
        try await bench.wait("wait for revised instructions") { !bench.host.activity.flowRunning }
        XCTAssertTrue(bench.runner.calls.isEmpty)
        XCTAssertEqual(bench.host.archive.projectFlows.first?.plan?.tasks.last?.status, .failed)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: owner.path).isEmpty)
    }
}

extension ProjectLimitPromptTests {
    func testInterruptedThirdVersionRequiresTheSpecificCurrentQuestion() async throws {
        let fm = FileManager.default
        let owner = fm.temporaryDirectory.appendingPathComponent("owner-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: owner, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: owner) }
        try Data("A".utf8).write(to: owner.appendingPathComponent("x"))
        var flow = ProjectFlow(title: "Interrupted", folder: owner.path, members: [.claude, .codex])
        flow.step = .executing
        flow.paused = true
        flow.lead = .claude
        var round = FlowRound(key: "q", title: "Work", goal: "Goal")
        round.status = .executing
        var task = FlowTask(key: "revision", roundKey: round.key, title: "Edit", member: .codex, goal: "Update x")
        task.status = .running
        flow.plan = FlowPlan(objective: "Test", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [task])
        let state = SavedState(settings: NativeSettings(language: .english), projectFlows: [flow])
        let bench = try await ProjectBench(state, key: flow.id.uuidString) { disk in
            let ws = try ProjectWorkspace(root: disk.root, flowID: flow.id)
            let target = try ws.roundFolder(round.id, original: owner.path)
            let work = try ws.taskFolder(task.id, round: round.id)
            try Data("C".utf8).write(to: target.appendingPathComponent("x"))
            try Data("B".utf8).write(to: work.appendingPathComponent("x"))
            try Data("pending".utf8).write(to: work.appendingPathComponent("next"))
            let sibling = target.appendingPathComponent("prior.bin")
            try Data([65]).write(to: sibling)
            let handle = try FileHandle(forWritingTo: sibling)
            try handle.truncate(atOffset: 256 * 1024 * 1024 - 1)
            try handle.close()
            try Data([123]).write(to: ws.tasks.stageDirectory(task.id).appendingPathComponent("write-back.json"))
        }
        defer { bench.close() }
        func ask() async throws -> String {
            let result = try await bench.project("reviewLimit")
            let prompt = try XCTUnwrap(result as? [String: Any])
            let panel = try XCTUnwrap(prompt["panel"] as? [String: Any])
            XCTAssertEqual(panel["conflicted"] as? Bool, true)
            XCTAssertEqual(panel["canUseRound"] as? Bool, true)
            XCTAssertEqual(panel["uncertain"] as? Bool, true)
            let rows = try XCTUnwrap(panel["choices"] as? [String])
            XCTAssertEqual(rows.count, 1)
            XCTAssertTrue(rows.first?.contains("Conflict") == true)
            XCTAssertTrue(rows.first?.contains("x") == true)
            XCTAssertFalse(rows.first?.contains("prior.bin") == true)
            let backup = URL(fileURLWithPath: try XCTUnwrap(panel["backup"] as? String))
            XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent("proposed-0")), Data("B".utf8))
            return try XCTUnwrap(prompt["number"] as? String)
        }
        func response(_ ticket: String, _ action: String) -> [String: Any] {
            ["number": ticket, "action": action, "indices": [Int]()]
        }
        let stale = try await ask()
        try await bench.project("cancelLimit", ["number": stale])
        try await bench.refused("resolveLimit", response(stale, "useRound"), code: "badCall")
        let oldAction = try await ask()
        try await bench.refused("resolveLimit", response(oldAction, "keep"), code: "failed")
        let current = try await ask()
        try await bench.project("resolveLimit", response(current, "useProposal"))
        try await bench.refused("resolveLimit", response(current, "useRound"), code: "badCall")
        let ws = try ProjectWorkspace(root: bench.data, flowID: flow.id)
        XCTAssertEqual(try Data(contentsOf: ws.rounds.workingDirectory(round.id).appendingPathComponent("x")), Data("C".utf8))
        XCTAssertEqual(try Data(contentsOf: owner.appendingPathComponent("x")), Data("A".utf8))
        XCTAssertTrue(bench.runner.calls.isEmpty)
    }
}
