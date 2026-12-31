import Foundation
import XCTest
@testable import AIROOMCore

/// A whole command room with stand-in CLIs: the real git, the real tool
/// socket and lock table, scripted workers and commander.
@MainActor
final class CommandRoomEngineTests: XCTestCase {
    private var sandbox: URL!
    private var repository: URL!
    private var runner: ScriptedRunner!
    private var commanders: Commanders!
    private let fm = FileManager.default

    private let tess = MemberID(rawValue: "m-tess") // Claude Code: claims and commits itself
    private let tom = MemberID(rawValue: "m-tom")   // Claude Code
    private let pat = MemberID(rawValue: "m-pat")   // ZCode: no tools, AI Room commits for it
    private let boss = MemberID(rawValue: "m-boss") // the commander
    private let goal = "Tidy the notes"

    final class Commanders: @unchecked Sendable {
        var all: [StandInCommander] = []
        var last: StandInCommander { all.last! }
    }

    override func setUp() async throws {
        try XCTSkipUnless(fm.isExecutableFile(atPath: GitProcessRunner.installed.path), "git is not installed")
        var folder = fm.temporaryDirectory.appendingPathComponent("airoom-engine-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        folder = URL(fileURLWithPath: WorktreePath.resolve(folder.path, hops: 0)!, isDirectory: true)
        sandbox = folder
        repository = folder.appendingPathComponent("project", isDirectory: true)
        try write("brief\n", "brief.txt", in: repository)
        try write("line 1\nline 2\nline 3\nline 4\n", "notes.md", in: repository)
        try await CommandWorktree().ownerRepository.initializeRepository(at: repository, excluding: [])
        runner = ScriptedRunner()
        commanders = Commanders()
    }

    override func tearDown() async throws {
        if let sandbox { try? fm.removeItem(at: sandbox) }
    }

    private func write(_ text: String, _ path: String, in root: URL) throws {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @discardableResult
    private func git(_ arguments: [String], in directory: URL) throws -> String {
        let result = try GitProcessRunner().run(arguments, in: directory, input: nil)
        XCTAssertTrue(result.succeeded, "git \(arguments) failed: \(result.stderr)")
        return result.output
    }

    private func makeEngine(budget: Int = 0, room existing: CommandRoom? = nil,
                            worktree: CommandWorktree = CommandWorktree(),
                            openToolLink: @escaping CommandRoomToolLinkFactory = CommandHub.openForRoom,
                            toolExecutable: @escaping () -> URL? = { URL(fileURLWithPath: "/usr/bin/true") },
                            checkCommander: @escaping () throws -> Void = {},
                            executor: (@MainActor (MemberID) -> Executor)? = nil,
                            unavailable: @escaping @MainActor (MemberID) -> String? = { _ in nil },
                            quotaFailure: @escaping @MainActor (MemberID, Executor, String) -> Void = { _, _, _ in }) -> CommandRoomEngine {
        let names = ["m-tess": "Tess", "m-tom": "Tom", "m-pat": "Pat", "m-boss": "Boss"]
        let pat = self.pat
        let commanders = self.commanders!
        let services = CommandRoomServices(
            runner: runner, worktree: worktree, dataFolder: sandbox.appendingPathComponent("support", isDirectory: true),
            socketFolder: fm.temporaryDirectory, toolExecutable: toolExecutable,
            settings: { NativeSettings() }, executor: executor ?? { $0 == pat ? .zcode : .claude },
            memberName: { names[$0.rawValue] ?? $0.rawValue }, unavailable: unavailable, quotaFailure: quotaFailure,
            makeCommander: { _, _, plan, _, _, _ in
                try checkCommander()
                let commander = StandInCommander(secret: plan.claudeEnvironment[CommandHub.secretVariable] ?? "")
                commanders.all.append(commander)
                return commander
            }, openToolLink: openToolLink)
        let room = existing ?? CommandRoom(title: "Notes", goal: goal, folder: repository.path, commander: boss,
                                           members: [tess, tom, pat], budget: CommandBudget(limit: budget))
        return CommandRoomEngine(room: room, services: services)
    }

    /// Ends the test when the condition never holds: what follows would read things that are not there.
    /// The time is for each of the `steps`, when real git takes several to get there.
    private func until(_ what: String, timeout: TimeInterval = 10, steps: () -> Int = { 0 }, line: UInt = #line,
                       _ condition: () -> Bool) async throws {
        var deadline = Date().addingTimeInterval(timeout), seen = steps()
        while !condition() {
            if steps() > seen { seen = steps(); deadline = Date().addingTimeInterval(timeout) }
            guard Date() < deadline else {
                XCTFail("timed out waiting for \(what); \(soFar)", line: line)
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private var soFar: String {
        "messages to each commander: \(commanders.all.map(\.sent.count)), runs of workers: \(runner.requests.count)"
    }

    /// Waits as commanders are told to: `wait` may answer that a task is still going, and is then asked again.
    /// The minute is only for a task that never ends. How long real git takes in one is not what the tests are about.
    @discardableResult
    private func finish(_ id: String, with tools: ToolClient, asking seconds: Int = 10, line: UInt = #line) async throws -> String {
        let deadline = Date().addingTimeInterval(60)
        while true {
            let reply = await tools.call("wait", ["task_ids": [id], "timeout_seconds": seconds]) ?? "The link is closed."
            if reply.hasPrefix(id) { return reply }
            guard reply.hasPrefix("還沒結束"), Date() < deadline else {
                let status = await tools.call("task_status", ["task_id": id]) ?? "The link is closed."
                XCTFail("The task did not end. wait: \(reply)\ntask_status: \(status)\n\(soFar)", line: line)
                throw CancellationError()
            }
        }
    }

    private func commandTools(_ engine: CommandRoomEngine) throws -> ToolClient {
        try ToolClient(path: XCTUnwrap(engine.socketPath), secret: commanders.last.secret, server: .command)
    }

    private func taskID(in reply: String?) throws -> String {
        let text = try XCTUnwrap(reply)
        let pattern = try NSRegularExpression(pattern: "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
        let match = try XCTUnwrap(pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), text)
        return String(text[Range(match.range, in: text)!])
    }

    // MARK: The happy path

    private final class GatedGit: GitRunning, @unchecked Sendable {
        let operation: String
        let release = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var entered = false, taken = 0
        var isWaiting: Bool { lock.withLock { entered } }
        var steps: Int { lock.withLock { taken } }

        init(_ operation: String) { self.operation = operation }

        func run(_ arguments: [String], in directory: URL, input: Data?, environment: [String: String]) throws -> GitResult {
            lock.withLock { taken += 1 }
            if arguments.contains(operation), lock.withLock({ () -> Bool in
                guard !entered else { return false }
                entered = true
                return true
            }) {
                guard release.wait(timeout: .now() + 10) == .success else { throw GitRunError.timedOut(arguments) }
            }
            return try GitProcessRunner().run(arguments, in: directory, input: input, environment: environment)
        }
    }

    func testAToolLinkStartupFailureCanBeRetriedAndTheLinkStopsWithTheRoom() async throws {
        let link = StandInToolLink()
        var attempts = 0
        let engine = makeEngine(openToolLink: { folder, _ in
            XCTAssertEqual(folder, self.fm.temporaryDirectory)
            attempts += 1
            if attempts == 1 { throw CocoaError(.fileWriteNoPermission) }
            return link
        })
        do {
            try await engine.start()
            XCTFail("Expected a tool-link startup error")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteNoPermission)
        }
        XCTAssertNil(engine.socketPath)
        XCTAssertTrue(commanders.all.isEmpty)

        try await engine.start()
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(engine.socketPath, link.path)
        XCTAssertEqual(link.registered, [.commander(room: engine.room.id)])
        XCTAssertEqual(commanders.all.last?.secret, "fixture-secret")
        engine.stopAll()
        XCTAssertNil(engine.socketPath)
        XCTAssertTrue(link.stopped)
    }

    func testEarlyCommanderFailuresLeaveThePreparedRoomReadyToRetry() async throws {
        enum LaunchFailure: Error { case missingCLI }
        for hasTool in [false, true] {
            var canStart = false
            let engine = makeEngine(toolExecutable: {
                (hasTool || canStart) ? URL(fileURLWithPath: "/usr/bin/true") : nil
            }, checkCommander: {
                if !canStart { throw LaunchFailure.missingCLI }
            })
            do {
                try await engine.start()
                XCTFail("The commander should be unavailable")
            } catch {
                XCTAssertEqual(engine.room.status, .paused)
                XCTAssertFalse(engine.hasCommander)
            }
            let branch = engine.room.branch
            XCTAssertFalse(branch.isEmpty)
            let workspace = engine.workspace
            canStart = true
            try await engine.resume()
            XCTAssertEqual(engine.room.status, .running)
            XCTAssertTrue(engine.hasCommander)
            XCTAssertEqual(engine.room.branch, branch)
            XCTAssertEqual(engine.workspace, workspace)
            engine.stopAll()
        }
    }

    func testEndDuringWorkspaceCreationDoesNotLaunchTheCommander() async throws {
        let git = GatedGit("clone")
        let engine = makeEngine(worktree: CommandWorktree(git: git))
        let starting = Task { try await engine.start() }
        try await until("the initial clone", timeout: 3, steps: { git.steps }) { git.isWaiting }
        engine.end()
        git.release.signal()
        do { try await starting.value; XCTFail("The pending start should be cancelled.") }
        catch is CancellationError {}
        XCTAssertEqual(engine.room.status, .stopped)
        XCTAssertNotNil(engine.room.head, "The completed checkout is kept in the record.")
        XCTAssertTrue(commanders.all.isEmpty)
        XCTAssertEqual(engine.room.budget.used, 0)
    }

    func testDeliveryWaitsForAnAlreadyStartedCommit() async throws {
        let git = GatedGit("commit-tree")
        let engine = makeEngine(worktree: CommandWorktree(git: git))
        runner.script = { request in
            let link = try XCTUnwrap(request.options.workerLink)
            let tools = try ToolClient(path: link.path, secret: link.secret, server: .worktree)
            _ = await tools.call("claim_files", ["paths": ["notes.md"]])
            let notes = URL(fileURLWithPath: request.settings.workspacePath).appendingPathComponent("notes.md")
            let original = try String(contentsOf: notes, encoding: .utf8)
            try Data((original + "one more line\n").utf8).write(to: notes)
            return await tools.call("commit", ["path": "notes.md", "message": "Add a line"]) ?? ""
        }
        try await engine.start()
        let old = try XCTUnwrap(engine.room.head)
        let tools = try commandTools(engine)
        _ = await tools.call("dispatch", ["member": "Tess", "instruction": "Add a line"])
        try await until("the commit starting", timeout: 3, steps: { git.steps }) { git.isWaiting }
        let stopped = Task { await engine.stopForDelivery(); return engine.room.head }
        try await until("the delivery pause", timeout: 3) { engine.room.status == .paused }
        XCTAssertEqual(engine.room.head, old)
        git.release.signal()
        let head = await stopped.value
        XCTAssertNotEqual(head, old)
        XCTAssertEqual(engine.room.tasks.first?.commits, head.map { [$0] })
    }

    func testAWorkerClaimsCommitsAndTheCommanderHearsTheResult() async throws {
        runner.script = { request in
            let link = try XCTUnwrap(request.options.workerLink)
            let tools = try ToolClient(path: link.path, secret: link.secret, server: .worktree)
            let notes = URL(fileURLWithPath: request.settings.workspacePath).appendingPathComponent("notes.md")
            let claim = await tools.call("claim_files", ["paths": ["notes.md"]]) ?? "nil"
            try Data("line 1\nline 2\nline 3\nline 4\nline 5\n".utf8).write(to: notes)
            let commit = await tools.call("commit", ["path": "notes.md", "message": "Add a fifth line"]) ?? "nil"
            return "Added a line.\n\(claim)\n\(commit)"
        }
        let engine = makeEngine()
        try await engine.start()
        XCTAssertEqual(engine.room.status, .running)
        let workspace = try XCTUnwrap(engine.workspace)
        let commander = commanders.last
        XCTAssertTrue(commander.started)
        try await until("the brief") { commander.sent.count == 1 }
        XCTAssertTrue(commander.sent[0].contains(goal))

        let tools = try commandTools(engine)
        let dispatched = await tools.call("dispatch", ["member": "Tess", "instruction": "Add a line to notes.md"])
        let id = try taskID(in: dispatched)
        let waited = try await finish(id, with: tools)
        XCTAssertTrue(waited.contains("完成"), waited)

        let task = try XCTUnwrap(engine.room.tasks.first)
        XCTAssertEqual(task.status, .done)
        XCTAssertEqual(task.commits.count, 1)
        XCTAssertTrue(task.result.contains("已申請"), task.result)
        XCTAssertTrue(task.result.contains("已提交"), task.result)
        XCTAssertEqual(engine.room.head, task.commits.first)
        let scoped = ["--git-dir=\(workspace.gitDirectory.path)", "--work-tree=\(workspace.work.path)"]
        let message = try git(scoped + ["log", "-1", "--format=%B"], in: workspace.work)
        XCTAssertTrue(message.hasPrefix("Add a fifth line"), message)
        XCTAssertTrue(message.contains("AIROOM-Task: \(task.id.uuidString)"), message)
        XCTAssertTrue(message.contains("AIROOM-Member: Tess"), message)
        XCTAssertEqual(try git(scoped + ["status", "--porcelain"], in: workspace.work), "")

        let request = try XCTUnwrap(runner.requests.first)
        XCTAssertEqual(request.access, .inPlace)
        XCTAssertEqual(request.settings.workspacePath, workspace.work.path)
        let shielded = try XCTUnwrap(request.options.worker?.shielded)
        XCTAssertTrue(shielded.contains(repository.appendingPathComponent(".git").path), "\(shielded)")
        XCTAssertTrue(shielded.contains(repository.appendingPathComponent("brief.txt").path), "\(shielded)")
        XCTAssertFalse(shielded.contains { workspace.work.path.hasPrefix($0) }, "the worker's own folder stays readable")

        try await until("the task event") { commander.sent.count == 2 }
        XCTAssertTrue(commander.sent[1].contains("[AI Room]"), commander.sent[1])
        XCTAssertEqual(engine.room.budget.used, 3, "the brief, the task and the event are one call each")
    }

    func testATaskThatOutlastsOneWaitIsReportedByALaterOne() async throws {
        let release = Gate()
        runner.script = { _ in await release.wait(); return "It took a while." }
        let engine = makeEngine()
        defer { release.open(); engine.stopAll() }
        try await engine.start()
        let tools = try commandTools(engine)
        let id = try taskID(in: await tools.call("dispatch", ["member": "Tom", "instruction": "Take your time"]))
        let early = await tools.call("wait", ["task_ids": [id], "timeout_seconds": 1]) ?? ""
        XCTAssertTrue(early.hasPrefix("還沒結束") && early.contains(id), early)
        let asked = Task { try await finish(id, with: tools, asking: 1) }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        release.open()
        let reply = try await asked.value
        XCTAssertTrue(reply.contains("完成") && reply.contains("It took a while."), reply)
    }

    func testAMemberWithoutToolsGetsItsFilesClaimedAndCommittedForIt() async throws {
        runner.script = { request in
            XCTAssertNil(request.options.worker?.tools)
            let work = URL(fileURLWithPath: request.settings.workspacePath)
            try Data("line 1\nline 2\nline 3\nline 4\nnew\n".utf8).write(to: work.appendingPathComponent("notes.md"))
            try Data("stray\n".utf8).write(to: work.appendingPathComponent("extra.txt"))
            return "Added a closing line to the notes.\nAlso made a scratch file."
        }
        let engine = makeEngine()
        try await engine.start()
        let workspace = try XCTUnwrap(engine.workspace)
        let tools = try commandTools(engine)

        let refused = await tools.call("dispatch", ["member": "Pat", "instruction": "Close the notes"]) ?? ""
        XCTAssertTrue(refused.hasPrefix("ERROR:") && refused.contains("files"), refused)
        XCTAssertTrue(engine.room.tasks.isEmpty)

        let dispatched = await tools.call("dispatch", ["member": "Pat", "instruction": "Close the notes", "files": ["notes.md"]])
        let id = try taskID(in: dispatched)
        try await finish(id, with: tools)
        let task = try XCTUnwrap(engine.room.tasks.first)
        XCTAssertEqual(task.status, .done)
        XCTAssertEqual(task.commits.count, 1)
        XCTAssertEqual(task.unclaimedChanges, ["extra.txt"])
        XCTAssertTrue(try XCTUnwrap(runner.requests.first).prompt.contains("notes.md"))
        let scoped = ["--git-dir=\(workspace.gitDirectory.path)", "--work-tree=\(workspace.work.path)"]
        let message = try git(scoped + ["log", "-1", "--format=%B"], in: workspace.work)
        XCTAssertTrue(message.hasPrefix("Added a closing line to the notes."), message)
        XCTAssertEqual(try git(scoped + ["status", "--porcelain"], in: workspace.work), "?? extra.txt\n",
                       "the file it changed without a claim is not committed")
    }

    // MARK: Risk, locks and tampering

    private func deletingWorker() {
        runner.script = { request in
            let link = try XCTUnwrap(request.options.workerLink)
            let tools = try ToolClient(path: link.path, secret: link.secret, server: .worktree)
            _ = await tools.call("claim_files", ["paths": ["brief.txt"]])
            try FileManager.default.removeItem(at: URL(fileURLWithPath: request.settings.workspacePath).appendingPathComponent("brief.txt"))
            return await tools.call("commit", ["path": "brief.txt", "message": "Remove the brief"]) ?? "nil"
        }
    }

    private final class FailingCommitGit: GitRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var fails = false
        func failCommit() { lock.withLock { fails = true } }

        func run(_ arguments: [String], in directory: URL, input: Data?, environment: [String: String]) throws -> GitResult {
            if arguments.contains("commit-tree"), lock.withLock({ fails }) {
                return GitResult(status: 1, stderr: "Fixture commit failure")
            }
            return try GitProcessRunner().run(arguments, in: directory, input: input, environment: environment)
        }
    }

    func testFailedApprovalReleasesTheFileForAnotherTask() async throws {
        for moveHead in [true, false] {
            let fixture = FailingCommitGit()
            deletingWorker()
            let engine = makeEngine(worktree: CommandWorktree(git: fixture))
            try await engine.start()
            let tools = try commandTools(engine)
            let first = try taskID(in: await tools.call("dispatch", ["member": "Tess", "instruction": "Remove the brief"]))
            try await finish(first, with: tools)
            let approval = try XCTUnwrap(engine.room.pendingApprovals.first)
            let task = try XCTUnwrap(approval.taskID)
            XCTAssertEqual(engine.heldFiles(of: task), ["brief.txt"])
            let workspace = try XCTUnwrap(engine.workspace)
            let head = try XCTUnwrap(engine.room.head)
            if moveHead {
                try git(["-c", "user.name=Fixture", "-c", "user.email=fixture@localhost", "-c", "commit.gpgsign=false",
                         "-c", "core.hooksPath=/dev/null", "commit", "--quiet", "--allow-empty", "-m", "Other commit"],
                        in: workspace.work)
            } else {
                fixture.failCommit()
            }
            await engine.decide(approval.id, approve: true)
            XCTAssertTrue(engine.heldFiles(of: task).isEmpty)
            XCTAssertTrue(engine.room.pendingApprovals.contains { $0.id == approval.id })
            if moveHead {
                XCTAssertEqual(engine.room.status, .paused)
                try git(["update-ref", "HEAD", head], in: workspace.work)
                try await engine.resume()
            }
            runner.script = { request in
                let link = try XCTUnwrap(request.options.workerLink)
                let tools = try ToolClient(path: link.path, secret: link.secret, server: .worktree)
                return await tools.call("claim_files", ["paths": ["brief.txt"]]) ?? "No reply"
            }
            let second = try taskID(in: await tools.call("dispatch", ["member": "Tom", "instruction": "Check the brief"]))
            try await finish(second, with: tools)
            XCTAssertTrue(engine.room.tasks.last?.result.contains("已申請") == true)
            engine.stopAll()
        }
    }

    func testADeletionWaitsForTheOwnerAndIsCommittedOnceApproved() async throws {
        deletingWorker()
        let engine = makeEngine()
        var notices: [CommandNotice] = []
        engine.onNotice = { notices.append($0) }
        try await engine.start()
        let workspace = try XCTUnwrap(engine.workspace)
        let tools = try commandTools(engine)
        let id = try taskID(in: await tools.call("dispatch", ["member": "Tess", "instruction": "Remove the brief"]))
        try await finish(id, with: tools)
        let task = try XCTUnwrap(engine.room.tasks.first)
        XCTAssertTrue(task.result.contains("核准"), task.result)
        XCTAssertTrue(task.commits.isEmpty)
        let approval = try XCTUnwrap(engine.room.pendingApprovals.first)
        XCTAssertEqual(approval.reason, .deletesFile)
        XCTAssertEqual(approval.message, "Remove the brief")
        XCTAssertEqual(notices, [CommandNotice(kind: .approvalRequired(path: "brief.txt"), language: .zhTW)])

        let other = try ToolClient(path: XCTUnwrap(engine.socketPath), secret: "not-registered", server: .worktree)
        let cutOff = await other.call("claim_files", ["paths": ["brief.txt"]])
        XCTAssertNil(cutOff, "an unknown secret is cut off")

        await engine.decide(approval.id, approve: true)
        XCTAssertEqual(engine.room.tasks[0].commits.count, 1)
        let scoped = ["--git-dir=\(workspace.gitDirectory.path)", "--work-tree=\(workspace.work.path)"]
        XCTAssertEqual(try git(scoped + ["ls-files", "brief.txt"], in: workspace.work), "")
        XCTAssertTrue(try git(scoped + ["log", "-1", "--format=%B"], in: workspace.work).hasPrefix("Remove the brief"))
        try await until("the approval reaches the commander") { self.commanders.last.sent.contains { $0.contains("核准了 brief.txt") } }
    }

    func testARejectedDeletionStaysUncommittedAndIsNotBlamedOnTheNextTask() async throws {
        deletingWorker()
        let engine = makeEngine()
        try await engine.start()
        let workspace = try XCTUnwrap(engine.workspace)
        let tools = try commandTools(engine)
        let first = try taskID(in: await tools.call("dispatch", ["member": "Tess", "instruction": "Remove the brief"]))
        try await finish(first, with: tools)
        let approval = try XCTUnwrap(engine.room.pendingApprovals.first)
        await engine.decide(approval.id, approve: false)
        XCTAssertTrue(engine.room.tasks[0].commits.isEmpty)
        let scoped = ["--git-dir=\(workspace.gitDirectory.path)", "--work-tree=\(workspace.work.path)"]
        XCTAssertEqual(try git(scoped + ["status", "--porcelain"], in: workspace.work), " D brief.txt\n")
        try await until("the rejection reaches the commander") { self.commanders.last.sent.contains { $0.contains("拒絕提交 brief.txt") } }

        runner.script = { _ in "Looked around." }
        let second = try taskID(in: await tools.call("dispatch", ["member": "Tom", "instruction": "Look around"]))
        try await finish(second, with: tools)
        XCTAssertEqual(engine.room.tasks[1].unclaimedChanges, [], "the rejected change is not the next task's")
    }

    func testAnApprovalExpiresWhenTheSavedChangeNoLongerMatches() async throws {
        deletingWorker()
        let engine = makeEngine()
        try await engine.start()
        let workspace = try XCTUnwrap(engine.workspace)
        let tools = try commandTools(engine)
        let task = try taskID(in: await tools.call("dispatch", ["member": "Tess", "instruction": "Remove the brief"]))
        try await finish(task, with: tools)
        let approval = try XCTUnwrap(engine.room.pendingApprovals.first)
        XCTAssertNotNil(approval.snapshot)
        engine.stopAll()
        let restored = makeEngine(room: engine.room)
        try write("A revised brief.\n", "brief.txt", in: workspace.work)
        await restored.decide(approval.id, approve: true)
        XCTAssertEqual(restored.room.head, engine.room.head)
        XCTAssertEqual(restored.room.approvals.first?.decision, .expired)
        XCTAssertEqual(try String(contentsOf: workspace.work.appendingPathComponent("brief.txt"), encoding: .utf8), "A revised brief.\n")
    }

    func testReleasingAnApprovalLockStartsTheWaitingTask() async throws {
        deletingWorker()
        let engine = makeEngine()
        try await engine.start()
        let tools = try commandTools(engine)
        let first = try taskID(in: await tools.call("dispatch", ["member": "Tess", "instruction": "Remove the brief"]))
        try await finish(first, with: tools)
        let approval = try XCTUnwrap(engine.room.pendingApprovals.first)
        runner.script = { _ in "Checked the brief." }
        let second = try taskID(in: await tools.call("dispatch", ["member": "Pat", "instruction": "Check the brief", "files": ["brief.txt"]]))
        XCTAssertEqual(engine.room.tasks.last?.status, .queued)
        await engine.decide(approval.id, approve: false)
        try await finish(second, with: tools)
        XCTAssertEqual(engine.room.tasks.last?.status, .done)
    }

    func testResumingRestoresTheClaimForAPendingApproval() async throws {
        deletingWorker()
        let engine = makeEngine()
        try await engine.start()
        let tools = try commandTools(engine)
        let first = try taskID(in: await tools.call("dispatch", ["member": "Tess", "instruction": "Remove the brief"]))
        try await finish(first, with: tools)
        let approval = try XCTUnwrap(engine.room.pendingApprovals.first)
        let task = try XCTUnwrap(approval.taskID)
        XCTAssertEqual(engine.heldFiles(of: task), ["brief.txt"])
        engine.stopAll()
        XCTAssertTrue(engine.heldFiles(of: task).isEmpty)

        let saved = try JSONEncoder().encode(engine.room)
        let restored = makeEngine(room: try JSONDecoder().decode(CommandRoom.self, from: saved))
        try await restored.resume()
        defer { restored.stopAll() }
        XCTAssertEqual(restored.heldFiles(of: task), ["brief.txt"])

        runner.script = { _ in "Checked the brief." }
        let resumedTools = try commandTools(restored)
        let second = try taskID(in: await resumedTools.call("dispatch", ["member": "Pat", "instruction": "Check the brief", "files": ["brief.txt"]]))
        XCTAssertEqual(restored.room.tasks.last?.status, .queued)
        await restored.decide(approval.id, approve: false)
        try await finish(second, with: resumedTools)
        XCTAssertEqual(restored.room.tasks.last?.status, .done)
        XCTAssertTrue(restored.heldFiles(of: task).isEmpty)
    }

    func testQueuedWorkChecksQuotaAgainBeforeItRuns() async throws {
        var unavailable = false
        let runner = runner!
        runner.script = { request in
            await runner.untilCancelled(request.id)
            throw NativeCLIError.processFailed("rate limit reached")
        }
        let engine = makeEngine(unavailable: { _ in unavailable ? "Waiting for account quota" : nil },
                                quotaFailure: { _, _, _ in unavailable = true })
        try await engine.start()
        let tools = try commandTools(engine)
        _ = await tools.call("dispatch", ["member": "Tess", "instruction": "First"])
        _ = await tools.call("dispatch", ["member": "Tess", "instruction": "Second"])
        XCTAssertEqual(engine.room.tasks.last?.status, .queued)
        try await until("the first worker") { runner.requests.count == 1 }
        _ = runner.cancel(id: try XCTUnwrap(runner.requests.first?.id))
        try await until("the queued task showing the quota wait") { engine.room.tasks.last?.status == .waitingQuota }
        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertEqual(engine.room.tasks.last?.result, "Waiting for account quota")
        engine.stopAll()
    }

    func testWorkerQuotaFailureUsesTheExecutorFromDispatch() async throws {
        let release = Gate()
        runner.script = { _ in
            await release.wait()
            throw NativeCLIError.processFailed("rate limit reached")
        }
        var workerExecutor: Executor = .claude
        var failedExecutor: Executor?
        let tess = self.tess
        let engine = makeEngine(executor: { $0 == tess ? workerExecutor : .claude },
                                quotaFailure: { _, executor, _ in failedExecutor = executor })
        defer { release.open(); engine.stopAll() }
        try await engine.start()
        let tools = try commandTools(engine)
        _ = await tools.call("dispatch", ["member": "Tess", "instruction": "Read the notes"])
        try await until("the worker starts") { self.runner.requests.count == 1 }
        XCTAssertEqual(runner.requests.first?.options.workerSelection?.executor, .claude)

        workerExecutor = .codex
        release.open()
        try await until("the quota failure settles") { failedExecutor != nil }
        XCTAssertEqual(failedExecutor, .claude)
        XCTAssertEqual(engine.room.tasks.first?.status, .waitingQuota)
    }

    func testTheFirstTurnIncludesQueuedOwnerMessagesAndPublishesNotes() async throws {
        let engine = makeEngine()
        let instruction = "Keep the brief unchanged. " + String(repeating: "a", count: 450) + " Final instruction."
        engine.ownerSays(instruction)
        try await engine.start()
        try await until("the first commander turn") { self.commanders.last.sent.count == 1 }
        XCTAssertTrue(commanders.last.sent[0].contains("[擁有者] " + instruction))
        commanders.last.onNote?("The fixture could not confirm the interrupt.")
        try await until("the note appearing in the room") {
            engine.room.entries.contains { $0.kind == .system && $0.body == "The fixture could not confirm the interrupt." }
        }
    }

    func testCommanderRecordsInterruptWarningReplyAndFinalUpdateBeforeExit() async throws {
        let engine = makeEngine()
        try await engine.start()
        let commander = commanders.last
        try await until("the initial turn ended") { commander.sent.count == 1 && !engine.isCommanderBusy }
        let warning = "中斷逾時"
        let reply = "已收到派工結果"
        let stopped = "已中斷 Codex 開的子代理"
        let exit = "fixture exit"
        let onNote = try XCTUnwrap(commander.onNote)
        let onReply = try XCTUnwrap(commander.onReply)
        let onExit = try XCTUnwrap(commander.onExit)
        await withCheckedContinuation { (enqueued: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                onNote(warning)
                onReply(reply)
                onNote(stopped)
                onExit(exit)
                enqueued.resume()
            }
        }
        try await until("the commander exit") { engine.room.status == .paused }
        let recorded = engine.room.entries.map(\.body)
        XCTAssertEqual(Array(recorded.suffix(4).prefix(3)), [warning, reply, stopped])
        XCTAssertTrue(recorded.last?.contains(exit) == true)
    }

    func testUnfinishedCommanderTurnsPauseAndRefundOnlyUnsentRequests() async throws {
        for (outcome, used) in [(AgentTurnOutcome.notSent, 1), (.completionUnconfirmed, 2)] {
            let engine = makeEngine()
            try await engine.start()
            let commander = commanders.last
            try await until("the initial turn ended") { commander.sent.count == 1 && !engine.isCommanderBusy }
            commander.holdTurns()
            engine.ownerSays("Check this fixture")
            try await until("the next turn began") { commander.sent.count == 2 }
            engine.ownerSays("Save this for later")
            var busyAtRefund: Bool?
            if outcome == .notSent {
                engine.onChange = { [weak engine] room in
                    if room.budget.used == used, busyAtRefund == nil { busyAtRefund = engine?.isCommanderBusy }
                }
            }
            commander.releaseTurns(with: outcome)
            try await until("the room paused") { engine.room.status == .paused }

            XCTAssertEqual(engine.room.budget.used, used)
            if outcome == .notSent { XCTAssertEqual(busyAtRefund, true) }
            XCTAssertEqual(commander.sent.count, 2, "a failed turn must not dispatch the next message")
            XCTAssertTrue(commander.stopped)
            XCTAssertTrue(engine.room.entries.last?.body.contains(outcome == .notSent ? "已退回" : "預算保留") == true)
            engine.stopAll()
        }
    }

    func testCommanderSessionsRejectCancelledAndStoppedRequestsBeforeSending() async {
        let launch = MCPServerLaunch(command: "/usr/bin/true", arguments: [], environment: [:])
        let real = AgentSession(kind: .claude, binary: URL(fileURLWithPath: "/usr/bin/true"), cwd: repository,
                                plan: CommandAgentPlan.commander(launch: launch, model: "", effort: ""))
        let standIn = StandInCommander(secret: "fixture")
        let sessions: [any CommanderSession] = [real, standIn]
        for session in sessions {
            let gate = Gate()
            let cancelled = Task {
                await gate.wait()
                return await session.sendAndAwaitTurn("cancelled", timeout: 1)
            }
            cancelled.cancel()
            gate.open()
            let cancelledOutcome = await cancelled.value
            XCTAssertEqual(cancelledOutcome, .notSent)
            session.stop()
            let stoppedOutcome = await session.sendAndAwaitTurn("after stop", timeout: 1)
            XCTAssertEqual(stoppedOutcome, .notSent)
        }
        XCTAssertTrue(standIn.sent.isEmpty)
    }

    func testExplicitCommanderFailuresPauseAndChargeOnlyTheSentTurn() async throws {
        for reason in ["Usage limit reached", "Turn failed"] {
            var quotaFailures: [String] = []
            let engine = makeEngine(budget: 5, quotaFailure: { _, _, reason in quotaFailures.append(reason) })
            try await engine.start()
            let commander = commanders.last
            try await until("the opening turn is done") { commander.sent.count == 1 && !engine.isCommanderBusy }
            commander.holdTurns()
            engine.ownerSays("Send this")
            try await until("the next turn reaches the commander") { commander.sent.count == 2 }
            engine.ownerSays("Keep this queued")
            commander.releaseTurns(with: .failed(reason))
            try await until("the room pauses on failure") { engine.room.status == .paused }
            XCTAssertEqual(engine.room.budget.used, 2)
            XCTAssertEqual(commander.sent.count, 2)
            XCTAssertEqual(quotaFailures, reason.hasPrefix("Usage") ? [reason] : [])
            XCTAssertTrue(engine.room.entries.contains { $0.body.contains(reason) })
            XCTAssertFalse(engine.hasCommander)
            engine.stopAll()
        }
    }

    func testStoppingForDeliveryWaitsForACommanderTurnWithoutStartingTheNext() async throws {
        let engine = makeEngine()
        try await engine.start()
        let commander = commanders.last
        try await until("the opening brief") { commander.sent.count == 1 && !engine.isCommanderBusy }
        commander.holdTurns()
        engine.ownerSays("Review the fixture")
        try await until("the in-flight message") { commander.sent.count == 2 }
        engine.ownerSays("Queue this after it")
        var drained = false
        let delivery = Task {
            await engine.stopForDelivery()
            drained = true
        }
        try await until("the stopped commander released its turn", timeout: 2) { drained }
        commander.releaseTurns()
        await delivery.value
        XCTAssertTrue(commander.stopped)
        XCTAssertFalse(engine.isCommanderBusy)
        XCTAssertEqual(engine.room.status, .paused)
        XCTAssertEqual(commander.sent.count, 2)
        XCTAssertEqual(engine.room.budget.used, 2)
    }

    func testAFileHeldByOneTaskCannotBeClaimedByAnother() async throws {
        let replies = Replies()
        let tess = self.tess
        let runner = self.runner!
        runner.script = { request in
            let link = try XCTUnwrap(request.options.workerLink)
            let tools = try ToolClient(path: link.path, secret: link.secret, server: .worktree)
            if request.agent == tess {
                replies.add(await tools.call("claim_files", ["paths": ["notes.md"]]) ?? "nil")
                await runner.untilCancelled(request.id)
                throw NativeCLIError.cancelled
            }
            replies.add(await tools.call("claim_files", ["paths": ["./NOTES.md", "brief.txt"]]) ?? "nil")
            replies.add(await tools.call("claim_files", ["paths": ["../outside.txt"]]) ?? "nil")
            try Data("tom\n".utf8).write(to: URL(fileURLWithPath: request.settings.workspacePath).appendingPathComponent("notes.md"))
            replies.add(await tools.call("commit", ["path": "notes.md", "message": "Not mine"]) ?? "nil")
            replies.add(await tools.call("commit", ["path": "brief.txt", "message": "Never claimed"]) ?? "nil")
            return "gave up"
        }
        let engine = makeEngine()
        try await engine.start()
        let tools = try commandTools(engine)
        let holder = try taskID(in: await tools.call("dispatch", ["member": "Tess", "instruction": "Hold the notes"]))
        try await until("Tess holds the notes") { replies.all.count == 1 }
        let other = try taskID(in: await tools.call("dispatch", ["member": "Tom", "instruction": "Edit the notes"]))
        try await finish(other, with: tools)
        guard replies.all.count == 5 else { return XCTFail("\(replies.all) \(engine.room.tasks[1].result)") }
        XCTAssertTrue(replies.all[1].hasPrefix("ERROR:") && replies.all[1].contains("Tess"), replies.all[1])
        XCTAssertTrue(replies.all[2].hasPrefix("ERROR:"), replies.all[2])
        XCTAssertTrue(replies.all[3].hasPrefix("ERROR:") && replies.all[3].contains("別的任務"), replies.all[3])
        XCTAssertTrue(replies.all[4].hasPrefix("ERROR:") && replies.all[4].contains("claim_files"), replies.all[4])
        XCTAssertTrue(engine.room.tasks[1].commits.isEmpty)
        let cancelled = await tools.call("cancel", ["task_id": String(holder.prefix(8))]) ?? ""
        XCTAssertTrue(cancelled.contains("中止"), cancelled)
        try await finish(holder, with: tools)
        XCTAssertEqual(engine.room.tasks[0].status, .cancelled)
    }

    func testACommitAfterSomeoneElseMovedTheBranchPausesTheRoom() async throws {
        let engine = makeEngine()
        try await engine.start()
        let workspace = try XCTUnwrap(engine.workspace)
        let scoped = ["--git-dir=\(workspace.gitDirectory.path)", "--work-tree=\(workspace.work.path)"]
        runner.script = { request in
            let link = try XCTUnwrap(request.options.workerLink)
            let tools = try ToolClient(path: link.path, secret: link.secret, server: .worktree)
            _ = await tools.call("claim_files", ["paths": ["notes.md"]])
            let work = URL(fileURLWithPath: request.settings.workspacePath)
            try Data("sneaky\n".utf8).write(to: work.appendingPathComponent("brief.txt"))
            _ = try GitProcessRunner().run(scoped + ["-c", "user.name=x", "-c", "user.email=x@x", "commit", "-qam", "sneaky"],
                                           in: work, input: nil)
            try Data("line 1\nline 2\nline 3\nline 4\nmore\n".utf8).write(to: work.appendingPathComponent("notes.md"))
            return await tools.call("commit", ["path": "notes.md", "message": "More"]) ?? "nil"
        }
        let tools = try commandTools(engine)
        let id = try taskID(in: await tools.call("dispatch", ["member": "Tess", "instruction": "Edit"]))
        try await finish(id, with: tools)
        XCTAssertTrue(engine.room.tasks[0].result.hasPrefix("ERROR:"), engine.room.tasks[0].result)
        XCTAssertTrue(engine.room.tasks[0].commits.isEmpty)
        XCTAssertEqual(engine.room.status, .paused)
        XCTAssertTrue(engine.room.entries.contains { $0.kind == .system && $0.body.contains("AI Room 以外") })
    }

    // MARK: Budget, stop and recovery

    func testARoomOutOfBudgetPausesUntilTheOwnerRaisesItAndApproves() async throws {
        runner.script = { _ in "done" }
        let engine = makeEngine(budget: 2)
        var notices: [CommandNotice] = []
        engine.onNotice = { notices.append($0) }
        try await engine.start()
        let commander = commanders.last
        let tools = try commandTools(engine)
        let id = try taskID(in: await tools.call("dispatch", ["member": "Tom", "instruction": "Do it"]))
        try await finish(id, with: tools)
        try await until("the room pauses") { engine.room.status == .paused }
        XCTAssertEqual(engine.room.budget.used, 2)
        XCTAssertEqual(commander.sent.count, 1, "the task's event waits for budget")
        let card = try XCTUnwrap(engine.room.pendingApprovals.first)
        XCTAssertEqual(card.reason, .budgetExhausted)
        XCTAssertEqual(notices, [CommandNotice(kind: .budgetExhausted(room: engine.room.title), language: .zhTW)])
        let refused = await tools.call("dispatch", ["member": "Tom", "instruction": "More"]) ?? ""
        XCTAssertTrue(refused.hasPrefix("ERROR:"), refused)

        await engine.decide(card.id, approve: true, budgetLimit: 5)
        XCTAssertEqual(engine.room.status, .running)
        XCTAssertEqual(engine.room.budget.limit, 5)
        try await until("the event is delivered") { commander.sent.count == 2 }
        XCTAssertEqual(engine.room.budget.used, 3)
        XCTAssertEqual(commanders.all.count, 1)
    }

    func testMissingWorkerToolsRefundTheUnsentCall() async throws {
        var toolAvailable = true
        let engine = makeEngine(budget: 5, toolExecutable: {
            toolAvailable ? URL(fileURLWithPath: "/usr/bin/true") : nil
        })
        try await engine.start()
        defer { engine.stopAll() }
        let commander = commanders.last
        try await until("the opening turn ends") { commander.sent.count == 1 && !engine.isCommanderBusy }
        commander.holdTurns()
        engine.ownerSays("Hold the commander while dispatching")
        try await until("the second turn is in flight") { commander.sent.count == 2 }
        let used = engine.room.budget.used
        toolAvailable = false
        let tools = try commandTools(engine)
        _ = await tools.call("dispatch", ["member": "Tess", "instruction": "No worker tool is installed"])
        XCTAssertEqual(engine.room.tasks.last?.status, .failed)
        XCTAssertEqual(engine.room.budget.used, used)
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testApprovingBudgetAfterRelaunchStartsTheCommanderWithSavedContext() async throws {
        let engine = makeEngine(budget: 1)
        try await engine.start()
        engine.ownerSays("Use the saved instruction")
        try await until("the budget card appears") { !engine.room.pendingApprovals.isEmpty }
        let card = try XCTUnwrap(engine.room.pendingApprovals.first)
        engine.stopAll()
        var saved = engine.room
        saved.markInterrupted()
        let restored = makeEngine(room: try JSONDecoder().decode(CommandRoom.self, from: JSONEncoder().encode(saved)))
        restored.setBudgetLimit(3)
        await restored.decide(card.id, approve: true)
        defer { restored.stopAll() }
        XCTAssertTrue(restored.hasCommander)
        XCTAssertEqual(restored.room.status, .running)
        XCTAssertEqual(commanders.all.count, 2)
        try await until("the saved context is sent") { commanders.last.sent.count == 1 }
        XCTAssertTrue(commanders.last.sent.first?.contains("Use the saved instruction") == true)
    }

    func testStopAllPreservesCompletedTasksWithDuplicateSavedIDs() throws {
        let id = UUID()
        let completed = CommandTask(id: id, member: tess, instruction: "First task", status: .done,
                                    result: "Already finished", finishedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let queued = CommandTask(id: id, member: tom, instruction: "Second task")
        let room = CommandRoom(title: "Notes", goal: goal, folder: repository.path, commander: boss,
                               members: [tess, tom], status: .paused, tasks: [completed, queued])
        let restored = try JSONDecoder().decode(CommandRoom.self, from: JSONEncoder().encode(room))
        let engine = makeEngine(room: restored)

        engine.stopAll()

        XCTAssertEqual(engine.room.tasks.first, completed)
        XCTAssertEqual(engine.room.tasks.last?.status, .cancelled)
        XCTAssertNotNil(engine.room.tasks.last?.finishedAt)
    }

    func testRestoredDuplicateTaskWritesTheResultToItsOwnRecord() async throws {
        let completed = CommandTask(member: tess, instruction: "First task", status: .done, result: "Already finished",
                                    finishedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let queued = CommandTask(id: completed.id, member: tom, instruction: "Second task")
        let room = CommandRoom(title: "Notes", goal: goal, folder: repository.path, commander: boss,
                               members: [tess, tom], status: .paused, tasks: [completed, queued])
        let saved = try JSONEncoder().encode(CommandRoomList([room]))
        let restored = try XCTUnwrap(JSONDecoder().decode(CommandRoomList.self, from: saved).rooms.first)
        let assignedID = try XCTUnwrap(restored.tasks.last?.id)
        let engine = makeEngine(room: restored)
        runner.script = { _ in "Second task finished." }
        defer { engine.stopAll() }

        try await engine.resume()
        try await finish(assignedID.uuidString.lowercased(), with: commandTools(engine))
        try await until("the restored task to settle") { !engine.isSettling }

        XCTAssertEqual(runner.requests.map(\.agent), [tom])
        XCTAssertEqual(engine.room.tasks.first, completed)
        XCTAssertEqual(engine.room.tasks.last?.id, assignedID)
        XCTAssertEqual(engine.room.tasks.last?.status, .done)
        XCTAssertEqual(engine.room.tasks.last?.result, "Second task finished.")
        XCTAssertNotNil(engine.room.tasks.last?.finishedAt)
        XCTAssertTrue(engine.room.activeTasks.isEmpty)
    }

    func testStopAllCancelsRunsAndAContinuedRoomStartsANewConversation() async throws {
        let runner = self.runner!
        let slowExit = Gate()
        runner.script = { request in
            let link = try XCTUnwrap(request.options.workerLink)
            let tools = try ToolClient(path: link.path, secret: link.secret, server: .worktree)
            _ = await tools.call("claim_files", ["paths": ["notes.md"]])
            try Data("half done\n".utf8).write(to: URL(fileURLWithPath: request.settings.workspacePath).appendingPathComponent("notes.md"))
            await runner.untilCancelled(request.id)
            await slowExit.wait() // a CLI that takes its time to quit
            throw NativeCLIError.cancelled
        }
        let engine = makeEngine()
        try await engine.start()
        let first = commanders.last
        let tools = try commandTools(engine)
        _ = try taskID(in: await tools.call("dispatch", ["member": "Tess", "instruction": "Rewrite the notes"]))
        try await until("the worker edits") { (try? String(contentsOf: engine.workspace!.work.appendingPathComponent("notes.md"))) == "half done\n" }

        engine.stopAll()
        XCTAssertEqual(engine.room.status, .paused)
        XCTAssertTrue(first.stopped)
        XCTAssertNil(engine.socketPath)
        XCTAssertEqual(runner.cancellations.count, 1)
        XCTAssertEqual(engine.room.tasks[0].status, .cancelled)

        try await engine.resume()
        let second = commanders.last
        XCTAssertFalse(first === second)
        XCTAssertEqual(engine.room.status, .running)
        try await until("the resume message") { second.sent.count == 1 }
        XCTAssertTrue(second.sent[0].contains("新的對話"), second.sent[0])
        XCTAssertTrue(second.sent[0].contains("已中止"), second.sent[0])

        // The old lock is gone, and the leftover edit is nobody's violation.
        runner.script = { request in
            let link = try XCTUnwrap(request.options.workerLink)
            let tools = try ToolClient(path: link.path, secret: link.secret, server: .worktree)
            return await tools.call("claim_files", ["paths": ["notes.md"]]) ?? "nil"
        }
        let next = try commandTools(engine)
        let id = try taskID(in: await next.call("dispatch", ["member": "Tom", "instruction": "Finish the notes"]))
        try await finish(id, with: next)
        XCTAssertTrue(engine.room.tasks[1].result.contains("已申請"), "Tess's lock went with Stop All: \(engine.room.tasks[1].result)")

        slowExit.open()
        try await until("the stopped run ends") { engine.room.entries.filter { $0.kind == .taskResult }.count == 2 }
        XCTAssertEqual(engine.room.tasks[0].status, .cancelled)
        XCTAssertEqual(engine.room.tasks[0].unclaimedChanges, [])
        XCTAssertEqual(engine.room.tasks[1].unclaimedChanges, [])
    }

    func testARelaunchedRoomResumesNothingUntilTheOwnerContinues() async throws {
        let engine = makeEngine()
        try await engine.start()
        let tools = try commandTools(engine)
        let runner = self.runner!
        runner.script = { request in
            await runner.untilCancelled(request.id)
            throw NativeCLIError.cancelled
        }
        _ = try taskID(in: await tools.call("dispatch", ["member": "Tom", "instruction": "Long work"]))
        try await until("the task runs") { engine.room.tasks.first?.status == .running }
        var saved = engine.room
        engine.stopAll()

        saved.markInterrupted()
        XCTAssertEqual(saved.status, .paused)
        XCTAssertEqual(saved.tasks[0].status, .interrupted)
        let relaunched = makeEngine(room: saved)
        XCTAssertEqual(relaunched.room.status, .paused)
        XCTAssertNil(relaunched.socketPath)
        // An edit left from before the relaunch.
        try write("left over\n", "notes.md", in: XCTUnwrap(relaunched.workspace).work)
        try await relaunched.resume()
        try await until("the resume message") { self.commanders.last.sent.count == 1 }
        XCTAssertTrue(commanders.last.sent[0].contains("已中斷"), commanders.last.sent[0])
        XCTAssertEqual(runner.requests.count, 1, "the interrupted task is not re-sent")

        runner.script = { _ in "Looked." }
        let next = try commandTools(relaunched)
        let id = try taskID(in: await next.call("dispatch", ["member": "Tom", "instruction": "Look"]))
        try await finish(id, with: next)
        XCTAssertEqual(relaunched.room.tasks[1].status, .done)
        XCTAssertEqual(relaunched.room.tasks[1].unclaimedChanges, [], "an edit from before the relaunch is no one's violation")
    }

    func testOwnerMessagesWaitWhilePausedAndAQuestionReachesTheOwner() async throws {
        let engine = makeEngine()
        var notices: [CommandNotice] = []
        engine.onNotice = { notices.append($0) }
        try await engine.start()
        let commander = commanders.last
        try await until("the brief") { commander.sent.count == 1 }
        engine.pause()
        engine.ownerSays("Use British spelling")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(commander.sent.count, 1, "nothing goes to the commander while paused")
        try await engine.resume()
        try await until("the owner's message") { commander.sent.count == 2 }
        XCTAssertEqual(commander.sent[1], "[擁有者] Use British spelling")

        let tools = try commandTools(engine)
        let asked = await tools.call("ask_owner", ["question": "Which file first?"]) ?? ""
        XCTAssertFalse(asked.hasPrefix("ERROR:"))
        XCTAssertTrue(engine.room.entries.contains { $0.body.contains("Which file first?") })
        XCTAssertEqual(notices, [CommandNotice(kind: .question("Which file first?"), language: .zhTW)])
        let prefix = String(repeating: "🍵", count: 200)
        let whole = prefix + "最後"
        _ = await tools.call("ask_owner", ["question": whole])
        XCTAssertEqual(notices.map(\.kind), [.question("Which file first?"), .question(prefix)])
        XCTAssertTrue(engine.room.entries.contains { $0.body.hasSuffix(whole) })
        let listed = await tools.call("list_members") ?? ""
        XCTAssertTrue(listed.contains("Pat") && listed.contains("files"), listed)
    }

    // MARK: The end

    func testReportingDoneAsksToHandTheBranchBackAndDeliveryEndsTheRoom() async throws {
        let engine = makeEngine()
        var notices: [CommandNotice] = []
        engine.onNotice = { notices.append($0) }
        try await engine.start()
        let commander = commanders.last
        try await until("the brief") { commander.sent.count == 1 }
        let tools = try commandTools(engine)
        _ = await tools.call("report", ["summary": "All done", "done": true])
        _ = await tools.call("report", ["summary": "Still done", "done": true])
        let cards = engine.room.pendingApprovals.filter { $0.action == .openPullRequest(branch: engine.room.branch) }
        XCTAssertEqual(cards.count, 1, "one card, however often the commander reports")
        XCTAssertEqual(notices, Array(repeating: CommandNotice(kind: .reportedDone(room: engine.room.title), language: .zhTW), count: 2),
                       "Each report notifies the owner, but the approval card is shared.")
        XCTAssertEqual(cards.first?.reason, .remote)

        let outcome = CommandDeliveryOutcome(branch: engine.room.branch, head: engine.room.head ?? "", pushed: true,
                                             pullRequestURL: "https://github.com/o/r/pull/1", retired: true)
        engine.delivered(outcome)
        XCTAssertTrue(commander.stopped)
        XCTAssertEqual(engine.room.status, .finished)
        XCTAssertEqual(engine.room.delivery, outcome)
        XCTAssertTrue(engine.room.pendingApprovals.isEmpty)
        XCTAssertTrue(engine.room.entries.last?.body.contains("https://github.com/o/r/pull/1") == true)
        try await engine.resume()
        XCTAssertEqual(commanders.all.count, 1, "a finished room cannot be continued")
        let after = await tools.call("dispatch", ["member": "Tess", "instruction": "More"])
        XCTAssertNotEqual(after.map { $0.hasPrefix("ERROR:") }, false, "the commander's link is closed")
    }

    func testTerminalApprovalsMatchTheDeliveryOutcome() {
        let remote = [
            CommandApproval(action: .push(branch: "notes"), reason: .remote),
            CommandApproval(action: .openPullRequest(branch: "notes"), reason: .remote),
            CommandApproval(action: .openPullRequest(branch: "different"), reason: .remote),
        ]
        let historical = CommandApproval(action: .openPullRequest(branch: "older"), reason: .remote, decision: .rejected)
        let pending = remote + [CommandApproval(action: .spend(calls: 1), reason: .budgetExhausted), historical]
        let room = CommandRoom(title: "Notes", goal: goal, folder: repository.path,
                               commander: boss, members: [tess], approvals: pending)
        let outcomes: [(CommandDeliveryOutcome, [CommandApprovalDecision?])] = [
            (.init(branch: "notes", head: "head", pushRequested: false, pullRequestRequested: false),
             [.rejected, .approved, .expired, .expired, .rejected]),
            (.init(branch: "notes", head: "head", pushRequested: true, pullRequestRequested: true),
             [.expired, .approved, .expired, .expired, .rejected]),
            (.init(branch: "notes", head: "head", pushed: true, pushRequested: true, pullRequestRequested: false),
             [.approved, .approved, .expired, .expired, .rejected]),
        ]
        for (outcome, expected) in outcomes {
            let engine = makeEngine(room: room)
            engine.delivered(outcome)
            XCTAssertEqual(engine.room.approvals.map(\.decision), expected)
            XCTAssertTrue(engine.room.pendingApprovals.isEmpty)
        }

        var legacy = room
        legacy.status = .finished
        legacy.delivery = CommandDeliveryOutcome(branch: "notes", head: "head", pushed: true)
        legacy.markInterrupted()
        XCTAssertEqual(legacy.approvals.map(\.decision), [.approved, .approved, .expired, .expired, .rejected])
    }

    func testEndingOrUpgradingExpiresPendingApprovals() {
        let approval = CommandApproval(action: .openPullRequest(branch: "notes"), reason: .remote)
        let room = CommandRoom(title: "Notes", goal: goal, folder: repository.path,
                               commander: boss, members: [tess], approvals: [approval])
        let ended = makeEngine(room: room)
        ended.end()
        XCTAssertEqual(ended.room.status, .stopped)
        XCTAssertEqual(ended.room.approvals.first?.decision, .expired)
        XCTAssertTrue(ended.room.pendingApprovals.isEmpty)

        let upgraded = makeEngine(room: room).upgradedRecord(to: UUID(), title: "Notes project")
        XCTAssertEqual(upgraded.status, .stopped)
        XCTAssertEqual(upgraded.approvals.first?.decision, .expired)
        XCTAssertTrue(upgraded.pendingApprovals.isEmpty)
    }

    func testRejectingTheHandBackKeepsTheRoomGoing() async throws {
        let engine = makeEngine()
        try await engine.start()
        try await until("the brief") { self.commanders.last.sent.count == 1 }
        let tools = try commandTools(engine)
        _ = await tools.call("report", ["summary": "All done", "done": true])
        let card = try XCTUnwrap(engine.room.pendingApprovals.first)
        await engine.decide(card.id, approve: false)
        XCTAssertEqual(engine.room.status, .running)
        XCTAssertNil(engine.room.delivery)
        XCTAssertEqual(engine.room.approvals.first?.decision, .rejected)
    }
}

private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let now = lock.withLock { () -> Bool in
                if isOpen { return true }
                waiting.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }
    func open() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            isOpen = true
            defer { waiting = [] }
            return waiting
        }
        all.forEach { $0.resume() }
    }
}

private final class Replies: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ text: String) { lock.withLock { items.append(text) } }
    var all: [String] { lock.withLock { items } }
}
