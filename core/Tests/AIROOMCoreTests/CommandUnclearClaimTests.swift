import AIROOMFiles
import AIROOMGit
import AIROOMProcesses
import Foundation
import XCTest
@testable import AIROOMCore

/// What a command room does while nobody can say which file a held path leads to.
@MainActor
final class CommandUnclearClaimTests: XCTestCase {
    private final class Link: @unchecked Sendable {
        private let lock = NSLock()
        private var readable = true
        var isReadable: Bool {
            get { lock.withLock { readable } }
            set { lock.withLock { readable = newValue } }
        }
    }
    /// The delays of the retries, each ended by the test.
    private final class Delays {
        private(set) var asked: [Duration] = []
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func sleep(_ duration: Duration) async {
            asked.append(duration)
            await withCheckedContinuation { waiting.append($0) }
        }
        func end() { let all = waiting; waiting = []; all.forEach { $0.resume() } }
    }

    @MainActor private final class Fixture {
        let root: URL, link = Link(), delays = Delays(), runner = ScriptedRunner()
        let holder = CommandTask(member: .codex, instruction: "hold", status: .running)
        var room: CommandRoom
        var logged: [String] = [], decided: [CommandApprovalDecision] = [], settled: [CommandTask] = []
        private(set) var commits: CommandRoomCommits!
        private(set) var tools: CommandRoomToolCalls!
        private(set) var runs: CommandTaskRuns!
        private(set) var retries: CommandClaimRetries!

        init(root: URL, worktree: CommandWorktree = CommandWorktree()) {
            self.root = root
            room = CommandRoom(title: "Test", goal: "Check", folder: root.path, branch: "command-room/test", commander: .claude,
                               members: [.codex, .claude], status: .running, tasks: [holder])
            room.head = "head"
            let services = CommandRoomServices(runner: runner, worktree: worktree, dataFolder: root, socketFolder: root, toolExecutable: { nil },
                                               settings: { var all = NativeSettings(); all.language = .english; return all },
                                               executor: { $0 == .claude ? .deepseek : .claude }, memberName: { $0.rawValue })
            commits = CommandRoomCommits(services: services, makeLocks: { [link] root in
                FileLockTable(root: root, read: { $0.path.contains("docs") && !link.isReadable ? .unknown : WorktreePath.reader(.default)($0) })
            }) { [weak self] event in
                switch event {
                case .log(_, let text, _, _): self?.logged.append(text)
                case .decidedApproval(_, let decision, _): self?.decided.append(decision)
                default: break
                }
            }
            tools = CommandRoomToolCalls(services: services, commits: commits)
            retries = CommandClaimRetries(sleep: { [delays] in await delays.sleep($0) }) { [weak self] in
                guard let self else { return }
                self.runs.schedule(in: self.context)
            }
            runs = CommandTaskRuns(services: services, commits: commits, claimRetries: retries) { [weak self] task, executor, outcome in
                guard let self else { return }
                await self.runs.runEnded(task, executor: executor, outcome: outcome, in: self.context)
            }
            commits.prepareFileLocks(in: RoomWorkspace(room: room, dataFolder: root)!, pendingApprovals: [])
            XCTAssertEqual(commits.claimFiles(["docs/x.md"], for: holder.id), .granted(["docs/x.md"]))
        }

        var context: CommandTaskRuns.Context {
            .init(readRoom: { self.room }, ensureHub: { StandInToolLink() }, revoke: { _ in }, emit: { event in
                switch event {
                case .edit(let edit): self.room.applyTaskRunEdit(edit)
                case .settled(let task, _, _): self.settled.append(task)
                default: break
                }
            })
        }
        func call(_ call: CommandToolCall, for task: CommandTask) async -> CommandToolReply {
            await tools.handle(.worker(room: room.id, task: task.id), call, readRoom: { self.room }, linkOpen: { true }, apply: { _ in })
        }
        /// A task of a member without tools, so that AI Room claims for it.
        func enqueue() -> CommandTask {
            let task = CommandTask(member: .claude, instruction: "edit", declaredFiles: ["src/x.md", "unrelated.md"])
            runs.enqueue(task, in: context)
            return task
        }
        func status(of task: CommandTask) -> CommandTaskStatus? { room.tasks.first { $0.id == task.id }?.status }
    }

