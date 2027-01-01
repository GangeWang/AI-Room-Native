import Foundation
import XCTest
@testable import AIROOMCore

/// Copy into an isolated core/Tests/AIROOMCoreTests. No real projects or models.
@MainActor final class ProjectRecoveryTiming: ProjectFlowBenchCase {
    private let fm = FileManager.default
    private let unit = 1024 * 1024

    private struct Fixture {
        let owner, destination: URL
        let flow: ProjectFlow
        let engine: ProjectFlowCoordinator
        let workspace: ProjectWorkspace
        let round, task: UUID
    }

    private func make() throws -> Fixture {
        let owner = root.appendingPathComponent("o")
        try fm.createDirectory(at: owner, withIntermediateDirectories: true)
        var flow = ProjectFlow(title: "Timing", folder: owner.path, members: [.claude, .codex])
        flow.step = .executing
        flow.lead = .claude
        flow.paused = true
        var round = FlowRound(key: "r", title: "Test", goal: "Continue")
        round.status = .executing
        var task = FlowTask(key: "t", roundKey: round.key, title: "Task", member: .codex, goal: "Work")
        task.status = .running
        flow.plan = FlowPlan(objective: "x", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [task])
        let state = try FailingState(root: root)
        state.archive.projectFlows = [flow]
        let engine = coordinator(state, members(plan: plan) { _ in XCTFail("Unexpected dispatch") })
        let ws = try ProjectWorkspace(root: root, flowID: flow.id)
        let destination = try ws.roundFolder(round.id, original: owner.path)
        return Fixture(owner: owner, destination: destination, flow: flow, engine: engine, workspace: ws,
                       round: round.id, task: task.id)
    }

    private func timed<T>(_ name: String, _ operation: () throws -> T) rethrows -> T {
        let start = ContinuousClock.now
        let value = try operation()
        let elapsed = start.duration(to: .now).components
        let ms = elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
        print("PERF530 \(name) elapsed_ms=\(ms)")
        return value
    }

    private func large(_ bytes: UInt8, _ blocks: Int, _ url: URL) throws {
        try Data().write(to: url)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        let block = Data(repeating: bytes, count: unit)
        for _ in 0..<blocks { try file.write(contentsOf: block) }
    }

    private func interrupted(keep: Bool) throws {
        let f = try make()
        let work = try f.workspace.taskFolder(f.task, round: f.round)
        let largeFile = work.appendingPathComponent("a")
        let partial = f.destination.appendingPathComponent("a")
        try large(0x61, 190, largeFile)
        try large(0x62, 1, work.appendingPathComponent("b"))
        try large(0x63, 66, f.destination.appendingPathComponent("prior"))
        try fm.copyItem(at: largeFile, to: partial)
        try Data([123]).write(to: f.workspace.tasks.stageDirectory(f.task).appendingPathComponent("write-back.json"))
        let label = keep ? "keep190" : "withdraw190"
        let prompt = try timed(label + ".review") { try f.engine.reviewRoundLimit(f.flow.id) }
        let review = try XCTUnwrap(prompt)
        XCTAssertEqual(review.bytes, Int64(256 * unit))
        XCTAssertTrue(review.uncertain)
        XCTAssertEqual(review.items.map(\.path), ["a"])
        try timed(label + ".resolve") {
            try f.engine.resolveRoundLimit(review, action: keep ? .keep : .withdraw)
        }
        let reopened = try ProjectWorkspace(root: root, flowID: f.flow.id)
        let reader = ProjectLimitRecovery(flow: f.flow, workspace: reopened, root: root)
        let next = try timed(label + ".recheck") { try reader.review() }
        XCTAssertNil(next)
        XCTAssertEqual(fm.fileExists(atPath: partial.path), keep)
        let backup = review.backup.appendingPathComponent("before-0")
        XCTAssertTrue(fm.contentsEqual(atPath: backup.path, andPath: largeFile.path))
        if keep { XCTAssertTrue(fm.contentsEqual(atPath: partial.path, andPath: largeFile.path)) }
        XCTAssertEqual(try reopened.roundChanges(f.round).count, keep ? 2 : 1)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: f.owner.path).isEmpty)
        print("PERF530 \(label) owner=unchanged backup=verified")
    }

    func testKeep190() throws { try interrupted(keep: true) }
    func testWithdraw190() throws { try interrupted(keep: false) }

    private func populate(_ count: Int) throws -> Fixture {
        let f = try make()
        let source = try f.workspace.taskFolder(f.task, round: f.round)
        try Data([0]).write(to: source.appendingPathComponent("n0"))
        try f.workspace.mergeTask(f.task, round: f.round)
        for index in 1..<count {
            try Data([UInt8(truncatingIfNeeded: index)]).write(to: f.destination.appendingPathComponent("n\(index)"))
        }
        return f
    }

    func testReduce3000() throws {
        let f = try populate(3000)
        let prompt = try timed("reduce3000.review") { try f.engine.reviewRoundLimit(f.flow.id) }
        let card = try XCTUnwrap(prompt)
        XCTAssertFalse(card.uncertain)
        XCTAssertEqual(card.items.count, 3000)
        let selection = Array(0..<1010)
        try timed("reduce3000.resolve") { try f.engine.resolveRoundLimit(card, action: .reduce, indices: selection) }
        let next = try timed("reduce3000.recheck") { try f.engine.reviewRoundLimit(f.flow.id) }
        XCTAssertNil(next)
        let left = try fm.contentsOfDirectory(atPath: f.destination.path)
        XCTAssertEqual(Set(left), Set(card.items.dropFirst(1010).map(\.path)))
        XCTAssertEqual(left.count, 1990)
        for i in selection {
            let number = try XCTUnwrap(Int(card.items[i].path.dropFirst()))
            let backup = card.backup.appendingPathComponent("before-\(i)")
            XCTAssertEqual(try Data(contentsOf: backup), Data([UInt8(truncatingIfNeeded: number)]))
        }
        XCTAssertEqual(try f.workspace.merged(f.task, round: f.round), 0)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: f.owner.path).isEmpty)
        print("PERF530 reduce3000 kept=1990 backup=1010 receipt=0 owner=unchanged")
    }

    func testInLimit2000() throws {
        let f = try populate(2000)
        for i in 1...3 {
            let next = try timed("normal2000.review\(i)") { try f.engine.reviewRoundLimit(f.flow.id) }
            XCTAssertNil(next)
        }
        XCTAssertEqual(try f.workspace.roundChanges(f.round).count, 2000)
        XCTAssertEqual(try f.workspace.merged(f.task, round: f.round), 0)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: f.owner.path).isEmpty)
        print("PERF530 normal2000 count=2000 receipt=0 owner=unchanged")
    }
}
