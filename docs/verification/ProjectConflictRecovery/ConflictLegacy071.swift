import Foundation
import XCTest
@testable import AIROOMCore

/// Run the unchanged projects first on the PR base, then on the candidate.
@MainActor final class ConflictLegacy071: ProjectFlowBenchCase {
    func testThirdVersion() async throws {
        let env = ProcessInfo.processInfo.environment
        let dir = URL(fileURLWithPath: try XCTUnwrap(env["QA531_CASES"]), isDirectory: true)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        XCTAssertEqual(names.count, 12)
        for name in names {
            let folder = dir.appendingPathComponent(name)
            let flow = try JSONDecoder().decode(ProjectFlow.self, from: Data(contentsOf: folder.appendingPathComponent("plan.json")))
            let ws = try ProjectWorkspace(root: folder, flowID: flow.id)
            let owner = folder.appendingPathComponent("owner")
            let target = ws.rounds.workingDirectory(try XCTUnwrap(flow.activeRound?.id))
            let task = try XCTUnwrap(flow.plan?.tasks.last?.id)
            let draft = ws.tasks.workingDirectory(task)
            let baseline = ws.tasks.baselineDirectory(task)
            let journal = ws.tasks.stageDirectory(task).appendingPathComponent("write-back.json")
            let original = try Data(contentsOf: journal)
            let takeRound = name.hasSuffix("-useRound")
            let wanted = takeRound ? "third" : "after"
            let runner = members(plan: plan) { input in
                let file = input.appendingPathComponent("b.txt")
                XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), wanted, name)
                XCTAssertEqual(try input.appendingPathComponent("d.bin").resourceValues(forKeys: [.fileSizeKey]).fileSize, 255 * 1024 * 1024)
                try Data("small".utf8).write(to: input.appendingPathComponent("d.bin"))
            }
            let state = try FailingState(root: folder)
            state.archive.projectFlows = [flow]
            let flows = coordinator(state, runner)
            let bench = Bench(id: flow.id, state: state, runner: runner, flows: flows, source: owner)
            func unchanged() throws {
                try checkOwner(owner)
                XCTAssertEqual(try Data(contentsOf: journal), original)
                XCTAssertEqual(try String(contentsOf: baseline.appendingPathComponent("b.txt"), encoding: .utf8), "before")
                XCTAssertEqual(try String(contentsOf: draft.appendingPathComponent("b.txt"), encoding: .utf8), "after")
                XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("b.txt"), encoding: .utf8), "third")
                XCTAssertTrue(runner.requests.isEmpty)
            }
            try unchanged()
            #if QA531_BASELINE
            XCTAssertThrowsError(try flows.reviewRoundLimit(flow.id)) { error in
                guard case WorkspaceError.conflict(let paths) = error else { return XCTFail("Unexpected error for \(name): \(error)") }
                XCTAssertEqual(paths, ["b.txt"])
            }
            try unchanged()
            print("BASE531 \(name) conflict=b.txt calls=0")
            #else
            let question = try XCTUnwrap(flows.reviewRoundLimit(flow.id))
            XCTAssertTrue(question.uncertain && question.conflicted && question.canUseRound && question.canUseProposal)
            XCTAssertEqual(question.items.filter(\.conflict).map(\.path), ["b.txt"])
            XCTAssertFalse(question.items.contains { $0.path == "d.bin" })
            try unchanged()
            if env["QA531_MODE"] == "cancel" {
                // Dismiss without supplying a decision. Reopen in this coordinator, then exit.
                let repeatQuestion = try XCTUnwrap(flows.reviewRoundLimit(flow.id))
                XCTAssertEqual(repeatQuestion.backup, question.backup)
                try unchanged()
                print("CANCEL531 \(name) reused=1 calls=0")
                continue
            }
            XCTAssertEqual(env["QA531_MODE"], "resolve")
            try flows.resolveRoundLimit(question, action: takeRound ? .useRound : .useProposal)
            XCTAssertNil(try flows.reviewRoundLimit(flow.id))
            XCTAssertTrue(runner.requests.isEmpty)
            XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("b.txt"), encoding: .utf8), "third")
            if name.hasPrefix("2-") {
                // A Continue with no new input must not spend the next request.
                flows.resume(flow.id)
                try await waitForIdle()
                XCTAssertEqual(bench.flow.step, .executing)
                XCTAssertTrue(runner.requests.isEmpty)
                XCTAssertEqual(try String(contentsOf: baseline.appendingPathComponent("b.txt"), encoding: .utf8), "third")
                XCTAssertEqual(try String(contentsOf: draft.appendingPathComponent("b.txt"), encoding: .utf8), wanted)
                try checkOwner(owner)
                print("WAIT531 \(name) calls=0")
            }
            let note = "Shrink the pending fourth file."
            XCTAssertTrue(flows.supplementTask(flow.id, member: .codex, text: note))
            flows.resume(flow.id)
            try await waitForIdle()
            XCTAssertEqual(bench.flow.step, .acceptance, name)
            guard bench.flow.step == .acceptance else { throw WorkspaceError.invalidPhase }
            try checkOwner(owner)
            try checkResult(target, b: wanted)
            flows.acceptRound(flow.id)
            try await waitForIdle()
            XCTAssertEqual(bench.flow.step, .completed, name)
            XCTAssertTrue(bench.flow.plan?.tasks.allSatisfy { $0.status == .done } == true)
            XCTAssertEqual(runner.requests.filter { $0.access == .stagedWrite }.count, 1, name)
            XCTAssertEqual(writes(bench, note), 1, name)
            try checkResult(owner, b: wanted)
            print("ACCEPT531 \(name) ownerBefore=unchanged b=\(wanted) supplement=1 accepted=1")
            #endif
        }
    }

    private func waitForIdle() async throws {
        for _ in 0..<3600 {
            if !running { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw WorkspaceError.invalidPhase
    }

    private func checkOwner(_ folder: URL) throws {
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["b.txt", "c.txt"])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("b.txt"), encoding: .utf8), "before")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("c.txt"), encoding: .utf8), "remove")
    }

    private func checkResult(_ folder: URL, b: String) throws {
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["a.txt", "b.txt", "d.bin", "prior.bin"])
        for (name, text) in [("a.txt", "addition"), ("b.txt", b), ("d.bin", "small")] {
            XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8), text)
        }
        var prior = Data(count: 2 * 1024 * 1024)
        prior[0] = 65
        XCTAssertTrue(try Data(contentsOf: folder.appendingPathComponent("prior.bin")) == prior)
    }
}
