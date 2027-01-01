import Foundation
import XCTest
@testable import AIROOMCore

@MainActor final class Kept2B: ProjectFlowBenchCase {
    func testLoadFilesFrom071() async throws {
        let dir = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["QA526_READ"]), isDirectory: true)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        XCTAssertEqual(names.count, 1)
        for name in names {
            let folder = dir.appendingPathComponent(name, isDirectory: true)
            let owner = folder.appendingPathComponent("owner")
            let flow = try JSONDecoder().decode(ProjectFlow.self, from: Data(contentsOf: folder.appendingPathComponent("plan.json")))
            let state = try FailingState(root: folder)
            state.archive.projectFlows = [flow]
            let space = try ProjectWorkspace(root: folder, flowID: flow.id)
            let roundID = try XCTUnwrap(flow.activeRound?.id)
            let target = space.rounds.workingDirectory(roundID)
            let runner = members(plan: plan) { input in
                let large = input.appendingPathComponent("d.bin")
                try Data("small".utf8).write(to: large)
            }
            let flows = coordinator(state, runner)
            let b = Bench(id: flow.id, state: state, runner: runner, flows: flows, source: owner)
            let question = try XCTUnwrap(flows.reviewRoundLimit(flow.id))
            XCTAssertTrue(question.uncertain)
            try flows.resolveRoundLimit(question, action: .keep)
            let shrink = try XCTUnwrap(flows.reviewRoundLimit(flow.id))
            XCTAssertFalse(shrink.uncertain)
            let index = try XCTUnwrap(shrink.items.firstIndex { $0.path == "d.bin" })
            try flows.resolveRoundLimit(shrink, action: .reduce, indices: [index])
            XCTAssertNil(try flows.reviewRoundLimit(flow.id))
            XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("a.txt")), Data("addition".utf8))
            let note = "Narrow this fixture"
            XCTAssertTrue(flows.supplementTask(flow.id, member: .codex, text: note))
            flows.resume(flow.id)
            try await waitUntil { !running }
            XCTAssertEqual(runner.requests.filter { $0.access == .stagedWrite }.count, 1)
            XCTAssertEqual(writes(b, note), 1)
            XCTAssertEqual(b.flow.step, .acceptance, name)
            guard b.flow.step == .acceptance else { throw WorkspaceError.invalidPhase }
            XCTAssertEqual(b.text("b.txt"), "before")
            XCTAssertEqual(b.text("c.txt"), "remove")
            XCTAssertNil(b.text("a.txt"))
            XCTAssertFalse(exists(owner.appendingPathComponent("prior.bin")))
            XCTAssertFalse(exists(owner.appendingPathComponent("d.bin")))
            try await acceptAll(b)
            XCTAssertEqual(b.text("a.txt"), "addition")
            XCTAssertEqual(b.text("b.txt"), "after")
            XCTAssertNil(b.text("c.txt"))
            XCTAssertEqual(b.text("d.bin"), "small")
            let earlier = owner.appendingPathComponent("prior.bin")
            XCTAssertEqual(try earlier.resourceValues(forKeys: [.fileSizeKey]).fileSize, 2 * 1024 * 1024)
            print("REAL2B \(name) supplement=1 ownerBefore=unchanged accepted=1 priorMiB=2")
        }
    }
}
