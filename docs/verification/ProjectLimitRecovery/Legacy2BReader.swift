import Foundation
import XCTest
@testable import AIROOMCore

@MainActor final class Legacy2BReader: ProjectFlowBenchCase {
    func testLoadFilesFrom071() async throws {
        let dir = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["QA526_READ"]), isDirectory: true)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        XCTAssertEqual(names.count, 21)
        for name in names {
            let folder = dir.appendingPathComponent(name, isDirectory: true)
            let owner = folder.appendingPathComponent("owner")
            let flow = try JSONDecoder().decode(ProjectFlow.self, from: Data(contentsOf: folder.appendingPathComponent("plan.json")))
            let state = try FailingState(root: folder)
            state.archive.projectFlows = [flow]
            let space = try ProjectWorkspace(root: folder, flowID: flow.id)
            let roundID = try XCTUnwrap(flow.activeRound?.id)
            let taskID = try XCTUnwrap(flow.plan?.tasks.last?.id)
            let stage = space.tasks.stageDirectory(taskID)
            let target = space.rounds.workingDirectory(roundID)
            let runner = members(plan: plan) { input in
                XCTAssertEqual(try Data(contentsOf: input.appendingPathComponent("a.txt")), Data("addition".utf8))
                XCTAssertEqual(try Data(contentsOf: input.appendingPathComponent("b.txt")), Data("after".utf8))
                XCTAssertFalse(FileManager.default.fileExists(atPath: input.appendingPathComponent("c.txt").path))
                XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("a.txt").path))
                XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("b.txt")), Data("before".utf8))
                XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("c.txt")), Data("remove".utf8))
                let large = input.appendingPathComponent("d.bin")
                XCTAssertEqual(try large.resourceValues(forKeys: [.fileSizeKey]).fileSize, 255 * 1024 * 1024)
                try Data("small".utf8).write(to: large)
            }
            let flows = coordinator(state, runner)
            let b = Bench(id: flow.id, state: state, runner: runner, flows: flows, source: owner)
            if ["completed","receipt"].contains(name) {
                let card = try XCTUnwrap(flows.reviewRoundLimit(flow.id))
                XCTAssertFalse(card.uncertain)
                XCTAssertEqual(exists(stage.appendingPathComponent("write-back.json")), name=="receipt")
                let index = try XCTUnwrap(card.items.firstIndex { $0.path == "d.bin" })
                try flows.resolveRoundLimit(card, action: .reduce, indices: [index])
                XCTAssertTrue(exists(card.backup.appendingPathComponent("before-0")))
                XCTAssertEqual(try space.merged(taskID, round: roundID), 0)
                XCTAssertNil(try flows.reviewRoundLimit(flow.id))
                flows.resume(flow.id)
                try await waitUntil { !running }
                XCTAssertEqual(b.flow.step, .acceptance)
                XCTAssertEqual(runner.requests.filter { $0.access == .stagedWrite }.count, 0)
                XCTAssertNil(b.text("a.txt"))
                try await acceptAll(b)
                XCTAssertEqual(b.text("a.txt"), "addition")
                XCTAssertNil(b.text("d.bin"))
                XCTAssertTrue(exists(owner.appendingPathComponent("prior.bin")))
                print("REAL2B \(name) ownerBefore=unchanged accepted=1 writes=0")
                continue
            }
            if ["broken","invalid","empty","archiving","prompt","withdrawing"].contains(name) {
                let card = try XCTUnwrap(flows.reviewRoundLimit(flow.id))
                XCTAssertTrue(card.uncertain)
                XCTAssertEqual(card.items.count, name == "withdrawing" ? 2 : 3)
                try flows.resolveRoundLimit(card, action: .withdraw)
            }
            XCTAssertNil(try flows.reviewRoundLimit(flow.id))
            let note = "Narrow this fixture"
            XCTAssertTrue(flows.supplementTask(flow.id, member: .codex, text: note))
            flows.resume(flow.id)
            try await waitUntil { !running }
            XCTAssertEqual(writes(b, note), 1, name)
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
