#if os(Windows)
import AIROOMFiles
import Foundation
import WinSDK
import XCTest
@testable import AIROOMCore

/// A member recreated a downloaded file. The interrupted round has the same
/// bytes, either written in place or installed by deleting and recreating it.
@MainActor
final class WindowsKeptFileTests: ProjectFlowBenchCase {
    private let download = KeptFileDetails(mark: Data("[ZoneTransfer]\r\nZoneId=3\r\nHostUrl=https://example.invalid/sample.zip\r\n".utf8))

    func testKeepMarkedRoundAndResumeUnmarkedDraft() async throws {
        try await exercise(.keep, original: download, editedInPlace: true)
    }

    func testKeepRecreatedRoundAndResumeUnmarkedDraft() async throws {
        try await exercise(.keep, original: download, editedInPlace: false)
    }

    func testWithdrawMarkedRoundAndResumeUnmarkedDraft() async throws {
        try await exercise(.withdraw, original: download, editedInPlace: true)
    }

    func testWithdrawRecreatedRoundAndResumeUnmarkedDraft() async throws {
        try await exercise(.withdraw, original: download, editedInPlace: false)
    }

    func testKeepAfterRepeatedContinueAndReopenSendsSupplementOnce() async throws {
        try await exercise(.keep, original: download, editedInPlace: true, reopen: true)
    }

    func testKeepWithOnlyPinnedDifference() async throws {
        try await exercise(.keep, original: KeptFileDetails(flags: DWORD(FILE_ATTRIBUTE_PINNED)), editedInPlace: true)
    }

    func testKeepWithOnlyIndexingDifference() async throws {
        try await exercise(.keep, original: KeptFileDetails(flags: DWORD(FILE_ATTRIBUTE_NOT_CONTENT_INDEXED)), editedInPlace: false)
    }

    func testKeptBaselineDownloadDoesNotReplayOverSibling() async throws {
        try mergeBesideSibling(download)
    }

    func testPrivateBaselineFlagsDoNotReplayOverSibling() async throws {
        try mergeBesideSibling(KeptFileDetails(flags: DWORD(FILE_ATTRIBUTE_PINNED | FILE_ATTRIBUTE_NOT_CONTENT_INDEXED)))
    }

    /// The reviewed bytes have reached the round. A different download stream or
    /// indexing policy on A's private baseline must not turn them into a new edit.
    private func mergeBesideSibling(_ details: KeptFileDetails) throws {
        let b = try interruptedProject()
        let ws = try limitedWorkspace(b)
        let round = try XCTUnwrap(b.flow.activeRound?.id), task = try XCTUnwrap(b.flow.plan?.tasks.first?.id)
        let owner = b.source.appendingPathComponent("sample.txt")
        let original = try Data(contentsOf: owner)
        try details.install(on: owner)
        let target = try ws.roundFolder(round, original: b.source.path)
        let current = target.appendingPathComponent("sample.txt")
        let work = try ws.taskFolder(task, round: round)
        let proposal = work.appendingPathComponent("sample.txt")
        let baseline = ws.tasks.baselineDirectory(task).appendingPathComponent("sample.txt")
        let reviewed = Data("Kept A".utf8)
        try recreate(proposal, with: reviewed)
        try recreate(current, with: reviewed)
        try details.install(on: baseline)
        let changes = KeptTaskChanges(ws.tasks.stageDirectory(task), copies: ws.tasks.copies)
        let note = try changes.confirmation([.init(path: "sample.txt", before: current, after: baseline)])
        try changes.align(note, task: task, tasks: ws.tasks, round: target,
                          expand: { _ in XCTFail("Unexpected reduction") }, checkpoint: { _ in })

        // Exercise ReplaceFile's stream inheritance directly. Seed the flag-only
        // fixture after alignment too, independent of the volume's copy policy.
        if details.flags != 0 { try details.install(on: baseline) }
        try details.check(baseline)
        try KeptFileDetails().check(proposal)
        XCTAssertEqual(try Data(contentsOf: baseline), reviewed)
        XCTAssertEqual(try Data(contentsOf: proposal), reviewed)
        XCTAssertNotEqual(try RecoveryIntegrity.undoDetails(baseline), try RecoveryIntegrity.undoDetails(proposal))
        XCTAssertTrue(try ws.tasks.changes(id: task).isEmpty)

        let sibling = Foundation.UUID()
        let other = try ws.taskFolder(sibling, round: round).appendingPathComponent("sample.txt")
        let later = Data("Later B".utf8)
        try recreate(other, with: later)
        XCTAssertEqual(try ws.mergeTask(sibling, round: round).map(\.path), ["sample.txt"])
        let identity = try XCTUnwrap(TransactionFiles().entry(at: current))
        try write("A supplement", to: work.appendingPathComponent("pending.txt"))
        XCTAssertEqual(try ws.tasks.changes(id: task).map(\.path), ["pending.txt"])
        XCTAssertEqual(try ws.mergeTask(task, round: round, supplements: 1).map(\.path), ["pending.txt"])
        XCTAssertEqual(try ws.merged(task, round: round), 1)
        XCTAssertEqual(try TransactionFiles().entry(at: current), identity)
        XCTAssertEqual(try Data(contentsOf: current), later)
        XCTAssertEqual(try Data(contentsOf: owner), original)
        try details.check(owner)
        try ws.acceptRound(round, original: b.source.path, reported: ws.roundChanges(round))
        XCTAssertEqual(try Data(contentsOf: owner), later)
        XCTAssertEqual(b.text("pending.txt"), "A supplement")
        try details.check(owner)
    }

