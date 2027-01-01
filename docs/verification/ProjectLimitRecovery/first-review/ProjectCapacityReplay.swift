import Foundation
import XCTest
@testable import AIROOMCore

/// Run on an isolated copy. Both 200 MiB inputs fit the real limits, but the
/// original proposal would combine into 300 MiB plus an untouched small file.
@MainActor final class ProjectCapacityReplay: ProjectFlowBenchCase {
    private let fm = FileManager.default

    private func fill(_ url: URL, with byte: UInt8) throws {
        let block = Data(repeating: byte, count: 1024 * 1024)
        try Data().write(to: url)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        for _ in 0..<100 { try file.write(contentsOf: block) }
    }

    /// Compare all bytes in bounded memory and reject truncated or longer files.
    private func verify(_ url: URL, _ byte: UInt8) throws {
        let block = Data(repeating: byte, count: 1024 * 1024)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        for index in 0..<100 {
            guard try file.read(upToCount: block.count) == block else {
                return XCTFail("Unexpected bytes in \(url.lastPathComponent) block \(index)")
            }
        }
        XCTAssertTrue(try file.read(upToCount: 1)?.isEmpty ?? true)
    }

    private func idle() async throws {
        for _ in 0..<12000 where running { try await Task.sleep(nanoseconds: 25_000_000) }
        XCTAssertFalse(running)
    }

    func testDeletingKeptAdditionMakesRoomForPendingFile() async throws {
        let owner = try makeSource()
        let original = try Data(contentsOf: owner.appendingPathComponent("sample.txt"))
        var flow = ProjectFlow(title: "Recovery", folder: owner.path, members: [.claude, .codex])
        flow.step = .executing
        flow.lead = .claude
        flow.paused = true
        var round = FlowRound(key: "r", title: "Test", goal: "Recover")
        round.status = .executing
        var sibling = FlowTask(key: "t", roundKey: round.key, title: "Prior", member: .claude, goal: "Add prior")
        sibling.status = .done
        var task = FlowTask(key: "u", roundKey: round.key, title: "Revise", member: .codex, goal: "Add two files")
        task.status = .running
        flow.plan = FlowPlan(objective: "x", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [sibling, task])
        let state = try FailingState(root: root)
        state.archive.projectFlows = [flow]
        let id = flow.id
        let ws = try ProjectWorkspace(root: root, flowID: id)
        let target = try ws.roundFolder(round.id, original: owner.path)
        let work = try ws.taskFolder(task.id, round: round.id)
        let earlier = try ws.taskFolder(sibling.id, round: round.id)
        try fill(earlier.appendingPathComponent("prior.bin"), with: 0x50)
        try ws.mergeTask(sibling.id, round: round.id)
        let first = work.appendingPathComponent("first.bin")
        try fill(first, with: 0x41)
        try fill(work.appendingPathComponent("second.bin"), with: 0x42)
        try fm.copyItem(at: first, to: target.appendingPathComponent("first.bin"))
        let marker = ws.tasks.stageDirectory(task.id).appendingPathComponent("write-back.json")
        try Data([123]).write(to: marker)
        let note = "Remove first.bin and keep second.bin"
        let runner = members(plan: plan) { folder in
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("second.bin").path))
            try FileManager.default.removeItem(at: folder.appendingPathComponent("first.bin"))
        }
        let flows = coordinator(state, runner)
        let question = try XCTUnwrap(flows.reviewRoundLimit(id))
        XCTAssertTrue(question.uncertain)
        XCTAssertEqual(question.byteLimit, 256 * 1024 * 1024)
        XCTAssertEqual(question.items.map(\.path), ["first.bin"])
        try flows.resolveRoundLimit(question, action: .keep)
        XCTAssertNil(try flows.reviewRoundLimit(id))
        XCTAssertTrue(flows.supplementTask(id, member: .codex, text: note))
        let resumed = coordinator(state, runner)
        resumed.resume(id)
        try await idle()
        let writes = runner.requests.filter { $0.access == .stagedWrite }
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes.filter { $0.prompt.components(separatedBy: note).count == 2 }.count, 1)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: owner.path), ["sample.txt"])
        XCTAssertEqual(try Data(contentsOf: owner.appendingPathComponent("sample.txt")), original)
        let current = try XCTUnwrap(state.archive.projectFlows.first)
        let over = current.plan?.tasks.last?.error == FailureNote.roundTooLarge.text()
        print("CAPACITY530 writes=\(writes.count) step=\(current.step) overLimit=\(over) ownerBefore=unchanged")
        guard current.step == .acceptance else {
            return XCTFail("Expected acceptance after one supplement, overLimit=\(over)")
        }
        XCTAssertEqual(current.activeRound?.status, .awaitingAcceptance)
        XCTAssertEqual(try ws.merged(sibling.id, round: round.id), 0)
        XCTAssertEqual(try ws.merged(task.id, round: round.id), 1)
        XCTAssertFalse(ws.tasks.wasInterrupted(task.id))
        let names = ["prior.bin", "sample.txt", "second.bin"]
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: target.path).sorted(), names)
        try verify(target.appendingPathComponent("prior.bin"), 0x50)
        try verify(target.appendingPathComponent("second.bin"), 0x42)
        resumed.acceptRound(id)
        try await idle()
        XCTAssertEqual(state.archive.projectFlows.first?.step, .completed)
        XCTAssertEqual(runner.requests.filter { $0.access == .stagedWrite }.count, 1)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: owner.path).sorted(), names)
        XCTAssertEqual(try Data(contentsOf: owner.appendingPathComponent("sample.txt")), original)
        try verify(owner.appendingPathComponent("prior.bin"), 0x50)
        try verify(owner.appendingPathComponent("second.bin"), 0x42)
        try verify(question.backup.appendingPathComponent("before-0"), 0x41)
        print("CAPACITY530 accepted=1 receipts=0,1 priorMiB=100 secondMiB=100 first=absent backupMiB=100 verified=allBytes")
    }
}
