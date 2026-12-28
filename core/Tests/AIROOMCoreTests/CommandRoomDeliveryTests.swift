import Foundation
import XCTest
@testable import AIROOMCore

/// Handing a room's branch back, with real git: the owner's repository has
/// a local bare repository as `origin`, so the push really happens without a
/// network. Opening the pull request uses a stand-in for `gh`.
final class CommandRoomDeliveryTests: XCTestCase {
    private var sandbox: URL!
    private var repository: URL!
    private var origin: URL!
    private let fm = FileManager.default

    final class StandInPullRequests: PullRequestOpening, @unchecked Sendable {
        let isAvailable: Bool
        var opened: [(branch: String, title: String, body: String, directory: URL)] = []
        var failure: String?
        private let onOpen: @Sendable () throws -> Void
        init(isAvailable: Bool = true, onOpen: @escaping @Sendable () throws -> Void = {}) {
            self.isAvailable = isAvailable
            self.onOpen = onOpen
        }
        func open(branch: String, title: String, body: String, repository: String?, in directory: URL) throws -> String {
            if let failure { throw CommandWorktreeError.gitFailed(failure) }
            try onOpen()
            opened.append((branch, title, body, directory))
            return "https://github.com/example/notes/pull/7"
        }
    }

    final class Moved: @unchecked Sendable {
        var urls: [URL] = []
    }

    private final class DeliveryGate: GitRunning, @unchecked Sendable {
        enum Stage: CaseIterable, Equatable { case beforeBranch, beforePush, afterPush }
        let stage: Stage
        let proceed = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private let git = GitProcessRunner()
        private var armed = false
        private var waiting = false
        private var remoteReads = 0

        init(_ stage: Stage) { self.stage = stage }
        func arm() { lock.withLock { armed = true } }
        var isWaiting: Bool { lock.withLock { waiting } }

        func run(_ arguments: [String], in directory: URL, input: Data?, environment: [String: String]) throws -> GitResult {
            let shouldPause = lock.withLock {
                guard armed, !waiting else { return false }
                if arguments.contains("get-url") { remoteReads += 1 }
                return switch stage {
                case .beforeBranch: arguments.contains("log")
                case .beforePush: remoteReads == 3 && arguments.contains("get-url")
                case .afterPush: arguments.contains("push")
                }
            }
            let result = try git.run(arguments, in: directory, input: input, environment: environment)
            if shouldPause {
                lock.withLock { waiting = true }
                _ = proceed.wait(timeout: .now() + 5)
            }
            return result
        }
    }