    private func interruptedProject() throws -> Bench {
        let source = try makeSource()
        let state = try FailingState(root: root.appendingPathComponent("state", isDirectory: true))
        var flow = ProjectFlow(title: "Resume edit", folder: source.path, members: [.claude, .codex])
        flow.lead = .claude
        flow.step = .executing
        flow.paused = true
        var round = FlowRound(key: "r", title: "Round", goal: "Edit sample")
        round.status = .executing
        var task = FlowTask(key: "t", roundKey: round.key, title: "Edit", member: .codex,
                            goal: "Update the fixture", files: ["sample.txt", "pending.txt"])
        task.status = .running
        flow.plan = FlowPlan(objective: "QA", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [task])
        state.archive.projectFlows = [flow]
        let runner = ScriptedRunner()
        return Bench(id: flow.id, state: state, runner: runner, flows: coordinator(state, runner), source: source)
    }

    private func exercise(_ action: RoundLimitReview.Action, original: KeptFileDetails,
                          editedInPlace: Bool, reopen: Bool = false) async throws {
        let b = try interruptedProject()
        let store = try XCTUnwrap(b.state.persistence)
        let owner = b.source.appendingPathComponent("sample.txt")
        let first = try Data(contentsOf: owner), edited = Data("Member edit".utf8)
        try original.install(on: owner)
        let identity = try XCTUnwrap(TransactionFiles().entry(at: owner))
        func unchangedOwner() throws {
            XCTAssertEqual(try TransactionFiles().entry(at: owner), identity)
            XCTAssertEqual(try Data(contentsOf: owner), first)
            try original.check(owner)
            XCTAssertNil(b.text("sibling.txt"))
            XCTAssertNil(b.text("pending.txt"))
        }

        // Each copy fits independently. Adding pending.txt to this round would need a third slot.
        let ws = try limitedWorkspace(b, files: 2)
        let round = try XCTUnwrap(b.flow.activeRound?.id), task = try XCTUnwrap(b.flow.plan?.tasks.first?.id)
        let target = try ws.roundFolder(round, original: b.source.path)
        let current = target.appendingPathComponent("sample.txt")
        let draft = try ws.taskFolder(task, round: round)
        let proposal = draft.appendingPathComponent("sample.txt")
        let start = ws.tasks.baselineDirectory(task).appendingPathComponent("sample.txt")
        // CopyFileW can drop NOT_CONTENT_INDEXED. Seed the attribute-only fixtures explicitly.
        for file in [current, proposal, start] {
            if original.flags != 0 { try original.install(on: file) }
            try original.check(file)
        }
        let plain = KeptFileDetails()
        try recreate(proposal, with: edited)
        try plain.check(proposal)
        if editedInPlace {
            let handle = try FileHandle(forWritingTo: current)
            defer { try? handle.close() }
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: edited)
        } else {
            try recreate(current, with: edited)
        }
        let installed = editedInPlace ? original : plain
        try installed.check(current)
        let sibling = target.appendingPathComponent("sibling.txt"), pending = draft.appendingPathComponent("pending.txt")
        try write("Earlier task", to: sibling)
        try write("Uninstalled", to: pending)
        try write("{", to: ws.tasks.stageDirectory(task).appendingPathComponent("write-back.json"))