    /// The real git. The links become unreadable with its next call.
    private final class CuttingGit: GitRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var next: (@Sendable () -> Void)?
        func atNextCall(_ action: @escaping @Sendable () -> Void) { lock.withLock { next = action } }
        func run(_ arguments: [String], in directory: URL, input: Data?, environment: [String: String]) throws -> GitResult {
            lock.withLock { let action = next; next = nil; return action }?()
            return try GitProcessRunner().run(arguments, in: directory, input: input, environment: environment)
        }
    }

    private var root: URL!
    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("unclear-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private struct NeverHappened: Error { let what: String }
    private func until(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<2_000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        guard condition() else { throw NeverHappened(what: what) }
    }

    func testAQueuedTaskGoesOnWhenTheDiskAnswersAgain() async throws {
        let room = Fixture(root: root)
        room.link.isReadable = false
        let task = room.enqueue()
        XCTAssertEqual(room.status(of: task), .queued)
        XCTAssertEqual(room.commits.heldFiles(of: task.id), [])
        try await until("the first delay") { room.delays.asked.count == 1 }
        // The room looks at its queue for other reasons as well.
        for _ in 0..<20 { room.runs.schedule(in: room.context) }
        XCTAssertEqual(room.status(of: task), .queued)
        XCTAssertEqual(room.delays.asked, [CommandClaimRetries.delays[0]])

        room.delays.end()
        try await until("the second delay") { room.delays.asked.count == 2 }
        room.link.isReadable = true
        room.delays.end()
        try await until("the run") { room.status(of: task) == .done }
        XCTAssertEqual(room.runner.requests.count, 1)
        XCTAssertEqual(room.commits.heldFiles(of: room.holder.id), ["docs/x.md"])
        XCTAssertEqual(room.delays.asked.count, 2)
    }

    func testATaskWhoseFilesStayUnclearFailsWithTheReason() async throws {
        let room = Fixture(root: root)
        room.link.isReadable = false
        let task = room.enqueue()
        for count in 1...CommandClaimRetries.delays.count {
            try await until("delay \(count)") { room.delays.asked.count == count }
            XCTAssertEqual(room.status(of: task), .queued)
            room.delays.end()
        }
        try await until("the end") { room.status(of: task) == .failed }
        XCTAssertEqual(room.delays.asked, CommandClaimRetries.delays)
        XCTAssertEqual(room.settled.map(\.result), [CommandLogText.pathsUnclear.text("docs/x.md", english: true)])
        XCTAssertEqual(room.commits.heldFiles(of: task.id), [])
        XCTAssertTrue(room.runner.requests.isEmpty)
        // The commander can send it again, with every attempt anew.
        let again = room.enqueue()
        try await until("a new delay") { room.delays.asked.count == CommandClaimRetries.delays.count + 1 }
        XCTAssertEqual(room.status(of: again), .queued)
        XCTAssertEqual(room.delays.asked.last, CommandClaimRetries.delays[0])
        room.delays.end()
    }

    func testAPausedRoomLooksAgainWhenItGoesOnAndACancelledTaskDoesNot() async throws {
        let room = Fixture(root: root)
        room.link.isReadable = false
        let task = room.enqueue()
        try await until("the delay") { room.delays.asked.count == 1 }
        room.room.status = .paused
        room.link.isReadable = true
        room.delays.end()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(room.status(of: task), .queued)
        room.room.status = .running
        room.runs.schedule(in: room.context)
        try await until("the run") { room.status(of: task) == .done }

        room.link.isReadable = false
        let stopped = room.enqueue()
        try await until("another delay") { room.delays.asked.count == 2 }
        room.runs.cancel(stopped.id, running: false, in: room.context)
        room.link.isReadable = true
        room.delays.end()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(room.status(of: stopped), .cancelled)
        XCTAssertEqual(room.runner.requests.count, 1)
    }

    func testAnAnswerEndsTheDelayAndGivesEveryAttemptBack() async throws {
        let delays = Delays(), task = UUID()
        var wakes = 0
        let retries = CommandClaimRetries(sleep: { await delays.sleep($0) }) { wakes += 1 }
        XCTAssertTrue(retries.wait(for: task))
        try await until("the delay") { delays.asked.count == 1 }
        retries.end(for: task)
        delays.end()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(wakes, 0)
        for attempt in 1...CommandClaimRetries.delays.count {
            XCTAssertTrue(retries.wait(for: task))
            try await until("delay \(attempt)") { delays.asked.count == 1 + attempt }
            delays.end()
            try await until("wake \(attempt)") { wakes == attempt }
        }
        XCTAssertEqual(delays.asked, [CommandClaimRetries.delays[0]] + CommandClaimRetries.delays)
        XCTAssertFalse(retries.wait(for: task))
    }

    func testAMemberIsToldWhyAndCanAskAgain() async {
        let room = Fixture(root: root)
        let other = CommandTask(member: .claude, instruction: "edit", status: .running)
        room.room.tasks.append(other)
        room.link.isReadable = false
        let refused = await room.call(.claimFiles(paths: ["src/x.md", "unrelated.md"]), for: other)
        XCTAssertTrue(refused.isError)
        XCTAssertEqual(refused.text, CommandLogText.pathsUnclear.text("docs/x.md", english: true))
        XCTAssertEqual(room.commits.heldFiles(of: other.id), [])
        room.link.isReadable = true
        let claimed = await room.call(.claimFiles(paths: ["src/x.md", "unrelated.md"]), for: other)
        XCTAssertFalse(claimed.isError)

        room.link.isReadable = false
        let commit = await room.call(.commit(path: "src/x.md", message: "x"), for: other)
        XCTAssertTrue(commit.isError)
        XCTAssertEqual(commit.text, CommandLogText.commitUnclear.text("src/x.md", english: true))
        XCTAssertEqual(room.commits.heldFiles(of: other.id), ["src/x.md", "unrelated.md"])
    }

    func testAnApprovalStaysOpenAndKeepsItsFile() async {
        let room = Fixture(root: root), task = UUID()
        let approval = CommandApproval(action: .commit(path: "docs/y.md", change: .deleted, removedFraction: 1), reason: .deletesFile,
                                       taskID: task, snapshot: CommandApprovalSnapshot(before: "old", after: ""))
        room.link.isReadable = false
        // After a relaunch: losing this claim would let another task take the file.
        room.commits.prepareFileLocks(in: RoomWorkspace(room: room.room, dataFolder: root)!, pendingApprovals: [approval])
        XCTAssertEqual(room.commits.heldFiles(of: task), ["docs/y.md"])

        let reply = await room.commits.submitApproval(approval, task: task, path: "docs/y.md") { room.room }
        XCTAssertTrue(reply.isError)
        XCTAssertEqual(room.logged, [CommandLogText.commitUnclear.text("docs/y.md", english: true)], "The owner reads why nothing happened.")
        XCTAssertEqual(room.decided, [])
        XCTAssertEqual(room.commits.heldFiles(of: task), ["docs/y.md"])
    }

    /// Who holds the file is asked again after git prepared the commit.
    func testLinksThatBecomeUnreadableWhileGitWorksStopTheCommitOnly() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: GitProcessRunner.installed.path), "git is not installed")
        let git = CuttingGit(), worktree = CommandWorktree(git: git)
        root = URL(fileURLWithPath: try XCTUnwrap(WorktreePath.resolve(root.path, hops: 0)), isDirectory: true)
        try Data("one\n".utf8).write(to: root.appendingPathComponent("notes.md"))
        try await worktree.ownerRepository.initializeRepository(at: root, excluding: [])
        let room = Fixture(root: root, worktree: worktree), link = room.link
        let workspace = try XCTUnwrap(RoomWorkspace(room: room.room, dataFolder: root))
        room.room.head = try await worktree.createWorkspace(workspace, from: root, branch: room.room.branch, workerExecutors: [.claude])
        try Data("one\ntwo\n".utf8).write(to: workspace.work.appendingPathComponent("notes.md"))
        let task = CommandTask(member: .claude, instruction: "edit", status: .running)
        room.room.tasks.append(task)
        XCTAssertEqual(room.commits.claimFiles(["notes.md"], for: task.id), .granted(["notes.md"]))

        git.atNextCall { link.isReadable = false }
        let commit = await room.call(.commit(path: "notes.md", message: "Add two"), for: task)
        XCTAssertEqual(commit.text, CommandLogText.commitUnclear.text("notes.md", english: true))

        link.isReadable = true
        let prepared = try await worktree.prepareCommit(path: "notes.md", in: workspace, expectedHead: XCTUnwrap(room.room.head))
        let approval = CommandApproval(action: prepared.action, reason: .sensitivePath, taskID: task.id, snapshot: prepared.snapshot)
        git.atNextCall { link.isReadable = false }
        let refused = await room.commits.submitApproval(approval, task: task.id, path: "notes.md") { room.room }
        XCTAssertEqual(refused.text, CommandLogText.commitUnclear.text("notes.md", english: true))
        XCTAssertEqual(room.decided, [])
        XCTAssertEqual(room.commits.heldFiles(of: task.id), ["notes.md"])

        link.isReadable = true
        let approved = await room.commits.submitApproval(approval, task: task.id, path: "notes.md") { room.room }
        XCTAssertFalse(approved.isError, approved.text)
        XCTAssertEqual(room.decided, [.approved])
    }
}