    override func setUp() async throws {
        try XCTSkipUnless(fm.isExecutableFile(atPath: GitProcessRunner.installed.path), "git is not installed")
        var folder = fm.temporaryDirectory.appendingPathComponent("airoom-deliver-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        folder = URL(fileURLWithPath: WorktreePath.resolve(folder.path, hops: 0)!, isDirectory: true)
        sandbox = folder
        repository = folder.appendingPathComponent("project", isDirectory: true)
        try fm.createDirectory(at: repository, withIntermediateDirectories: true)
        try Data("line 1\n".utf8).write(to: repository.appendingPathComponent("notes.md"))
        try await CommandWorktree().ownerRepository.initializeRepository(at: repository, excluding: [])
        origin = folder.appendingPathComponent("origin.git", isDirectory: true)
        try git(["init", "--quiet", "--bare", origin.path], in: folder)
    }

    override func tearDown() async throws {
        if let sandbox { try? fm.removeItem(at: sandbox) }
    }

    @discardableResult
    private func git(_ arguments: [String], in directory: URL) throws -> String {
        let result = try GitProcessRunner().run(arguments, in: directory, input: nil)
        XCTAssertTrue(result.succeeded, "git \(arguments) failed: \(result.stderr)")
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A room with one commit of its own on `command-room/…`.
    private func makeRoom(commits: Int = 1) async throws -> (CommandRoom, RoomWorkspace) {
        let worktree = CommandWorktree()
        var room = CommandRoom(title: "Notes", goal: "Tidy the notes", folder: repository.path, commander: .claude, members: [.claude])
        room.branch = "command-room/20261205-notes"
        let workspace = RoomWorkspace(work: RoomWorkspace.workFolder(in: repository, branch: room.branch),
                                      gitDirectory: sandbox.appendingPathComponent("support/\(room.id.uuidString).git", isDirectory: true))
        var head = try await worktree.createWorkspace(workspace, from: repository, branch: room.branch, workerExecutors: [.claude])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for index in 0..<commits {
            let notes = workspace.work.appendingPathComponent("notes.md")
            try Data((try String(contentsOf: notes, encoding: .utf8) + "line \(index + 2)\n").utf8).write(to: notes)
            let message = CommandCommitMessage.make(summary: "Add line \(index + 2)", path: "notes.md", room: room.id,
                                                    task: UUID(), member: "Tess")
            head = try await worktree.commit(path: "notes.md", message: message, in: workspace, expectedHead: head)
        }
        room.head = head
        return (room, workspace)
    }

    func testThePlanListsTheRoomsCommitsAndWhatTheyChange() async throws {
        try git(["remote", "add", "origin", origin.path], in: repository)
        let (room, workspace) = try await makeRoom(commits: 2)
        let ownerHead = try git(["rev-parse", "HEAD"], in: repository)
        let plan = try await CommandRoomDelivery(pullRequests: StandInPullRequests()).plan(for: room, workspace: workspace)
        XCTAssertEqual(plan.commits.map(\.subject), ["Add line 3", "Add line 2"])
        XCTAssertEqual(plan.commits.map(\.member), ["Tess", "Tess"])
        XCTAssertEqual(plan.base, ownerHead, "the room's commits stop at the owner's commit it started from")
        XCTAssertEqual(plan.files, ["notes.md"])
        XCTAssertEqual(plan.uncommitted, [])
        XCTAssertEqual(plan.remote, origin.path)
        XCTAssertFalse(plan.branchExists)
        XCTAssertFalse(plan.canOpenPullRequest, "origin is not on GitHub")
    }

    private final class LogRecorder: GitRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [[String]] = []
        var logCalls: [[String]] { lock.withLock { calls } }

        func run(_ arguments: [String], in directory: URL, input: Data?, environment: [String: String]) throws -> GitResult {
            if arguments.contains("log") { lock.withLock { calls.append(arguments) } }
            return try GitProcessRunner().run(arguments, in: directory, input: input, environment: environment)
        }
    }

    func testDeliveryReadsMultipleBoundedPagesWithoutRelyingOnTaskRecords() async throws {
        let fixture = try await makeRoom(commits: 0)
        var room = fixture.0
        let workspace = fixture.1
        let base = try XCTUnwrap(room.head)
        for index in 1...66 {
            try git(["-c", "user.name=Fixture", "-c", "user.email=fixture@localhost", "-c", "commit.gpgsign=false",
                     "-c", "core.hooksPath=/dev/null", "commit", "--quiet", "--allow-empty", "-m", "Room commit \(index)",
                     "-m", "AIROOM-Room: \(room.id.uuidString)"], in: workspace.work)
        }
        room.head = try git(["rev-parse", "HEAD"], in: workspace.work)
        XCTAssertTrue(room.tasks.isEmpty)
        let recorder = LogRecorder()
        let service = CommandRoomDelivery(git: recorder, pullRequests: StandInPullRequests())
        let plan = try await service.plan(for: room, workspace: workspace)
        XCTAssertEqual(plan.base, base)
        XCTAssertEqual(plan.commits.count, 66)
        XCTAssertEqual(plan.commits.first?.subject, "Room commit 66")
        XCTAssertEqual(plan.commits.last?.subject, "Room commit 1")
        XCTAssertEqual(recorder.logCalls.count, 2)
        XCTAssertTrue(recorder.logCalls.allSatisfy { $0.contains("--max-count=64") })
    }

    func testIgnoredLocalFilesAreListedAndPreventRetiringTheWorktree() async throws {
        let (room, workspace) = try await makeRoom()
        let worktree = CommandWorktree()
        let delivery = CommandRoomDelivery(worktree: worktree, pullRequests: StandInPullRequests())
        let exclude = workspace.gitDirectory.appendingPathComponent("info/exclude")
        try Data("/build cache/\n/empty/\n/local notes.txt\n".utf8).write(to: exclude)
        try fm.createDirectory(at: workspace.work.appendingPathComponent("empty"), withIntermediateDirectories: true)
        let cleanPlan = try await delivery.plan(for: room, workspace: workspace)
        XCTAssertTrue(cleanPlan.ignored.isEmpty)
        let cache = workspace.work.appendingPathComponent("build cache")
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        for index in 1...500 { try Data().write(to: cache.appendingPathComponent("output-\(index)")) }
        let local = workspace.work.appendingPathComponent("local notes.txt")
        try Data("unfinished local notes\n".utf8).write(to: local)
        let plan = try await delivery.plan(for: room, workspace: workspace)
        XCTAssertEqual(plan.uncommitted, [])
        XCTAssertEqual(plan.ignored, ["build cache/", "local notes.txt"])
        XCTAssertNotEqual(plan, cleanPlan)

        let moved = Moved()
        do {
            try await worktree.retireWorkspace(workspace, expectedHead: plan.head, moveAside: { moved.urls.append($0) })
            XCTFail("Ignored local files must keep the worktree in place")
        } catch {
            XCTAssertEqual(error as? CommandWorktreeError, .ignoredFiles(["build cache/", "local notes.txt"]))
        }

        let outcome = try await delivery.deliver(room, workspace: workspace, approved: plan, push: false, openPullRequest: false,
                                                 title: "Notes", body: "", moveAside: { moved.urls.append($0) })
        XCTAssertFalse(outcome.retired)
        let notice = try XCTUnwrap(outcome.problems.first)
        XCTAssertTrue(notice.contains("build cache/"))
        XCTAssertTrue(notice.contains("local notes.txt"))
        XCTAssertFalse(notice.contains("output-1"))
        XCTAssertEqual(try git(["rev-parse", room.branch], in: repository), plan.head)
        XCTAssertTrue(moved.urls.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: local.path))
    }