        let recovery = ProjectLimitRecovery(flow: b.flow, workspace: ws, root: store.root)
        let review = try XCTUnwrap(recovery.review())
        XCTAssertTrue(review.uncertain)
        XCTAssertEqual(review.items.map(\.path), ["sample.txt"])
        let backup = review.backup.appendingPathComponent("before-0")
        XCTAssertEqual(try Data(contentsOf: backup), edited)
        try installed.check(backup)
        XCTAssertEqual(try Data(contentsOf: review.backup.appendingPathComponent("after-0")), first)
        try recovery.resolve(review, action: action, indices: [])
        let expectedStart = action == .keep ? edited : first
        func checkDecision() throws {
            try unchangedOwner()
            XCTAssertEqual(try Data(contentsOf: current), expectedStart)
            if editedInPlace || action == .keep { try installed.check(current) }
            XCTAssertEqual(try Data(contentsOf: proposal), edited)
            try plain.check(proposal)
            XCTAssertEqual(try Data(contentsOf: pending), Data("Uninstalled".utf8))
            XCTAssertEqual(try Data(contentsOf: sibling), Data("Earlier task".utf8))
            XCTAssertFalse(exists(target.appendingPathComponent("pending.txt")))
        }
        try checkDecision()

        var flows = b.flows
        if reopen {
            for _ in 0..<2 {
                flows.resume(b.id)
                try await waitUntil { !running }
                XCTAssertFalse(b.runner.requests.contains { $0.access == .stagedWrite })
                XCTAssertEqual(b.flow.plan?.tasks.first?.status, .failed)
                XCTAssertEqual(b.flow.plan?.tasks.first?.failedAt, .fixing)
                XCTAssertTrue(ws.tasks.wasInterrupted(task))
                try checkDecision()
                try store.save(b.state.archive)
                b.state.archive = try store.load()
                flows = coordinator(b.state, b.runner)
            }
        }
        // In both cases the member is explicitly asked to keep the draft edit
        // and remove only the unfinished addition.
        let prompt = "Keep the member edit and drop pending.txt"
        b.runner.script = { request in
            guard request.access == .stagedWrite else { return "FIXTURE-REPORT" }
            XCTAssertEqual(request.agent, .codex)
            XCTAssertTrue(request.prompt.contains(prompt))
            XCTAssertTrue(PathRules.windows.isSame(request.settings.workspacePath, draft.path))
            XCTAssertEqual(try Data(contentsOf: start), expectedStart)
            XCTAssertEqual(try Data(contentsOf: proposal), edited)
            try plain.check(proposal)
            XCTAssertEqual(try Data(contentsOf: pending), Data("Uninstalled".utf8))
            try FileManager.default.removeItem(at: pending)
            return "Kept the edit only."
        }
        XCTAssertTrue(flows.supplementTask(b.id, member: .codex, text: prompt))
        if reopen {
            let held = hold(b.runner) { $0.access == .stagedWrite }
            defer { held.finish() }
            flows.resume(b.id)
            try await waitUntil { !running || b.runner.requests.contains { $0.access == .stagedWrite } }
            XCTAssertTrue(running, "Expected the member to be waiting on the retained draft")
            if running {
                try checkDecision()
                flows.resume(b.id)
            }
        } else {
            flows.resume(b.id)
        }
        try await waitUntil { !running }
        XCTAssertEqual(b.runner.requests.filter { $0.access == .stagedWrite }.count, 1)
        XCTAssertEqual(writes(b, prompt), 1)
        guard b.flow.step == .acceptance else { return XCTFail("Did not reach acceptance: \(said)") }
        XCTAssertFalse(ws.tasks.wasInterrupted(task))
        XCTAssertEqual(try ws.merged(task, round: round), 1)
        XCTAssertEqual(try Data(contentsOf: current), edited)
        if editedInPlace || action == .keep { try installed.check(current) }
        XCTAssertEqual(try Data(contentsOf: sibling), Data("Earlier task".utf8))
        XCTAssertFalse(exists(target.appendingPathComponent("pending.txt")))
        try unchangedOwner()
        try await acceptAll(b, flows)
        XCTAssertEqual(try Data(contentsOf: owner), edited)
        try original.check(owner)
        XCTAssertEqual(b.text("sibling.txt"), "Earlier task")
        XCTAssertNil(b.text("pending.txt"))

