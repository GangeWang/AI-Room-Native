import Foundation
import XCTest
@testable import AIROOMCore

@MainActor final class Boundary2B: ProjectFlowBenchCase {
    func testRealLimits() throws {
        let fm = FileManager.default
        for bySize in [false, true] {
            let folder = root.appendingPathComponent("verify-\(UUID())")
            let owner = folder.appendingPathComponent("owner")
            try fm.createDirectory(at: owner, withIntermediateDirectories: true)
            var flow = ProjectFlow(title: "Legacy", folder: owner.path, members: [.claude, .codex])
            flow.step = .executing
            flow.lead = .claude
            flow.paused = true
            var round = FlowRound(key: "r", title: "Test", goal: "Continue")
            round.status = .executing
            var task = FlowTask(key: "t", roundKey: round.key, title: "Task", member: .codex, goal: "Work")
            task.status = .running
            flow.plan = FlowPlan(objective: "x", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [task])
            let state = try FailingState(root: folder)
            state.archive.projectFlows = [flow]
            let engine = coordinator(state, members(plan: plan) { _ in XCTFail("Unexpected task dispatch") })
            let ws = try ProjectWorkspace(root: folder, flowID: flow.id)
            let target = try ws.roundFolder(round.id, original: owner.path)
            let work = try ws.taskFolder(task.id, round: round.id)
            try Data([90]).write(to: work.appendingPathComponent("extra"))
            try ws.mergeTask(task.id, round: round.id)
            if bySize {
                let f = target.appendingPathComponent("large")
                try Data([0]).write(to: f)
                let h = try FileHandle(forWritingTo: f)
                try h.truncate(atOffset: 256 * 1024 * 1024)
                try h.close()
            } else {
                for n in 0..<2000 { try Data([32]).write(to: target.appendingPathComponent("file-\(n)")) }
            }
            XCTAssertThrowsError(try ws.roundChanges(round.id))
            let review = try XCTUnwrap(engine.reviewRoundLimit(flow.id))
            XCTAssertFalse(review.uncertain)
            XCTAssertEqual(review.bytes, bySize ? 268435457 : 2001)
            XCTAssertEqual(review.fileCount, bySize ? 2 : 2001)
            let row = try XCTUnwrap(review.items.firstIndex { $0.path == "extra" })
            try engine.resolveRoundLimit(review, action: .reduce, indices: [row])
            XCTAssertNil(try engine.reviewRoundLimit(flow.id))
            XCTAssertEqual(try Data(contentsOf: review.backup.appendingPathComponent("before-0")), Data([90]))
            XCTAssertEqual(try ws.roundChanges(round.id).count, bySize ? 1 : 2000)
            XCTAssertEqual(try ws.merged(task.id, round: round.id), 0)
            XCTAssertTrue(try fm.contentsOfDirectory(atPath: owner.path).isEmpty)
            print("LIMIT2B files=\(review.fileCount) bytes=\(review.bytes) removed=1 receipt=0 owner=unchanged backup=verified")
        }
    }
}
