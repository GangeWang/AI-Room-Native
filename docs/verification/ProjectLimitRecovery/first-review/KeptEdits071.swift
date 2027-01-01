import Foundation
import XCTest
@testable import AIROOMCore

/// Read real interrupted 0.7.1 files. Only the member's response is scripted.
@MainActor final class KeptEdits071: ProjectFlowBenchCase {
    func testUnchanged() async throws { try await check("control") }
    func testRemoveAddition() async throws { try await check("delete-a") }
    func testRestoreOriginal() async throws { try await check("restore-b") }
    func testRecreateDeletedFile() async throws { try await check("restore-c") }
    func testReviseAddition() async throws { try await check("revise-a") }

    private func check(_ mode: String) async throws {
        let rootPath = try XCTUnwrap(ProcessInfo.processInfo.environment["QA530_071"])
        let folder = URL(fileURLWithPath: rootPath, isDirectory: true).appendingPathComponent(mode)
        let owner = folder.appendingPathComponent("owner")
        let flow = try JSONDecoder().decode(ProjectFlow.self, from: Data(contentsOf: folder.appendingPathComponent("plan.json")))
        let state = try FailingState(root: folder)
        state.archive.projectFlows = [flow]
        let space = try ProjectWorkspace(root: folder, flowID: flow.id)
        let roundID = try XCTUnwrap(flow.activeRound?.id)
        let target = space.rounds.workingDirectory(roundID)
        let runner = members(plan: plan) { input in
            try Data("small".utf8).write(to: input.appendingPathComponent("d.bin"))
            switch mode {
            case "delete-a": try FileManager.default.removeItem(at: input.appendingPathComponent("a.txt"))
            case "restore-b": try Data("before".utf8).write(to: input.appendingPathComponent("b.txt"))
            case "restore-c": try Data("remove".utf8).write(to: input.appendingPathComponent("c.txt"))
            case "revise-a": try Data("revised".utf8).write(to: input.appendingPathComponent("a.txt"))
            case "control": break
            default: XCTFail("Unknown scenario")
            }
        }
        let flows = coordinator(state, runner)
        let bench = Bench(id: flow.id, state: state, runner: runner, flows: flows, source: owner)
        let question = try XCTUnwrap(flows.reviewRoundLimit(flow.id))
        XCTAssertTrue(question.uncertain)
        try flows.resolveRoundLimit(question, action: .keep)
        let shrink = try XCTUnwrap(flows.reviewRoundLimit(flow.id))
        XCTAssertFalse(shrink.uncertain)
        let index = try XCTUnwrap(shrink.items.firstIndex { $0.path == "d.bin" })
        try flows.resolveRoundLimit(shrink, action: .reduce, indices: [index])
        XCTAssertNil(try flows.reviewRoundLimit(flow.id))
        try verify(target, ["a.txt": "addition", "b.txt": "after"], prior: true)
        let note = "Follow up: " + mode
        XCTAssertTrue(flows.supplementTask(flow.id, member: .codex, text: note))
        flows.resume(flow.id)
        try await waitUntil { !running }
        let calls = runner.requests.filter { $0.access == .stagedWrite }.count
        let sent = writes(bench, note)
        print("FLOW530 \(mode) calls=\(calls) note=\(sent) phase=\(bench.flow.step)")
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(sent, 1)
        try verify(owner, ["b.txt": "before", "c.txt": "remove"], prior: false)
        XCTAssertEqual(bench.flow.step, .acceptance)
        guard bench.flow.step == .acceptance else { return }
        var wanted = ["a.txt": "addition", "b.txt": "after", "d.bin": "small"]
        if mode == "delete-a" { wanted.removeValue(forKey: "a.txt") }
        if mode == "restore-b" { wanted["b.txt"] = "before" }
        if mode == "restore-c" { wanted["c.txt"] = "remove" }
        if mode == "revise-a" { wanted["a.txt"] = "revised" }
        try verify(target, wanted, prior: true)
        try await acceptAll(bench)
        try verify(owner, wanted, prior: true)
        XCTAssertEqual(runner.requests.filter { $0.access == .stagedWrite }.count, 1)
        XCTAssertEqual(writes(bench, note), 1)
        print("ACCEPT530 \(mode) phase=\(bench.flow.step)")
    }

    private func verify(_ folder: URL, _ values: [String: String], prior: Bool) throws {
        let location = folder.lastPathComponent
        var names = Set(values.keys)
        if prior { names.insert("prior.bin") }
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)), names, location)
        for (path, value) in values.sorted(by: { $0.key < $1.key }) {
            let url = folder.appendingPathComponent(path)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), value, "\(location)/\(path)")
        }
        if prior {
            var expected = Data(count: 2 * 1024 * 1024)
            expected[0] = 65
            let actual = try Data(contentsOf: folder.appendingPathComponent("prior.bin"))
            XCTAssertTrue(actual == expected, "\(location)/prior.bin changed")
        }
    }
}