    func testChangesBeyondTheIgnoredPathSummaryStillRequireConfirmation() async throws {
        let (room, workspace) = try await makeRoom()
        let delivery = CommandRoomDelivery(pullRequests: StandInPullRequests())
        try Data("*.local\n".utf8).write(to: workspace.gitDirectory.appendingPathComponent("info/exclude"))
        let names = (1...10).map { String(format: "draft-%02d.local", $0) }
        for name in names.dropLast() { try Data().write(to: workspace.work.appendingPathComponent(name)) }
        let approved = try await delivery.plan(for: room, workspace: workspace)
        try Data().write(to: workspace.work.appendingPathComponent(try XCTUnwrap(names.last)))
        let moved = Moved()
        do {
            _ = try await delivery.deliver(room, workspace: workspace, approved: approved, push: false, openPullRequest: false,
                                           title: "Notes", body: "", moveAside: { moved.urls.append($0) })
            XCTFail("A change after the first eight entries requires a new confirmation")
        } catch CommandDeliveryError.planChanged {}
        XCTAssertEqual(try git(["branch", "--list", room.branch], in: repository), "")
        let updated = try await delivery.plan(for: room, workspace: workspace)
        XCTAssertEqual(updated.ignored, names)

        let outcome = try await delivery.deliver(room, workspace: workspace, approved: updated, push: false, openPullRequest: false,
                                                 title: "Notes", body: "", english: true, moveAside: { moved.urls.append($0) })
        try assertIgnoredNotice(in: outcome, names: names)
        XCTAssertTrue(moved.urls.isEmpty)
    }

