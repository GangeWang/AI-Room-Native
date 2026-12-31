import Foundation
import XCTest
@testable import AIROOMCore
#if os(Windows)
import AIROOMFiles
#endif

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
        private var running = 0
        private var last: (command: [String], end: ContinuousClock.Instant) = ([], .now)

        init(_ stage: Stage) { self.stage = stage }
        func arm() { lock.withLock { armed = true } }
        var isWaiting: Bool { lock.withLock { waiting } }
        var lastCommand: [String] { lock.withLock { last.command } }
        /// For how long no Git command has been running.
        var idle: Duration { lock.withLock { running > 0 ? .zero : last.end.duration(to: .now) } }

        func run(_ arguments: [String], in directory: URL, input: Data?, environment: [String: String]) throws -> GitResult {
            let shouldPause = lock.withLock {
                running += 1
                last.command = arguments
                guard armed, !waiting else { return false }
                if arguments.contains("get-url") { remoteReads += 1 }
                return switch stage {
                case .beforeBranch: arguments.contains("log")
                case .beforePush: remoteReads == 3 && arguments.contains("get-url")
                case .afterPush: arguments.contains("push")
                }
            }
            defer { lock.withLock { running -= 1; last.end = .now } }
            let result = try git.run(arguments, in: directory, input: input, environment: environment)
            if shouldPause {
                lock.withLock { waiting = true }
                proceed.wait()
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

    private func commitAfter(_ head: String, also parent: String? = nil) throws -> String {
        let parents = ["-p", head] + (parent.map { ["-p", $0] } ?? [])
        return try git(["-c", "user.name=Owner", "-c", "user.email=owner@example.invalid", "-c", "commit.gpgSign=false",
                        "commit-tree", "\(head)^{tree}", "-m", "Keep the delivered changes"] + parents, in: repository)
    }

    func testCleanupProofRequiresALocalBranchAndRechecksItBeforeMoving() throws {
        let commands = CommandGit(git: GitProcessRunner())
        let branch = "handed-back", ref = "refs/heads/\(branch)"
        let base = try git(["rev-parse", "HEAD"], in: repository)
        let head = try commitAfter(base)
        func capture() throws -> DeliveredBranch {
            try DeliveredBranch(owner: repository, branch: branch, head: head, commands: commands)
        }
        try git(["update-ref", "refs/tags/archive", head], in: repository)
        try git(["update-ref", "refs/remotes/origin/archive", head], in: repository)
        XCTAssertThrowsError(try capture(), "Tags and remote-tracking refs are not local branches.")
        try git(["update-ref", ref, head], in: repository)
        let initial = try capture()
        let advanced = try commitAfter(head)
        try git(["update-ref", ref, advanced, head], in: repository)
        XCTAssertThrowsError(try initial.recheck(using: commands))
        let current = try capture()
        XCTAssertEqual(current.localHead, advanced)
        XCTAssertNoThrow(try current.recheck(using: commands))
        try git(["update-ref", ref, base, advanced], in: repository)
        XCTAssertThrowsError(try capture(), "A rewind must not allow cleanup.")
        try git(["update-ref", "-d", ref, base], in: repository)
        try git(["update-ref", "refs/heads/merged", advanced], in: repository)
        let merged = try capture()
        XCTAssertNil(merged.localHead)
        try git(["update-ref", "-d", "refs/heads/merged", advanced], in: repository)
        try git(["update-ref", "refs/heads/renamed", advanced], in: repository)
        XCTAssertThrowsError(try merged.recheck(using: commands), "Even a new ref at the same tip needs review.")
        XCTAssertNoThrow(try capture())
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

    #if os(Windows)
    /// Reproduce #487's two Explorer checks without sending any test data to
    /// the shell. Old receipts still require the same cleanup/review defenses,
    /// even though the default private bin no longer refuses long children.
    private func legacyChecks(_ workspace: RoomWorkspace) -> @Sendable (URL) throws -> Void {
        { first in
            XCTAssertEqual(first.path, workspace.work.path)
            let trash = SystemTrash()
            try trash.checkForRecycle(workspace.work)
            try trash.checkForRecycle(workspace.gitDirectory)
            XCTFail("This fixture must reproduce the original shell refusal.")
            throw CocoaError(.fileWriteUnknown)
        }
    }

    private func longWorktreeFolder(_ length: Int, in parent: URL) throws -> URL {
        let units = length - parent.path.utf16.count - 1
        guard (2...255).contains(units) else { throw CocoaError(.fileWriteInvalidFileName) }
        let name = String(repeating: "w", count: units - 2) + "🍵"
        let folder = parent.appendingPathComponent(name, isDirectory: true)
        XCTAssertEqual(folder.path.utf16.count, length)
        return folder
    }

    func testLongWorkingDirectoryStopsBeforeGitCanCreateOrStageFiles() async throws {
        let runner = FakeGitRunner()
        let tree = CommandWorktree(git: runner)
        let work = try longWorktreeFolder(257, in: sandbox)
        let workspace = RoomWorkspace(work: work, gitDirectory: sandbox.appendingPathComponent("new.git"))
        let expected = CommandWorktreeError.gitDirectoryTooLong(WindowsRecycleFixture.path(work))
        do {
            _ = try await tree.createWorkspace(workspace, from: repository, branch: "command-room/long", workerExecutors: [.claude])
            XCTFail("Must refuse before changing the owner's repository")
        } catch let error as CommandWorktreeError { XCTAssertEqual(error, expected) }
        XCTAssertTrue(runner.calls.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: work.path))
        XCTAssertFalse(fm.fileExists(atPath: workspace.gitDirectory.path))
        let commands = CommandGit(git: runner)
        for command in [["init"], ["status", "--porcelain=v1"], ["add", "--all", "--", "notes.md"]] {
            XCTAssertThrowsError(try commands.run(command, in: work)) {
                XCTAssertEqual($0 as? CommandWorktreeError, expected)
            }
        }
        XCTAssertTrue(runner.calls.isEmpty)
        // Long arguments in a short root are supported. Do not cap the whole command.
        let path = String(repeating: "sub/", count: 75) + "notes.md"
        _ = try commands.run(["status", "--", path], in: repository)
        XCTAssertEqual(runner.calls.count, 1)
        XCTAssertEqual(runner.calls.first?.arguments.last, path)
    }

    func testLongWorkingDirectoryCannotTurnPresentFilesIntoDeletionCommits() async throws {
        let (room, workspace) = try await makeRoom()
        let expectedHead = try XCTUnwrap(room.head)
        let tree = CommandWorktree()
        let copies = WorkspaceCopies()
        let parent = sandbox.appendingPathComponent(String(repeating: "b", count: 55), isDirectory: true)
        try fm.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? copies.remove(parent) }
        let note = "notes.md"
        let bytes = try Data(contentsOf: workspace.work.appendingPathComponent(note))
        let index = workspace.gitDirectory.appendingPathComponent("index")
        let before = try Data(contentsOf: index)
        for length in [257, 258] {
            let work = try longWorktreeFolder(length, in: parent)
            try copies.copy(workspace.work, to: work)
            let deep = RoomWorkspace(work: work, gitDirectory: workspace.gitDirectory)
            let expected = CommandWorktreeError.gitDirectoryTooLong(WindowsRecycleFixture.path(work))
            do {
                _ = try await tree.changes(in: deep)
                return XCTFail("Git may report the existing note as deleted")
            } catch let error as CommandWorktreeError { XCTAssertEqual(error, expected) }
            do {
                _ = try await tree.prepareCommit(path: note, in: deep, expectedHead: expectedHead)
                XCTFail("An unreadable checkout cannot supply a commit tree")
            } catch let error as CommandWorktreeError { XCTAssertEqual(error, expected) }
            do {
                _ = try await tree.commit(path: note, message: "must not commit", in: deep, expectedHead: expectedHead)
                XCTFail("An unreadable checkout cannot be committed directly")
            } catch let error as CommandWorktreeError { XCTAssertEqual(error, expected) }
            let currentHead = try await tree.head(of: workspace)
            XCTAssertEqual(currentHead, expectedHead)
            XCTAssertEqual(try Data(contentsOf: index), before)
            XCTAssertEqual(try WindowsRecycleFixture.read(work.appendingPathComponent(note)), bytes)
            XCTAssertEqual(try Data(contentsOf: workspace.work.appendingPathComponent(note)), bytes)
        }
    }

    func testShortJunctionCannotHideAnOverlongGitDirectory() async throws {
        let (room, workspace) = try await makeRoom()
        let head = try XCTUnwrap(room.head), tree = CommandWorktree(), copies = WorkspaceCopies()
        let target = try longWorktreeFolder(217, in: sandbox)
        let alias = sandbox.appendingPathComponent("short", isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        defer { try? copies.remove(target) }
        try WindowsFileFixture.junction(at: alias, to: target)
        defer { try? copies.remove(alias) }
        let index = workspace.gitDirectory.appendingPathComponent("index")
        let original = try Data(contentsOf: index)
        for length in [257, 258, 256] {
            let real = try longWorktreeFolder(length, in: target)
            let viaLink = alias.appendingPathComponent(real.lastPathComponent, isDirectory: true)
            let linked = RoomWorkspace(work: viaLink, gitDirectory: workspace.gitDirectory)
            XCTAssertLessThan(viaLink.path.utf16.count, 257)
            let expected = CommandWorktreeError.gitDirectoryTooLong(WindowsRecycleFixture.path(real))
            if length > 256 {
                // Even the not-yet-created suffix of a junction must count.
                let runner = FakeGitRunner()
                do {
                    _ = try await CommandWorktree(git: runner).createWorkspace(linked, from: repository,
                        branch: room.branch, workerExecutors: [.claude])
                    XCTFail("Creating the worktree should stop before Git")
                } catch let error as CommandWorktreeError { XCTAssertEqual(error, expected) }
                XCTAssertTrue(runner.calls.isEmpty)
            }
            try copies.copy(workspace.work, to: real)
            let resolved = try XCTUnwrap(WindowsLandingPath.of(viaLink.path))
            XCTAssertEqual(resolved.utf16.count, length)
            let note = viaLink.appendingPathComponent("notes.md")
            let bytes = Data("A real edit through a short junction\n".utf8)
            if length == 256 {
                let clean = try await tree.changes(in: linked)
                XCTAssertTrue(clean.isEmpty)
                try bytes.write(to: note)
                let prepared = try await tree.prepareCommit(path: "notes.md", in: linked, expectedHead: head)
                let committed = try await tree.commit(prepared, message: "Valid edit", in: linked)
                XCTAssertNotEqual(committed, head)
                XCTAssertEqual(try git(["show", "HEAD:notes.md"], in: viaLink), "A real edit through a short junction")
                continue
            }
            do {
                _ = try await tree.changes(in: linked)
                XCTFail("A clean checkout must not become a list of deletions")
            } catch let error as CommandWorktreeError { XCTAssertEqual(error, expected) }
            try bytes.write(to: note)
            do {
                _ = try await tree.prepareCommit(path: "notes.md", in: linked, expectedHead: head)
                XCTFail("Must not offer deletion of an existing file")
            } catch let error as CommandWorktreeError { XCTAssertEqual(error, expected) }
            let current = try await tree.head(of: workspace)
            XCTAssertEqual(current, head)
            XCTAssertEqual(try Data(contentsOf: index), original)
            XCTAssertEqual(try Data(contentsOf: note), bytes)
        }
    }

    func testLongWorktreeRootReportsTheGitLimitBeforeAnyRetirement() async throws {
        let (room, workspace) = try await makeRoom()
        let tree = CommandWorktree()
        let delivery = CommandRoomDelivery(worktree: tree)
        let copies = WorkspaceCopies()
        let parent = sandbox.appendingPathComponent(String(repeating: "p", count: 55), isDirectory: true)
        try fm.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? copies.remove(parent) }
        let note = "notes.md"
        let bytes = try Data(contentsOf: workspace.work.appendingPathComponent(note))
        for length in [248, 256, 257, 258, 259, 260, 262, 300] {
            let folder = try longWorktreeFolder(length, in: parent)
            try copies.copy(workspace.work, to: folder)
            let deep = RoomWorkspace(work: folder, gitDirectory: workspace.gitDirectory)
            // A path may still work as Git's current directory even when
            // Explorer cannot safely recycle it. Leave delivery available.
            if length <= 256 {
                let plan = try await delivery.plan(for: room, workspace: deep)
                XCTAssertEqual(plan.head, room.head)
                XCTAssertTrue(plan.uncommitted.isEmpty && plan.ignored.isEmpty)
                do {
                    try await tree.retireWorkspace(deep, expectedHead: room.head, moveAside: legacyChecks(deep))
                    XCTFail("The legacy Explorer policy must still reject a \(length)-unit directory.")
                } catch let error as RecycleFailure {
                    XCTAssertEqual(error.reason, .pathTooLong)
                    XCTAssertEqual(error.path, WindowsRecycleFixture.path(folder))
                }
            } else {
                let expected = CommandWorktreeError.gitDirectoryTooLong(WindowsRecycleFixture.path(folder))
                do {
                    _ = try await delivery.preview(for: room, workspace: deep)
                    XCTFail("An unreadable Git status must not become a preview at \(length).")
                } catch let error as CommandWorktreeError { XCTAssertEqual(error, expected) }
                do {
                    try await tree.retireWorkspace(deep, expectedHead: room.head)
                    XCTFail("The original worktree must stay at \(length).")
                } catch let error as CommandWorktreeError { XCTAssertEqual(error, expected) }
            }
            XCTAssertEqual(try WindowsRecycleFixture.read(folder.appendingPathComponent(note)), bytes)
            let originalHead = try await tree.head(of: workspace)
            XCTAssertEqual(originalHead, room.head)
        }
    }

    @MainActor func testRestoringWorkAfterASecondMoveRefusalLetsOnlyCleanupFinish() async throws {
        try git(["remote", "add", "origin", origin.path], in: repository)
        let (initial, workspace) = try await makeRoom()
        var room = initial
        let bin = sandbox.appendingPathComponent("stand-in")
        let record = sandbox.appendingPathComponent("state")
        let moved = Moved()
        let delivery = CommandRoomDelivery(pullRequests: StandInPullRequests())
        let partial = try await delivery.deliver(room, workspace: workspace, push: true,
                                                openPullRequest: true, title: "Notes", body: "") { item in
            if item.path == workspace.work.path {
                try FileManager.default.moveItem(at: item, to: bin)
            } else {
                // The second folder becomes busy after the first one was moved.
                let marker = item.appendingPathComponent("lock-471")
                try Data("locked".utf8).write(to: marker)
                let unlock = try WindowsFileFixture.denyDeletion(of: marker)
                defer { unlock(); try? FileManager.default.removeItem(at: marker) }
                try SystemTrash().checkForRecycle(item)
                XCTFail("Expected the real sharing refusal")
            }
        }
        XCTAssertTrue(partial.pushed && !partial.retired)
        XCTAssertEqual(partial.problems.count, 2)
        let first = try XCTUnwrap(partial.problems.first)
        let last = try XCTUnwrap(partial.problems.last)
        XCTAssertTrue(first.contains(WindowsRecycleFixture.path(workspace.gitDirectory)), first)
        XCTAssertTrue(last.contains("還原") && last.contains(WindowsRecycleFixture.path(workspace.work)), last)
        XCTAssertFalse(fm.fileExists(atPath: workspace.work.path))
        XCTAssertTrue(fm.fileExists(atPath: workspace.gitDirectory.path))
        try fm.moveItem(at: bin, to: workspace.work)

        room.delivery = partial
        room.status = .finished
        let disk = try LocalStateStore(root: record, protector: BackupTestProtector())
        var saved = SavedState()
        saved.commandRooms.rooms = [room]
        try disk.save(saved)
        let state = ArchiveState(persistence: disk, runner: CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer()))
        state.acceptLoadedState(try disk.load())
        let hub = CommandRoomHub(archiveStore: state, activity: ActivityState(),
            quotas: AccountQuotas(state: state, reader: CountingQuotaReader()), runner: ScriptedRunner(),
            dataFolder: workspace.gitDirectory.deletingLastPathComponent(), socketFolder: sandbox,
            toolExecutable: { nil }, moveAside: { moved.urls.append($0) },
            notify: { _ in XCTFail("Cleaning up must not announce another delivery") })
        XCTAssertTrue(hub.canDeliver(room.id))
        let plan = try await hub.deliveryPlan(room.id).get()
        XCTAssertTrue(plan.cleanupOnly)
        let result = await hub.deliver(room.id, approved: plan, push: false, openPullRequest: false, title: "", body: "")
        XCTAssertEqual(result, .delivered)
        XCTAssertEqual(moved.urls.map(\.path), [workspace.work.path, workspace.gitDirectory.path])
        XCTAssertFalse(hub.canDeliver(room.id))
        let reopened = try XCTUnwrap(disk.load().commandRooms.rooms.first?.delivery)
        XCTAssertTrue(reopened.retired && reopened.pushed && reopened.problems.isEmpty)
        XCTAssertEqual(reopened.pullRequestURL, partial.pullRequestURL)
        XCTAssertNil(reopened.recyclePending)
    }

    func testMoveReceiptRequiresBothOriginalDirectoriesEvenWhenWorkIsAbsent() throws {
        let parent = sandbox.appendingPathComponent("parent", isDirectory: true)
        let git = sandbox.appendingPathComponent("metadata", isDirectory: true)
        let workspace = RoomWorkspace(work: parent.appendingPathComponent("work", isDirectory: true), gitDirectory: git)
        try fm.createDirectory(at: workspace.work, withIntermediateDirectories: true)
        try fm.createDirectory(at: git, withIntermediateDirectories: false)
        let receipt = try XCTUnwrap(WorktreeMoveReceipt(workspace))
        try fm.moveItem(at: workspace.work, to: sandbox.appendingPathComponent("kept"))
        XCTAssertTrue(try receipt.isAbsent(workspace))
        for original in [parent, git] {
            let previous = sandbox.appendingPathComponent("saved")
            try fm.moveItem(at: original, to: previous)
            try fm.createDirectory(at: original, withIntermediateDirectories: false)
            XCTAssertThrowsError(try receipt.isAbsent(workspace)) {
                XCTAssertEqual($0 as? CommandDeliveryError, .planChanged, original.path)
            }
            try fm.removeItem(at: original)
            try fm.moveItem(at: previous, to: original)
            XCTAssertTrue(try receipt.isAbsent(workspace))
        }
    }

    func testRetryAfterTheOwnerAdvancesRequiresReviewAndNeverMovesTheBranch() async throws {
        let (original, workspace) = try await makeRoom()
        var room = original
        let head = try XCTUnwrap(room.head)
        let path = try WindowsRecycleFixture.makeLongFile(in: workspace.gitDirectory)
        let pulls = StandInPullRequests()
        let sender = CommandRoomDelivery(pullRequests: pulls)
        room.delivery = try await sender.deliver(room, workspace: workspace, push: false, openPullRequest: false,
                                                 title: "", body: "", moveAside: legacyChecks(workspace))
        room.status = .finished
        XCTAssertTrue(room.isRetryingRecycle)
        try WindowsRecycleFixture.remove(path)
        let first = try await sender.plan(for: room, workspace: workspace)
        let branch = "refs/heads/\(room.branch)"
        let newer = try commitAfter(head)
        try git(["update-ref", branch, newer, head], in: repository)
        let moved = Moved()
        try await rejectRefChangeAtMove(first, in: workspace)
        do {
            _ = try await sender.deliver(room, workspace: workspace, approved: first, push: false, openPullRequest: false,
                                         title: "", body: "", moveAside: { moved.urls.append($0) })
            XCTFail("A change after review must stop cleanup")
        } catch CommandDeliveryError.planChanged {}
        XCTAssertTrue(moved.urls.isEmpty)
        let next = try await sender.preview(for: room, workspace: workspace)
        XCTAssertEqual(next.localBranchHead, newer)
        XCTAssertEqual(next.head, head)
        XCTAssertTrue(next.cleanupOnly)
        let result = try await sender.deliver(room, workspace: workspace, approved: next, push: false, openPullRequest: false,
                                              title: "", body: "", moveAside: { moved.urls.append($0) })
        XCTAssertEqual(moved.urls, [workspace.work, workspace.gitDirectory])
        XCTAssertTrue(result.retired)
        XCTAssertEqual(result.head, head)
        XCTAssertEqual(try git(["rev-parse", branch], in: repository), newer)
        XCTAssertTrue(pulls.opened.isEmpty)
    }

    /// Exercise the last check independently of the earlier preview comparison.
    private func rejectRefChangeAtMove(_ plan: CommandDeliveryPlan, in workspace: RoomWorkspace) async throws {
        let moved = Moved()
        do {
            try await CommandWorktree().retryRetirement(workspace, receipt: plan.movedWorktree,
                                                        keptBy: XCTUnwrap(plan.keptBy), moveAside: { moved.urls.append($0) })
            XCTFail("The reviewed local branch changed while checking the worktree")
        } catch CommandDeliveryError.planChanged {}
        XCTAssertTrue(moved.urls.isEmpty)
    }

    func testMovedTrackedWorktreeNeedsNewApprovalAndRecyclesOnlyItsGitData() async throws {
        try await checkMovedWorktree(push: true)
    }

    func testAnInUseLocalDeliveryCanRetryCleanupWithoutAuthorizingAPush() async throws {
        try git(["remote", "add", "origin", origin.path], in: repository)
        let (initial, workspace) = try await makeRoom()
        var room = initial
        let pulls = StandInPullRequests()
        let sender = CommandRoomDelivery(pullRequests: pulls)
        let note = workspace.work.appendingPathComponent("notes.md")
        let release = try WindowsFileFixture.denyDeletion(of: note)
        let result: CommandDeliveryOutcome
        do {
            defer { release() }
            result = try await sender.deliver(room, workspace: workspace, push: false, openPullRequest: false, title: "", body: "")
        }
        XCTAssertFalse(result.pushed || result.retired)
        XCTAssertEqual(result.pushRequested, false)
        XCTAssertTrue(fm.fileExists(atPath: note.path))
        room.delivery = try JSONDecoder().decode(CommandDeliveryOutcome.self, from: JSONEncoder().encode(result))
        room.status = .finished
        let reviewed = try await sender.plan(for: room, workspace: workspace)
        XCTAssertTrue(reviewed.cleanupOnly)
        XCTAssertTrue(reviewed.pushDestinations.isEmpty)
        XCTAssertFalse(reviewed.canOpenPullRequest)
        let moved = Moved()
        do {
            _ = try await sender.deliver(room, workspace: workspace, approved: reviewed, push: true, openPullRequest: true,
                                         title: "", body: "", moveAside: { moved.urls.append($0) })
            XCTFail("An approved cleanup cannot authorize a new push.")
        } catch CommandDeliveryError.planChanged {}
        XCTAssertTrue(moved.urls.isEmpty)
        let done = try await sender.deliver(room, workspace: workspace, approved: reviewed, push: false, openPullRequest: false,
                                            title: "", body: "", moveAside: { moved.urls.append($0) })
        XCTAssertTrue(done.retired)
        XCTAssertFalse(done.pushed)
        XCTAssertTrue(pulls.opened.isEmpty)
        XCTAssertEqual(moved.urls.count, 2)
    }

    func testLocalHandBackAlsoAllowsMovingTheWholeTrackedWorktree() async throws {
        try await checkMovedWorktree(push: false)
    }

    private func checkMovedWorktree(push: Bool) async throws {
        try git(["remote", "add", "origin", origin.path], in: repository)
        let (initial, workspace) = try await makeRoom()
        var room = initial
        let file = try WindowsRecycleFixture.makeLongFile(in: workspace.work, length: 262)
        let name = file.lastPathComponent
        let message = CommandCommitMessage.make(summary: "Add tracked file", path: name, room: room.id,
                                                task: UUID(), member: "Tess")
        room.head = try await CommandWorktree().commit(path: name, message: message, in: workspace,
                                                       expectedHead: XCTUnwrap(room.head))
        let pulls = StandInPullRequests()
        let sender = CommandRoomDelivery(pullRequests: pulls)
        let refusal = try await sender.deliver(room, workspace: workspace, push: push, openPullRequest: push,
                                               title: "T", body: "", moveAside: legacyChecks(workspace))
        XCTAssertEqual(refusal.pushed, push)
        XCTAssertNotNil(refusal.worktreeMove)
        XCTAssertTrue(refusal.problems.last?.contains("整個移到") == true, "\(refusal.problems)")
        XCTAssertTrue(refusal.problems.last?.contains(WindowsRecycleFixture.path(workspace.work)) == true)
        room.delivery = try JSONDecoder().decode(CommandDeliveryOutcome.self, from: JSONEncoder().encode(refusal))
        room.status = .finished
        let first = try await sender.plan(for: room, workspace: workspace)
        XCTAssertTrue(first.cleanupOnly)
        XCTAssertFalse(first.gitDataOnly)
        let kept = sandbox.appendingPathComponent("kept", isDirectory: true)
        try fm.moveItem(at: workspace.work, to: kept)
        var uncertain = refusal
        do {
            try SystemTrash().checkForRecycle(workspace.work)
            XCTFail("Cannot confirm an absent source.")
        } catch let problem as RecycleFailure {
            XCTAssertEqual(problem.reason, .unconfirmed)
            XCTAssertNotNil(uncertain.recordRefusal(problem, workspace: workspace, english: true))
            XCTAssertNil(uncertain.worktreeMove)
        }
        var old = room
        old.delivery?.worktreeMove = nil
        let archive = try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: archive, as: UTF8.self).contains("worktreeMove"))
        let reopened = try JSONDecoder().decode(CommandRoom.self, from: archive)
        do {
            _ = try await sender.plan(for: reopened, workspace: workspace)
            XCTFail("A missing worktree alone never authorizes retiring the remaining directory.")
        } catch {
            XCTAssertTrue(fm.fileExists(atPath: workspace.gitDirectory.appendingPathComponent("HEAD").path))
        }
        let moved = Moved()
        func reject(_ plan: CommandDeliveryPlan, _ why: String) async throws {
            do {
                _ = try await sender.deliver(room, workspace: workspace, approved: plan, push: false, openPullRequest: false,
                                             title: "", body: "", moveAside: { moved.urls.append($0) })
                XCTFail(why)
            } catch CommandDeliveryError.planChanged {}
            XCTAssertTrue(moved.urls.isEmpty)
        }
        try await reject(first, "The original plan cannot authorize Git-only recycling.")
        let reviewed = try await sender.preview(for: room, workspace: workspace)
        XCTAssertTrue(reviewed.cleanupOnly && reviewed.gitDataOnly)
        XCTAssertEqual(reviewed.commits, first.commits)
        XCTAssertEqual(reviewed.files, first.files)
        XCTAssertTrue(reviewed.pushDestinations.isEmpty)
        XCTAssertFalse(reviewed.canOpenPullRequest)
        let aside = sandbox.appendingPathComponent("original-git", isDirectory: true)
        try fm.moveItem(at: workspace.gitDirectory, to: aside)
        try fm.copyItem(at: aside, to: workspace.gitDirectory)
        try await reject(reviewed, "Even identical files in replacement metadata require a new review.")
        try fm.moveItem(at: workspace.gitDirectory, to: sandbox.appendingPathComponent("replacement"))
        try fm.moveItem(at: aside, to: workspace.gitDirectory)
        try fm.createDirectory(at: workspace.work, withIntermediateDirectories: true)
        try await reject(reviewed, "A new folder appeared at the old worktree location.")
        try fm.removeItem(at: workspace.work)
        let scoped = ["--git-dir=\(workspace.gitDirectory.path)", "--work-tree=\(repository.path)"]
        try git(scoped + ["update-index", "--force-remove", "notes.md"], in: repository)
        try await reject(reviewed, "Handed-back files differ from the staged work.")
        let head = try XCTUnwrap(room.head)
        try git(scoped + ["read-tree", head], in: repository)
        try git(scoped + ["update-ref", "refs/heads/another", head], in: repository)
        try git(scoped + ["symbolic-ref", "HEAD", "refs/heads/another"], in: repository)
        try await reject(reviewed, "The private checkout no longer names this room's branch.")
        try git(scoped + ["symbolic-ref", "HEAD", "refs/heads/\(room.branch)"], in: repository)
        try git(scoped + ["update-ref", "HEAD", head + "^"], in: repository)
        try await reject(reviewed, "The private branch moved.")
        try git(scoped + ["update-ref", "HEAD", head], in: repository)
        try git(["update-ref", "refs/heads/\(room.branch)", head + "^"], in: repository)
        try await reject(reviewed, "The owner's branch moved.")
        try git(["update-ref", "refs/heads/\(room.branch)", head], in: repository)
        var accepted = reviewed
        if !push {
            let branch = "refs/heads/\(room.branch)"
            try git(["update-ref", "-d", branch, head], in: repository)
            do {
                _ = try await sender.preview(for: room, workspace: workspace)
                XCTFail("A dangling object does not preserve the delivered commit.")
            } catch let error as CommandDeliveryError {
                XCTAssertEqual(error, .localCopyUnverified(head))
            }
            let carried = "refs/heads/integrated"
            let merged = try commitAfter(head, also: "HEAD")
            try git(["update-ref", carried, merged], in: repository)
            let oldApproval = try await sender.preview(for: room, workspace: workspace)
            XCTAssertNil(oldApproval.localBranchHead)
            XCTAssertTrue(oldApproval.gitDataOnly)
            let newer = try commitAfter(merged)
            try git(["update-ref", carried, newer, merged], in: repository)
            try await rejectRefChangeAtMove(oldApproval, in: workspace)
            try await reject(oldApproval, "The branch preserving the merge changed after review.")
            accepted = try await sender.preview(for: room, workspace: workspace)
            XCTAssertNil(accepted.localBranchHead)
        }
        let outcome = try await sender.deliver(room, workspace: workspace, approved: accepted, push: false,
                                               openPullRequest: false, title: "", body: "") { item in
            moved.urls.append(item)
            try FileManager.default.moveItem(at: item, to: aside)
        }
        XCTAssertEqual(moved.urls, [workspace.gitDirectory])
        if !push {
            XCTAssertEqual(try git(["branch", "--list", room.branch], in: repository), "")
        }
        XCTAssertEqual(try WindowsRecycleFixture.read(kept.appendingPathComponent(name)), WindowsRecycleFixture.payload)
        XCTAssertTrue(fm.fileExists(atPath: kept.appendingPathComponent(".git").path))
        XCTAssertTrue(outcome.retired && outcome.problems.isEmpty)
        XCTAssertEqual(outcome.pushed, push)
        XCTAssertEqual(outcome.at, refusal.at)
        XCTAssertEqual(pulls.opened.count, push ? 1 : 0)
        XCTAssertNil(outcome.recyclePending)
        XCTAssertNil(outcome.worktreeMove)
    }

    @MainActor func testPartialMoveOnRetryPersistsTheNewRestoreInstructionsAfterRestart() async throws {
        try git(["remote", "add", "origin", origin.path], in: repository)
        let (initial, workspace) = try await makeRoom()
        var room = initial
        let long = try WindowsRecycleFixture.makeLongFile(in: workspace.gitDirectory)
        let sender = CommandRoomDelivery(pullRequests: StandInPullRequests())
        room.delivery = try await sender.deliver(room, workspace: workspace, push: true, openPullRequest: true,
                                                 title: "T", body: "", moveAside: legacyChecks(workspace))
        room.status = .finished
        XCTAssertTrue(room.delivery?.problems.last?.contains("路徑太長") == true)
        try WindowsRecycleFixture.remove(long)
        let disk = try LocalStateStore(root: sandbox.appendingPathComponent("state"), protector: BackupTestProtector())
        var saved = SavedState()
        saved.commandRooms.rooms = [room]
        try disk.save(saved)
        let state = ArchiveState(persistence: disk, runner: CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer()))
        state.acceptLoadedState(try disk.load())
        let bin = sandbox.appendingPathComponent("stand-in")
        let hub = CommandRoomHub(archiveStore: state, activity: ActivityState(),
            quotas: AccountQuotas(state: state, reader: CountingQuotaReader()), runner: ScriptedRunner(),
            dataFolder: workspace.gitDirectory.deletingLastPathComponent(), socketFolder: sandbox, toolExecutable: { nil },
            moveAside: { item in
                if item.path == workspace.work.path { try FileManager.default.moveItem(at: item, to: bin); return }
                let marker = item.appendingPathComponent("held")
                try Data("locked".utf8).write(to: marker)
                let release = try WindowsFileFixture.denyDeletion(of: marker)
                defer { release() }
                try SystemTrash().checkForRecycle(item)
            }, notify: { _ in XCTFail("Unexpected delivery notification") })
        let plan = try await hub.deliveryPlan(room.id).get()
        let result = await hub.deliver(room.id, approved: plan, push: false, openPullRequest: false, title: "", body: "")
        guard case .failed = result else { return XCTFail("Expected a partial move") }
        let reopened = try XCTUnwrap(disk.load().commandRooms.rooms.first)
        let outcome = try XCTUnwrap(reopened.delivery)
        XCTAssertTrue(reopened.isRetryingRecycle)
        XCTAssertNil(outcome.worktreeMove)
        XCTAssertEqual(outcome.problems.count, 2)
        XCTAssertFalse(outcome.problems.joined().contains("路徑太長"))
        XCTAssertTrue(outcome.problems.first?.contains(WindowsRecycleFixture.path(workspace.gitDirectory)) == true)
        let restore = try XCTUnwrap(outcome.problems.last)
        XCTAssertTrue(restore.contains("還原") && restore.contains(WindowsRecycleFixture.path(workspace.work)), restore)
        XCTAssertTrue(reopened.entries.contains { $0.body == restore })
        XCTAssertTrue(fm.fileExists(atPath: bin.appendingPathComponent("notes.md").path))
        if case .success = await hub.deliveryPlan(room.id) { XCTFail("Restore is required before this retry.") }
    }

    func testRefusingGitDataDoesNotMoveTheWorktreeOrRepeatThePushOnRetry() async throws {
        try git(["remote", "add", "origin", origin.path], in: repository)
        let (created, workspace) = try await makeRoom()
        var room = created
        let pulls = StandInPullRequests()
        let sender = CommandRoomDelivery(pullRequests: pulls)
        // A short, ordinary WIP tree. Only the second root is beyond the shell's limit.
        let long = try WindowsRecycleFixture.makeLongFile(in: workspace.gitDirectory)
        let before = try Data(contentsOf: workspace.work.appendingPathComponent("notes.md"))
        let outcome = try await sender.deliver(room, workspace: workspace, push: true,
                                               openPullRequest: true, title: "T", body: "b", moveAside: legacyChecks(workspace))
        XCTAssertTrue(outcome.pushed)
        XCTAssertFalse(outcome.retired)
        XCTAssertEqual(outcome.recyclePending, true)
        XCTAssertEqual(pulls.opened.count, 1)
        XCTAssertEqual(try Data(contentsOf: workspace.work.appendingPathComponent("notes.md")), before)
        XCTAssertEqual(try WindowsRecycleFixture.read(long), WindowsRecycleFixture.payload)
        let message = try XCTUnwrap(outcome.problems.last)
        XCTAssertTrue(message.contains("路徑太長"), message)
        XCTAssertTrue(message.contains(WindowsRecycleFixture.path(workspace.gitDirectory)), message)

        // Reopen the room from its saved outcome. The remote can go away: cleanup is local.
        room.delivery = try JSONDecoder().decode(CommandDeliveryOutcome.self, from: JSONEncoder().encode(outcome))
        room.status = .finished
        XCTAssertTrue(room.isRetryingRecycle)
        // Previously saved pushed deliveries lack this field. Neither an old
        // outcome nor a mismatched room may acquire a new local cleanup action.
        var old = outcome
        old.recyclePending = nil
        let oldData = try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: oldData, as: UTF8.self).contains("recyclePending"))
        var stale = room
        stale.delivery = try JSONDecoder().decode(CommandDeliveryOutcome.self, from: oldData)
        XCTAssertFalse(stale.isRetryingRecycle)
        stale = room
        stale.head = nil
        XCTAssertFalse(stale.isRetryingRecycle)
        stale = room
        stale.branch += "-another"
        XCTAssertFalse(stale.isRetryingRecycle)
        try git(["remote", "remove", "origin"], in: repository)
        let approved = try await sender.preview(for: room, workspace: workspace)
        XCTAssertTrue(approved.cleanupOnly)
        XCTAssertFalse(approved.canOpenPullRequest)
        XCTAssertNil(approved.remote)
        let moved = Moved()
        for flags in [(true, false), (false, true)] {
            do {
                _ = try await sender.deliver(room, workspace: workspace, approved: approved, push: flags.0,
                                             openPullRequest: flags.1, title: "again", body: "",
                                             moveAside: { moved.urls.append($0) })
                XCTFail("A cleanup retry must not authorize a remote operation.")
            } catch CommandDeliveryError.planChanged {}
        }
        XCTAssertTrue(moved.urls.isEmpty)
        try WindowsRecycleFixture.remove(long)
        let unexpected = workspace.work.appendingPathComponent("another.txt")
        try Data("extra".utf8).write(to: unexpected)
        do {
            _ = try await sender.deliver(room, workspace: workspace, approved: approved, push: false,
                                         openPullRequest: false, title: "", body: "", moveAside: { moved.urls.append($0) })
            XCTFail("An approval from before the extra file cannot clean up.")
        } catch CommandDeliveryError.planChanged {}
        XCTAssertTrue(moved.urls.isEmpty)
        try fm.removeItem(at: unexpected)
        let next = try await sender.deliver(room, workspace: workspace, approved: approved, push: false,
                                            openPullRequest: false, title: "", body: "", moveAside: { moved.urls.append($0) })
        XCTAssertEqual(moved.urls, [workspace.work, workspace.gitDirectory])
        XCTAssertEqual(next.pullRequestURL, outcome.pullRequestURL)
        XCTAssertEqual(next.at, outcome.at)
        XCTAssertTrue(next.pushed && next.retired)
        XCTAssertNil(next.recyclePending)
        XCTAssertTrue(next.problems.isEmpty)
        XCTAssertEqual(pulls.opened.count, 1)
        XCTAssertEqual(try git(["rev-parse", "refs/heads/\(room.branch)"], in: origin), room.head)

        let other = try git(["rev-parse", "HEAD"], in: repository)
        XCTAssertNotEqual(other, room.head)
        for missing in [true, false] {
            if missing { try git(["branch", "-D", room.branch], in: repository) }
            else { try git(["branch", room.branch, other], in: repository) }
            do {
                _ = try await sender.preview(for: room, workspace: workspace)
                XCTFail("Neither a remote-only commit nor a rewind preserves a local copy.")
            } catch let error as CommandDeliveryError {
                XCTAssertEqual(error, .localCopyUnverified(try XCTUnwrap(room.head)))
            }
            do {
                _ = try await sender.deliver(room, workspace: workspace, approved: approved, push: false,
                                             openPullRequest: false, title: "", body: "", moveAside: { moved.urls.append($0) })
                XCTFail("Recycling must not recreate or replace a local branch.")
            } catch CommandDeliveryError.planChanged {}
            let actual = try git(["branch", "--list", "--format=%(objectname)", room.branch], in: repository)
            XCTAssertEqual(actual, missing ? "" : other)
            XCTAssertEqual(moved.urls.count, 2)
            XCTAssertEqual(try git(["rev-parse", "refs/heads/\(room.branch)"], in: origin), room.head)
        }
    }
    #endif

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
            let delivery = CommandRoomDelivery(worktree: CommandWorktree(git: gate), git: gate, pullRequests: prs)
            let approved = try await delivery.plan(for: room, workspace: workspace)
            gate.arm()
            let operation = Task {
                try await delivery.deliver(room, workspace: workspace, approved: approved, push: true,
                                           openPullRequest: true, title: "Notes", body: "", english: true,
                                           moveAside: { moved.urls.append($0) })
            }
            defer { operation.cancel(); gate.proceed.signal() }
            // The delivery runs several Git commands to get here. On a busy computer a single fetch can take longer
            // than five seconds. `GitProcessRunner` ends one that hangs, so only the time without any counts here.
            while !gate.isWaiting {
                guard gate.idle < .seconds(5) else {
                    XCTFail("never: \(stage), last command: git \(gate.lastCommand)")
                    throw CancellationError()
                }
                try await Task.sleep(for: .milliseconds(10))
            }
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
