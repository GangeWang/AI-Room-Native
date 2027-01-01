#if os(Windows)
import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

/// The task and the round recreated the same file. Reducing that file restores
/// the original bytes in the round but must never change a draft's download mark.
@MainActor
final class WindowsKeptReductionTests: ProjectFlowBenchCase {
    func testReductionWouldAddMarkToDraftBacksItUpBeforeExplicitRetry() async throws {
        try await exercise(originalDownloaded: true)
    }

    func testReductionWouldRemoveMarkFromDraftBacksItUpBeforeExplicitRetry() async throws {
        try await exercise(originalDownloaded: false)
    }

    private struct Index: Decodable {
        struct Row: Decodable {
            let path: String
            let saved, replacement: String?
        }
        let project, round, task: Foundation.UUID
        let files: [Row]
    }

    private func exercise(originalDownloaded: Bool) async throws {
        let fm = FileManager.default
        let source = try makeSource()
        let owner = source.appendingPathComponent("sample.txt")
        let original = ReductionSample("o", downloaded: originalDownloaded)
        let member = ReductionSample("abc", downloaded: !originalDownloaded)
        let reduced = ReductionSample("o", downloaded: !originalDownloaded)
        try original.recreate(owner)
        let identity = try XCTUnwrap(TransactionFiles().entry(at: owner))
        let state = try FailingState(root: root.appendingPathComponent("state", isDirectory: true))
        let store = try XCTUnwrap(state.persistence)
        var flow = ProjectFlow(title: "Reduce a downloaded edit", folder: source.path, members: [.claude, .codex])
        flow.step = .executing
        flow.lead = .claude
        flow.paused = true
        var round = FlowRound(key: "r", title: "Round", goal: "Edit sample")
        round.status = .executing
        var task = FlowTask(key: "t", roundKey: round.key, title: "Edit", member: .codex,
                            goal: "Revise sample", files: ["sample.txt", "pending.txt", "kept.txt"])
        task.status = .running
        flow.plan = FlowPlan(objective: "QA", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [task])
        state.archive.projectFlows = [flow]
        let runner = ScriptedRunner()
        let b = Bench(id: flow.id, state: state, runner: runner, flows: coordinator(state, runner), source: source)

        // 4-byte draft (3+1), 5-byte round (3+2), then 3 bytes after reduction.
        // An empty kept addition exposes a premature write to the task baseline.
        let ws = try limitedWorkspace(b, files: 5, bytes: 4)
        let work = try ws.roundFolder(round.id, original: source.path)
        let draft = try ws.taskFolder(task.id, round: round.id)
        let base = ws.tasks.baselineDirectory(task.id)
        let stage = ws.tasks.stageDirectory(task.id)
        let marker = stage.appendingPathComponent("interrupted.json")
        let current = work.appendingPathComponent("sample.txt")
        let proposed = draft.appendingPathComponent("sample.txt")
        let start = base.appendingPathComponent("sample.txt")
        try original.check(start)
        try original.check(ws.rounds.baselineDirectory(round.id).appendingPathComponent("sample.txt"))
        for folder in [work, draft] {
            try member.recreate(folder.appendingPathComponent("sample.txt"))
            try write("", to: folder.appendingPathComponent("kept.txt"))
        }
        let proposalID = try XCTUnwrap(TransactionFiles().entry(at: proposed))
        try write("p", to: draft.appendingPathComponent("pending.txt"))
        try write("ss", to: work.appendingPathComponent("sibling.txt"))
        try write("{", to: stage.appendingPathComponent("write-back.json"))

        let recovery = ProjectLimitRecovery(flow: b.flow, workspace: ws, root: store.root)
        let keep = try XCTUnwrap(recovery.review())
        XCTAssertTrue(keep.uncertain)
        XCTAssertEqual(Set(keep.items.map(\.path)), ["kept.txt", "sample.txt"])
        try recovery.resolve(keep, action: .keep, indices: [])
        let shrink = try XCTUnwrap(recovery.review())
        XCTAssertFalse(shrink.uncertain)
        XCTAssertEqual(shrink.bytes, 5)
        let index = try XCTUnwrap(shrink.items.firstIndex { $0.path == "sample.txt" })
        XCTAssertEqual(shrink.items[index].current, 3)
        XCTAssertEqual(shrink.items[index].replacement, 1)
        try recovery.resolve(shrink, action: .reduce, indices: [index])
        XCTAssertNil(try recovery.review())
        let backups = store.root.appendingPathComponent("round-recovery", isDirectory: true)
        let prior = Set(try fm.contentsOfDirectory(atPath: backups.path))
        XCTAssertEqual(prior, [keep.backup.lastPathComponent, shrink.backup.lastPathComponent])
        let journal = try Data(contentsOf: marker)
        func checkCopies() throws {
            try original.check(owner)
            XCTAssertEqual(try TransactionFiles().entry(at: owner), identity)
            XCTAssertNil(b.text("kept.txt"))
            XCTAssertNil(b.text("pending.txt"))
            XCTAssertNil(b.text("sibling.txt"))
            try reduced.check(current)
            try original.check(start)
            try member.check(proposed)
            XCTAssertEqual(try TransactionFiles().entry(at: proposed), proposalID)
            XCTAssertFalse(exists(base.appendingPathComponent("kept.txt")))
            XCTAssertEqual(try Data(contentsOf: draft.appendingPathComponent("pending.txt")), Data("p".utf8))
            XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("sibling.txt")), Data("ss".utf8))
            XCTAssertFalse(exists(work.appendingPathComponent("pending.txt")))
            for folder in [draft, work] {
                XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("kept.txt")), Data())
            }
        }
        try checkCopies()

        // A low-level caller with no backup callback must still get a conflict.
        // The in-memory plan is disposable. The coordinator will read the same marker.
        let prompt = "Keep the reduced sample and omit pending.txt"
        XCTAssertTrue(b.flows.supplementTask(b.id, member: .codex, text: prompt))
        var plan = try XCTUnwrap(b.flow.plan)
        let merges = try FlowMergeRecovery(workspace: ws, round: round).restore(&plan, whole: true)
        XCTAssertEqual(merges.count, 1)
        XCTAssertEqual(plan.tasks[0].status, .fixing)
        let merge = try XCTUnwrap(merges.first)
        XCTAssertThrowsError(try merge.finish(in: ws.tasks)) {
            guard case WorkspaceError.conflict(let paths) = $0 else { return XCTFail("Unexpected error \($0)") }
            XCTAssertEqual(paths, ["sample.txt"])
        }
        XCTAssertEqual(try Data(contentsOf: marker), journal)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: backups.path)), prior)
        try checkCopies()

        // The retired marker remains authoritative with ordinary workspace limits.
        // The first Continue should stop after saving the draft, without dispatch.
        b.flows.resume(b.id)
        try await waitUntil { !running }
        XCTAssertTrue(runner.requests.isEmpty)
        try checkCopies()
        let added = Set(try fm.contentsOfDirectory(atPath: backups.path)).subtracting(prior)
        XCTAssertEqual(added.count, 1)
        let folder = backups.appendingPathComponent(try XCTUnwrap(added.first), isDirectory: true)
        let saved = try XCTUnwrap(b.flow.plan?.tasks.first)
        XCTAssertEqual(saved.status, .failed)
        XCTAssertNil(saved.failedAt)
        XCTAssertNotNil(saved.retryOnCurrentRound)
        XCTAssertEqual(saved.unsentSupplements, [prompt])
        XCTAssertTrue(saved.error?.contains(folder.path) == true)
        XCTAssertTrue(saved.error?.contains("sample.txt") == true)
        XCTAssertFalse(ws.tasks.wasInterrupted(task.id))
        func checkBackup() throws {
            let data = try Data(contentsOf: folder.appendingPathComponent("files.json"))
            let record = try JSONDecoder().decode(Index.self, from: data)
            XCTAssertEqual(record.project, b.id)
            XCTAssertEqual(record.round, round.id)
            XCTAssertEqual(record.task, task.id)
            XCTAssertTrue(exists(folder.appendingPathComponent("complete")))
            XCTAssertEqual(record.files.map(\.path).sorted(), ["kept.txt", "pending.txt", "sample.txt"])
            for (i, row) in record.files.enumerated() {
                XCTAssertEqual(row.saved, "before-\(i)")
                let copy = folder.appendingPathComponent("before-\(i)")
                if row.path == "sample.txt" {
                    XCTAssertEqual(row.replacement, "after-\(i)")
                    try member.check(copy)
                    try original.check(folder.appendingPathComponent("after-\(i)"))
                } else {
                    XCTAssertNil(row.replacement)
                    XCTAssertEqual(try Data(contentsOf: copy), row.path == "pending.txt" ? Data("p".utf8) : Data())
                }
            }
        }
        try checkBackup()

        try store.save(XCTUnwrap(state.saves.last))
        state.archive = try store.load()
        let reopened = coordinator(state, runner)
        XCTAssertEqual(b.flow.plan?.tasks.first?.retryOnCurrentRound, saved.retryOnCurrentRound)
        XCTAssertTrue(runner.requests.isEmpty)
        try checkCopies()
        runner.script = { request in
            guard request.access == .stagedWrite else { return "FIXTURE-REPORT" }
            XCTAssertEqual(request.agent, .codex)
            XCTAssertTrue(request.prompt.contains(prompt))
            let fresh = URL(fileURLWithPath: request.settings.workspacePath)
            try reduced.check(fresh.appendingPathComponent("sample.txt"))
            XCTAssertEqual(try Data(contentsOf: fresh.appendingPathComponent("sibling.txt")), Data("ss".utf8))
            XCTAssertEqual(try Data(contentsOf: fresh.appendingPathComponent("kept.txt")), Data())
            XCTAssertNil(try TransactionFiles().entry(at: fresh.appendingPathComponent("pending.txt")))
            return "Kept the reduced round unchanged."
        }
        reopened.resume(b.id)
        try await waitUntil { !running }
        XCTAssertEqual(runner.requests.filter { $0.access == .stagedWrite }.count, 1)
        XCTAssertEqual(writes(b, prompt), 1)
        guard b.flow.step == .acceptance else { return XCTFail("No acceptance after explicit retry: \(said)") }
        XCTAssertNil(b.flow.plan?.tasks.first?.retryOnCurrentRound)
        XCTAssertEqual(Set(try reopened.roundChanges(b.id).map(\.path)), ["kept.txt", "sibling.txt"])
        try original.check(owner)
        XCTAssertEqual(try TransactionFiles().entry(at: owner), identity)
        try await acceptAll(b, reopened)
        try original.check(owner)
        XCTAssertEqual(b.text("sibling.txt"), "ss")
        XCTAssertEqual(b.text("kept.txt"), "")
        XCTAssertNil(b.text("pending.txt"))
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: backups.path)), prior.union(added))
        try checkBackup()
    }
}

/// Independent NTFS assertions for the default stream and Zone.Identifier.
private struct ReductionSample: Sendable {
    let bytes: Data
    let mark: Data?

    init(_ text: String, downloaded: Bool) {
        bytes = Data(text.utf8)
        mark = downloaded ? Data("[ZoneTransfer]\r\nZoneId=3\r\nHostUrl=https://example.invalid/file.zip\r\n".utf8) : nil
    }

    func recreate(_ file: URL) throws {
        try FileManager.default.removeItem(at: file)
        try bytes.write(to: file, options: .withoutOverwriting)
        try KeptFileDetails(mark: mark).install(on: file)
        try check(file)
    }

    func check(_ file: URL) throws {
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        try KeptFileDetails(mark: mark).check(file)
    }
}
#endif