    func testRetirementRecheckSummarizesIgnoredFilesThatArriveDuringDelivery() async throws {
        try git(["remote", "add", "origin", origin.path], in: repository)
        let (room, workspace) = try await makeRoom()
        try Data("*.local\n".utf8).write(to: workspace.gitDirectory.appendingPathComponent("info/exclude"))
        let names = (1...10).map { String(format: "late-%02d.local", $0) }
        let pulls = StandInPullRequests(onOpen: {
            for name in names { try Data().write(to: workspace.work.appendingPathComponent(name)) }
        })
        let delivery = CommandRoomDelivery(pullRequests: pulls)
        let approved = try await delivery.plan(for: room, workspace: workspace)
        XCTAssertTrue(approved.ignored.isEmpty)
        let moved = Moved()
        let outcome = try await delivery.deliver(room, workspace: workspace, approved: approved, push: true, openPullRequest: true,
                                                 title: "Notes", body: "", english: true, moveAside: { moved.urls.append($0) })
        XCTAssertTrue(outcome.pushed)
        XCTAssertEqual(pulls.opened.count, 1)
        try assertIgnoredNotice(in: outcome, names: names)
        XCTAssertTrue(moved.urls.isEmpty)
    }

    private func assertIgnoredNotice(in outcome: CommandDeliveryOutcome, names: [String]) throws {
        XCTAssertFalse(outcome.retired)
        let notice = try XCTUnwrap(outcome.problems.first { $0.contains("Git ignores") })
        let lines = notice.components(separatedBy: "\n")
        XCTAssertTrue(lines[0].contains("\(names.count) local entries"))
        XCTAssertEqual(Array(lines.dropFirst()), Array(names.prefix(8)) + ["…"])
    }

    func testAChangedPreviewDoesNotCreateOrPushTheBranch() async throws {
        try git(["remote", "add", "origin", origin.path], in: repository)
        let (room, workspace) = try await makeRoom()
        let delivery = CommandRoomDelivery(pullRequests: StandInPullRequests())
        let approved = try await delivery.plan(for: room, workspace: workspace)
        try Data("draft\n".utf8).write(to: workspace.work.appendingPathComponent("draft.md"))
        do {
            _ = try await delivery.deliver(room, workspace: workspace, approved: approved, push: true, openPullRequest: false,
                                           title: "Notes", body: "")
            XCTFail("A changed preview requires a new confirmation.")
        } catch CommandDeliveryError.planChanged {}
        XCTAssertEqual(try git(["branch", "--list", room.branch], in: repository), "")
        XCTAssertEqual(try git(["ls-remote", "--heads", origin.path], in: repository), "")
        XCTAssertTrue(fm.fileExists(atPath: workspace.work.path))
    }