        // A subsequent unmarked replacement and a repeated acceptance must
        // both leave the owner's exact download stream and attributes intact.
        let next = Foundation.UUID()
        let nextWork = try ws.roundFolder(next, original: b.source.path)
        let later = nextWork.appendingPathComponent("sample.txt"), revised = Data("Later edit".utf8)
        try recreate(later, with: revised)
        try plain.check(later)
        let changes = try ws.roundChanges(next)
        XCTAssertEqual(changes.map(\.path), ["sample.txt"])
        for _ in 0..<2 {
            try ws.acceptRound(next, original: b.source.path, reported: changes)
            XCTAssertEqual(try Data(contentsOf: owner), revised)
            try original.check(owner)
            XCTAssertEqual(b.text("sibling.txt"), "Earlier task")
            XCTAssertNil(b.text("pending.txt"))
        }
        XCTAssertEqual(try Data(contentsOf: backup), edited)
        try installed.check(backup)
    }

    private func recreate(_ file: URL, with bytes: Data) throws {
        try FileManager.default.removeItem(at: file)
        try bytes.write(to: file, options: .withoutOverwriting)
        try KeptFileDetails().install(on: file)
    }

    /// A reduction would overwrite an existing draft. Permission to change
    /// the internal starting bytes must never extend to its download metadata.
    func testReductionRefusesToStripDownloadFromExistingDraft() async throws {
        try refuseDraftChange(download)
    }

    func testReductionRefusesToStripAttributesFromExistingDraft() async throws {
        try refuseDraftChange(KeptFileDetails(flags: DWORD(FILE_ATTRIBUTE_PINNED | FILE_ATTRIBUTE_NOT_CONTENT_INDEXED)))
    }

    private func refuseDraftChange(_ details: KeptFileDetails) throws {
        let b = try interruptedProject()
        let ws = try limitedWorkspace(b)
        let round = try XCTUnwrap(b.flow.activeRound?.id), task = try XCTUnwrap(b.flow.plan?.tasks.first?.id)
        let owner = b.source.appendingPathComponent("sample.txt")
        try KeptFileDetails().install(on: owner)
        let target = try ws.roundFolder(round, original: b.source.path)
        let current = target.appendingPathComponent("sample.txt")
        try KeptFileDetails().install(on: current)
        let draft = try ws.taskFolder(task, round: round).appendingPathComponent("sample.txt")
        let kept = Data("Kept draft".utf8)
        try recreate(draft, with: kept)
        try details.install(on: draft)
        let identity = try XCTUnwrap(TransactionFiles().entry(at: draft))
        let changes = KeptTaskChanges(ws.tasks.stageDirectory(task), copies: ws.tasks.copies)
        let edit = WorkspaceDirectory.Edit(path: "sample.txt", before: draft, after: current)
        var note = try changes.confirmation([edit])
        XCTAssertTrue(try changes.reducing([edit], from: &note))
        XCTAssertThrowsError(try changes.align(note, task: task, tasks: ws.tasks, round: target,
                                              expand: { _ in XCTFail("Unexpected additional reduction") }, checkpoint: { _ in })) {
            guard let overlap = $0 as? KeptTaskChanges.Overlap, case .conflict(let paths) = overlap.cause
            else { return XCTFail("Unexpected error \($0)") }
            XCTAssertEqual(overlap.paths, ["sample.txt"])
            XCTAssertEqual(paths, ["sample.txt"])
        }
        XCTAssertEqual(try TransactionFiles().entry(at: draft), identity)
        XCTAssertEqual(try Data(contentsOf: draft), kept)
        try details.check(draft)
        for file in [current, owner] {
            XCTAssertEqual(try Data(contentsOf: file), Data("Original fixture".utf8))
            try KeptFileDetails().check(file)
        }
    }
}

