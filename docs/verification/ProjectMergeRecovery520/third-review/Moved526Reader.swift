import Foundation
import XCTest
@testable import AIROOMCore

@MainActor final class Moved526Reader: ProjectFlowBenchCase {
    func testOrdinaryResumeAfterMovingOrTruncatingA071Journal() async throws {
        let fm = FileManager.default
        let cases = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["QA526_READ"]), isDirectory: true)
        let names = try fm.contentsOfDirectory(atPath: cases.path).sorted()
        XCTAssertEqual(names.count, 15)
        for name in names {
            let dir = cases.appendingPathComponent(name, isDirectory: true)
            let owner = dir.appendingPathComponent("owner")
            var flow = try JSONDecoder().decode(ProjectFlow.self, from: Data(contentsOf: dir.appendingPathComponent("plan.json")))
            // The test owner moved along with the data. Leave all journal bytes alone.
            flow.folder = owner.path
            let state = try FailingState(root: dir)
            state.archive.projectFlows = [flow]
            let task = try XCTUnwrap(flow.plan?.tasks.last?.id)
            let round = try XCTUnwrap(flow.activeRound?.id)
            let workspace = try ProjectWorkspace(root: dir, flowID: flow.id)
            let stage = workspace.tasks.stageDirectory(task)
            XCTAssertTrue(exists(stage.appendingPathComponent("write-back.json")))
            XCTAssertEqual(exists(stage.appendingPathComponent("interrupted.json")), name.hasPrefix("twice"))
            let runner = members(plan: plan) { _ in XCTFail("A completed edit was dispatched twice.") }
            let flows = coordinator(state, runner)
            let b = Bench(id: flow.id, state: state, runner: runner, flows: flows, source: owner)
            flows.resume(flow.id)
            try await waitUntil { !running }
            XCTAssertEqual(b.flow.step, .acceptance, name)
            XCTAssertEqual(runner.requests.filter { $0.access == .stagedWrite }.count, 0)
            XCTAssertEqual(b.text("b.txt"), "before")
            XCTAssertEqual(b.text("c.txt"), "remove")
            for file in ["a.txt", "d.bin", "prior.bin"] { XCTAssertFalse(exists(owner.appendingPathComponent(file))) }
            guard b.flow.step == .acceptance else { continue }
            XCTAssertEqual(try workspace.merged(task, round: round), 0)
            try await acceptAll(b)
            XCTAssertEqual(b.text("a.txt"), "addition")
            XCTAssertEqual(b.text("b.txt"), "after")
            XCTAssertNil(b.text("c.txt"))
            for (path, mb) in [("prior.bin", 2), ("d.bin", 1)] {
                let file = owner.appendingPathComponent(path)
                XCTAssertEqual(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, mb * 1024 * 1024)
            }
            print("MOVED526 \(name) writes=0 receipt=0 ownerBefore=unchanged accepted=1")
        }
    }
}