    func testStoppingDeliveryPreservesOnlyTheStepsAlreadyCompleted() async throws {
        for stage in DeliveryGate.Stage.allCases {
            let folder = sandbox.appendingPathComponent(String(describing: stage))
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appendingPathComponent("origin.git")
            try git(["init", "--quiet", "--bare", target.path], in: folder)
            try git(["remote", "add", "origin", target.path], in: repository)
            let (room, workspace) = try await makeRoom()
            let gate = DeliveryGate(stage)
            let prs = StandInPullRequests()
            let moved = Moved()
            let delivery = CommandRoomDelivery(git: gate, pullRequests: prs)
            let approved = try await delivery.plan(for: room, workspace: workspace)
            gate.arm()
            let operation = Task {
                try await delivery.deliver(room, workspace: workspace, approved: approved, push: true,
                                           openPullRequest: true, title: "Notes", body: "", english: true,
                                           moveAside: { moved.urls.append($0) })
            }
            let deadline = ContinuousClock.now + .seconds(5)
            while !gate.isWaiting, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(gate.isWaiting)
            operation.cancel()
            gate.proceed.signal()
            if stage == .beforeBranch {
                do {
                    _ = try await operation.value
                    XCTFail("Delivery should stop before creating a branch")
                } catch is CancellationError {}
                XCTAssertEqual(try git(["branch", "--list", room.branch], in: repository), "")
            } else {
                let outcome = try await operation.value
                XCTAssertEqual(try git(["rev-parse", room.branch], in: repository), room.head)
                XCTAssertEqual(outcome.pushed, stage == .afterPush)
                XCTAssertTrue(outcome.problems.contains { $0.contains("stopped") })
                XCTAssertFalse(outcome.retired)
                try git(["branch", "-D", room.branch], in: repository)
            }
            let remote = try git(["ls-remote", "--heads", target.path], in: repository)
            XCTAssertEqual(!remote.isEmpty, stage == .afterPush)
            XCTAssertTrue(prs.opened.isEmpty)
            XCTAssertTrue(moved.urls.isEmpty)
            XCTAssertTrue(fm.fileExists(atPath: workspace.work.path))
            try fm.removeItem(at: workspace.work)
            try git(["remote", "remove", "origin"], in: repository)
        }
    }

    func testPreviewIncludesEveryPushDestination() async throws {
        let mirror = sandbox.appendingPathComponent("mirror.git")
        try git(["init", "--quiet", "--bare", mirror.path], in: sandbox)
        try git(["remote", "add", "origin", origin.path], in: repository)
        try git(["remote", "set-url", "--add", "--push", "origin", origin.path], in: repository)
        try git(["remote", "set-url", "--add", "--push", "origin", mirror.path], in: repository)
        let (room, workspace) = try await makeRoom()
        let delivery = CommandRoomDelivery(pullRequests: StandInPullRequests())
        let plan = try await delivery.plan(for: room, workspace: workspace)
        XCTAssertEqual(plan.pushDestinations, [origin.path, mirror.path])
        let outcome = try await delivery.deliver(room, workspace: workspace, approved: plan, push: true, openPullRequest: false,
                                                 title: "Notes", body: "", retire: false)
        XCTAssertTrue(outcome.pushed, outcome.problems.joined(separator: "\n"))
        XCTAssertEqual(try git(["rev-parse", room.branch], in: origin), room.head)
        XCTAssertEqual(try git(["rev-parse", room.branch], in: mirror), room.head)
    }

    func testDeliveringPushesOpensThePullRequestAndRetiresTheWorktree() async throws {
        try git(["remote", "add", "origin", origin.path], in: repository)
        let (room, workspace) = try await makeRoom()
        let ownerHead = try git(["rev-parse", "HEAD"], in: repository)
        let ownerBranch = try git(["branch", "--show-current"], in: repository)
        let pulls = StandInPullRequests()
        let moved = Moved()
        let outcome = try await CommandRoomDelivery(pullRequests: pulls).deliver(
            room, workspace: workspace, push: true, openPullRequest: true, title: "Tidy the notes", body: "Body",
            moveAside: { moved.urls.append($0) })

        XCTAssertTrue(outcome.pushed, outcome.problems.joined(separator: "\n"))
        XCTAssertEqual(outcome.problems, [])
        XCTAssertEqual(try git(["rev-parse", "refs/heads/\(room.branch)"], in: repository), room.head, "the branch is in the owner's repository")
        XCTAssertEqual(try git(["rev-parse", "refs/heads/\(room.branch)"], in: origin), room.head, "and on origin")
        XCTAssertEqual(pulls.opened.map(\.branch), [room.branch])
        XCTAssertEqual(pulls.opened.first?.title, "Tidy the notes")
        XCTAssertEqual(pulls.opened.first?.body, "Body")
        XCTAssertEqual(outcome.pullRequestURL, "https://github.com/example/notes/pull/7")
        XCTAssertTrue(outcome.retired)
        XCTAssertEqual(moved.urls, [workspace.work, workspace.gitDirectory], "the WIP area and the room's git data go aside, nothing is deleted")
        // The owner's own checkout is exactly as it was.
        XCTAssertEqual(try git(["rev-parse", "HEAD"], in: repository), ownerHead)
        XCTAssertEqual(try git(["branch", "--show-current"], in: repository), ownerBranch)
        XCTAssertEqual(try git(["for-each-ref", "refs/airoom"], in: repository), "", "AI Room's own refs are cleaned up")
    }

