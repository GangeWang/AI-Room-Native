import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

@MainActor final class ProjectResumeHostCheck: XCTestCase {
    func testClientCanContinueAfterAPartialOversizedMerge() async throws {
        let fm = FileManager.default
        let owner = fm.temporaryDirectory.appendingPathComponent("owner-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: owner, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: owner) }
        try Data("original".utf8).write(to: owner.appendingPathComponent("owner.txt"))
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
            let workspace = try ProjectWorkspace(root: disk.root, flowID: flow.id)
            let folder = try workspace.roundFolder(round.id, original: owner.path)
            let work = try workspace.taskFolder(task.id, round: round.id)
            for file in [folder.appendingPathComponent("prior.bin"), work.appendingPathComponent("new.bin")] {
                try Data([65]).write(to: file)
                let h = try FileHandle(forWritingTo: file)
                try h.truncate(atOffset: 128 * 1024 * 1024)
                try h.close()
            }
            for dir in [folder, work] {
                try Data("partial".utf8).write(to: dir.appendingPathComponent("a.txt"))
            }
            let edits = ["a.txt","new.bin"].map { ["path": $0, "before": "", "after": work.appendingPathComponent($0).path] }
            let journal = workspace.tasks.stageDirectory(task.id).appendingPathComponent("write-back.json")
            try JSONSerialization.data(withJSONObject: ["destination": folder.path, "edits": edits]).write(to: journal)
        }
        defer { bench.close() }
        let workspace = try ProjectWorkspace(root: bench.data, flowID: flow.id)
        let folder = workspace.rounds.workingDirectory(round.id)
        for _ in 0..<2 {
            try await bench.project("resume")
            try await bench.wait("no new input") { !bench.host.activity.flowRunning }
            XCTAssertTrue(bench.runner.calls.isEmpty)
            XCTAssertEqual(bench.host.archive.projectFlows.first?.plan?.tasks.last?.status, .failed)
            XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("a.txt").path))
        }
        let note = "縮小 second request 520"
        try await bench.project("send", ["text": "@Codex \(note)", "purpose": "supplement"])
        let disk = try HostBench.store(bench.data)
        XCTAssertEqual(try disk.load().projectFlows.first?.plan?.tasks.last?.supplements, [note])
        try await bench.project("resume")
        try await bench.wait("one writer") { !bench.runner.calls.isEmpty }
        let writer = try XCTUnwrap(bench.runner.calls.first)
        XCTAssertEqual(writer.agent, .codex)
        XCTAssertEqual(writer.prompt.components(separatedBy: note).count, 2)
        let work = URL(fileURLWithPath: writer.folder)
        XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("a.txt")), Data("partial".utf8))
        XCTAssertFalse(fm.fileExists(atPath: workspace.tasks.stageDirectory(task.id).appendingPathComponent("interrupted.json").path))
        XCTAssertEqual(try disk.load().projectFlows.first?.plan?.tasks.last?.status, .fixing)
        try Data("small".utf8).write(to: work.appendingPathComponent("new.bin"))
        try Data("confirmed".utf8).write(to: work.appendingPathComponent("a.txt"))
        try await bench.answer("Updated", call: 1)
        try await bench.answer("Round ready", call: 2)
        try await bench.wait("round ready") { !bench.host.activity.flowRunning }
        XCTAssertEqual(bench.runner.calls.map(\.agent), [.codex, .claude])
        let saved = try XCTUnwrap(try disk.load().projectFlows.first)
        XCTAssertEqual(saved.step, .acceptance)
        XCTAssertEqual(saved.plan?.tasks.last?.supplementsSent, 1)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("a.txt")), Data("confirmed".utf8))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("new.bin")), Data("small".utf8))
        XCTAssertEqual(try folder.appendingPathComponent("prior.bin").resourceValues(forKeys: [.fileSizeKey]).fileSize, 128 * 1024 * 1024)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: owner.path), ["owner.txt"])
        XCTAssertEqual(try Data(contentsOf: owner.appendingPathComponent("owner.txt")), Data("original".utf8))
        print("HOST520 resumes=3 supplement=1 writes=1 reports=1 acceptance=true prior=preserved owner=unchanged")
    }
}