/// Query NTFS directly. Failure to read a stream is distinct from its absence.
struct KeptFileDetails: Sendable {
    let mark: Data?
    let flags: DWORD

    init(mark: Data? = nil, flags: DWORD = 0) {
        self.mark = mark
        self.flags = flags
    }

    func install(on file: URL) throws {
        let path = try XCTUnwrap(WindowsLandingPath.extended(file))
        if let mark { _ = try stream(path, writing: mark) }
        let ok = path.withCString(encodedAs: UTF16.self) {
            SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_ARCHIVE) | flags)
        }
        guard ok else { throw NSError(domain: "attributes", code: Int(GetLastError())) }
        try check(file)
    }

    func check(_ url: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let path = try XCTUnwrap(WindowsLandingPath.extended(url))
        let bits = path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        guard bits != DWORD.max else { throw NSError(domain: "attributes", code: Int(GetLastError())) }
        let mask = DWORD(FILE_ATTRIBUTE_PINNED | FILE_ATTRIBUTE_NOT_CONTENT_INDEXED | FILE_ATTRIBUTE_HIDDEN)
        XCTAssertEqual(bits & mask, flags, file: file, line: line)
        XCTAssertEqual(try stream(path), mark, file: file, line: line)
    }

    private func stream(_ path: String, writing: Data? = nil) throws -> Data? {
        let handle = (path + ":Zone.Identifier").withCString(encodedAs: UTF16.self) {
            CreateFileW($0, writing == nil ? DWORD(GENERIC_READ) : DWORD(GENERIC_WRITE),
                        DWORD(FILE_SHARE_READ | FILE_SHARE_DELETE), nil, writing == nil ? DWORD(OPEN_EXISTING) : DWORD(CREATE_ALWAYS),
                        DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else {
            let error = GetLastError()
            if writing == nil, error == DWORD(ERROR_FILE_NOT_FOUND) { return nil }
            throw NSError(domain: "Zone.Identifier", code: Int(error))
        }
        defer { CloseHandle(handle) }
        var count: DWORD = 0
        if let writing {
            let ok = writing.withUnsafeBytes { WriteFile(handle, $0.baseAddress, DWORD($0.count), &count, nil) }
            guard ok, count == writing.count else { throw CocoaError(.fileWriteUnknown) }
            return writing
        }
        var size = LARGE_INTEGER()
        guard GetFileSizeEx(handle, &size), (0...4096).contains(size.QuadPart) else { throw CocoaError(.fileReadUnknown) }
        var data = Data(count: Int(size.QuadPart))
        if !data.isEmpty {
            let ok = data.withUnsafeMutableBytes { ReadFile(handle, $0.baseAddress, DWORD($0.count), &count, nil) }
            guard ok, count == data.count else { throw CocoaError(.fileReadUnknown) }
        }
        return data
    }
}
#endif