    func testWithoutAPushThereIsNoPullRequestAndUncommittedWorkKeepsTheWorktree() async throws {
        try git(["remote", "add", "origin", origin.path], in: repository)
        let (room, workspace) = try await makeRoom()
        try Data("draft\n".utf8).write(to: workspace.work.appendingPathComponent("draft.md"))
        let pulls = StandInPullRequests()
        let moved = Moved()
        let outcome = try await CommandRoomDelivery(pullRequests: pulls).deliver(
            room, workspace: workspace, push: false, openPullRequest: true, title: "t", body: "b",
            moveAside: { moved.urls.append($0) })
        XCTAssertFalse(outcome.pushed)
        XCTAssertTrue(pulls.opened.isEmpty, "a pull request needs the pushed branch")
        XCTAssertFalse(outcome.retired)
        XCTAssertTrue(moved.urls.isEmpty)
        XCTAssertTrue(outcome.problems.contains { $0.contains("draft.md") }, outcome.problems.joined(separator: "\n"))
        XCTAssertEqual(try git(["rev-parse", "refs/heads/\(room.branch)"], in: repository), room.head)
        XCTAssertFalse(try git(["ls-remote", "--heads", origin.path], in: repository).contains(room.branch), "nothing was pushed")
    }

    func testARepositoryWithoutOriginKeepsTheBranchLocal() async throws {
        let (room, workspace) = try await makeRoom()
        let outcome = try await CommandRoomDelivery(pullRequests: StandInPullRequests()).deliver(
            room, workspace: workspace, push: true, openPullRequest: true, title: "t", body: "b", retire: false)
        XCTAssertFalse(outcome.pushed)
        XCTAssertNil(outcome.pullRequestURL)
        XCTAssertTrue(outcome.problems.contains { $0.contains("origin") })
        XCTAssertEqual(try git(["rev-parse", "refs/heads/\(room.branch)"], in: repository), room.head)
    }

    func testAFailedPullRequestIsReportedAndTheRestStillHappens() async throws {
        try git(["remote", "add", "origin", origin.path], in: repository)
        let (room, workspace) = try await makeRoom()
        let pulls = StandInPullRequests()
        pulls.failure = "no permission"
        let moved = Moved()
        let outcome = try await CommandRoomDelivery(pullRequests: pulls).deliver(
            room, workspace: workspace, push: true, openPullRequest: true, title: "t", body: "b",
            moveAside: { moved.urls.append($0) })
        XCTAssertTrue(outcome.pushed)
        XCTAssertNil(outcome.pullRequestURL)
        XCTAssertTrue(outcome.problems.contains { $0.contains("no permission") })
        XCTAssertTrue(outcome.retired)
    }

    func testAnOwnersBranchOfTheSameNameIsNeverMoved() async throws {
        let (room, workspace) = try await makeRoom()
        try git(["branch", room.branch], in: repository) // the owner's own, at their HEAD
        let theirs = try git(["rev-parse", "refs/heads/\(room.branch)"], in: repository)
        do {
            _ = try await CommandRoomDelivery(pullRequests: StandInPullRequests()).deliver(
                room, workspace: workspace, push: false, openPullRequest: false, title: "t", body: "b", retire: false)
            XCTFail("delivery went ahead over the owner's branch")
        } catch let error as CommandWorktreeError {
            XCTAssertEqual(error, .branchExists(room.branch))
        }
        XCTAssertEqual(try git(["rev-parse", "refs/heads/\(room.branch)"], in: repository), theirs)
    }

