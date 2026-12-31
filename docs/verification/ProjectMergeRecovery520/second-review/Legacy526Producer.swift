import Foundation
import XCTest
@testable import AIROOMCore

@MainActor final class Legacy526Producer: XCTestCase {
    func testInterrupt() async throws {
        let root = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["QA526_DIR"]), isDirectory: true)
        let owner = root.appendingPathComponent("owner")
        let planURL = root.appendingPathComponent("plan.json")
        if FileManager.default.fileExists(atPath: planURL.path) {
            let flow = try JSONDecoder().decode(ProjectFlow.self, from: Data(contentsOf: planURL))
            let ws = try ProjectWorkspace(root: root, flowID: flow.id)
            _ = try ws.merged(XCTUnwrap(flow.plan?.tasks.last?.id), round: XCTUnwrap(flow.activeRound?.id))
            return XCTFail("Expected the second interruption.")
        }
        try FileManager.default.createDirectory(at: owner, withIntermediateDirectories: true)
        try Data("before".utf8).write(to: owner.appendingPathComponent("b.txt"))
        try Data("remove".utf8).write(to: owner.appendingPathComponent("c.txt"))
        var flow = ProjectFlow(title: "Compatibility", folder: owner.path, members: [.claude, .codex])
        flow.step = .executing
        flow.paused = true
        flow.lead = .claude
        var round = FlowRound(key: "one", title: "One", goal: "Output")
        round.status = .executing
        var first = FlowTask(key: "P", roundKey: "one", title: "Prior", member: .claude, goal: "Keep")
        first.status = .done
        var task = FlowTask(key: "A", roundKey: "one", title: "Fix", member: .codex, goal: "Modify")
        task.status = .running
        flow.plan = FlowPlan(objective: "QA", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [first, task])
        try JSONEncoder().encode(flow).write(to: planURL)
        let ws = try ProjectWorkspace(root: root, flowID: flow.id)
        _ = try ws.roundFolder(round.id, original: owner.path)
        let work = try ws.taskFolder(task.id, round: round.id)
        let prior = try ws.taskFolder(first.id, round: round.id)
        try Data("addition".utf8).write(to: work.appendingPathComponent("a.txt"))
        try Data("after".utf8).write(to: work.appendingPathComponent("b.txt"))
        try FileManager.default.removeItem(at: work.appendingPathComponent("c.txt"))
        for (file, mb) in [(prior.appendingPathComponent("prior.bin"), 2), (work.appendingPathComponent("d.bin"), 255)] {
            try Data([65]).write(to: file)
            let h = try FileHandle(forWritingTo: file)
            try h.truncate(atOffset: UInt64(mb) * 1024 * 1024)
            try h.close()
        }
        try ws.mergeTask(first.id, round: round.id)
        try Data(task.id.uuidString.utf8).write(to: root.appendingPathComponent("armed"))
        try ws.mergeTask(task.id, round: round.id)
        XCTFail("Expected the first interruption.")
    }
}