    func testDeliveringAgainAfterAFailedPushIsFine() async throws {
        let (room, workspace) = try await makeRoom()
        let delivery = CommandRoomDelivery(pullRequests: StandInPullRequests())
        _ = try await delivery.deliver(room, workspace: workspace, push: true, openPullRequest: false, title: "t", body: "b", retire: false)
        try git(["remote", "add", "origin", origin.path], in: repository)
        let again = try await delivery.deliver(room, workspace: workspace, push: true, openPullRequest: false, title: "t", body: "b", retire: false)
        XCTAssertTrue(again.pushed, again.problems.joined(separator: "\n"))
        XCTAssertEqual(try git(["rev-parse", "refs/heads/\(room.branch)"], in: origin), room.head)
    }

    func testAFailedPushIsReportedAndNoPullRequestIsOpened() async throws {
        try git(["remote", "add", "origin", sandbox.appendingPathComponent("missing.git").path], in: repository)
        let (room, workspace) = try await makeRoom()
        let pulls = StandInPullRequests()
        let outcome = try await CommandRoomDelivery(pullRequests: pulls).deliver(
            room, workspace: workspace, push: true, openPullRequest: true, title: "t", body: "b", retire: false)
        XCTAssertFalse(outcome.pushed)
        XCTAssertNil(outcome.compareURL)
        XCTAssertTrue(pulls.opened.isEmpty, "nothing to open a pull request from")
        XCTAssertTrue(outcome.problems.contains { $0.hasPrefix("推送失敗") }, outcome.problems.joined(separator: "\n"))
        XCTAssertEqual(try git(["rev-parse", "refs/heads/\(room.branch)"], in: repository), room.head, "the branch is still handed back")
    }

    func testARoomWithoutCommitsHasNothingToDeliver() async throws {
        let (room, workspace) = try await makeRoom(commits: 0)
        do {
            _ = try await CommandRoomDelivery(pullRequests: StandInPullRequests()).deliver(
                room, workspace: workspace, push: false, openPullRequest: false, title: "t", body: "b")
            XCTFail("an empty branch was delivered")
        } catch let error as CommandDeliveryError {
            XCTAssertEqual(error, .nothingToDeliver)
        }
        XCTAssertFalse(try GitProcessRunner().run(["show-ref", "--verify", "--quiet", "refs/heads/\(room.branch)"], in: repository, input: nil).succeeded)
    }

    func testGitHubRemotesInTheirUsualSpellings() {
        XCTAssertEqual(CommandRoomDelivery.gitHubRepository("https://github.com/GangeWang/AI-Room-Native.git"), "GangeWang/AI-Room-Native")
        XCTAssertEqual(CommandRoomDelivery.gitHubRepository("git@github.com:o/r.git"), "o/r")
        XCTAssertEqual(CommandRoomDelivery.gitHubRepository("ssh://git@github.com/o/r"), "o/r")
        XCTAssertNil(CommandRoomDelivery.gitHubRepository("https://gitlab.com/o/r.git"))
        XCTAssertNil(CommandRoomDelivery.gitHubRepository("/tmp/origin.git"))
        XCTAssertEqual(CommandRoomDelivery.compareURL(remote: "git@github.com:o/r.git", branch: "command-room/20261205-notes"),
                       "https://github.com/o/r/compare/command-room/20261205-notes?expand=1")
    }
}

private extension CommandRoomDelivery {
    func deliver(_ room: CommandRoom, workspace: RoomWorkspace, push: Bool, openPullRequest: Bool,
                 title: String, body: String, retire: Bool = true, moveAside: (@Sendable (URL) throws -> Void)? = nil)
        async throws -> CommandDeliveryOutcome {
        let approved = try await plan(for: room, workspace: workspace)
        return try await deliver(room, workspace: workspace, approved: approved, push: push, openPullRequest: openPullRequest,
                                 title: title, body: body, retire: retire, moveAside: moveAside)
    }
}
