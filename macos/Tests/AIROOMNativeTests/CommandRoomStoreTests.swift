import Foundation
import SwiftUI
import XCTest
import AIROOMCore
@testable import AIROOMNative

@MainActor
final class CommandRoomStoreTests: XCTestCase {
    private var root: URL!
    /// Outside the temporary folder, where Codex members refuse to work.
    private var cache: URL?
    private var persistence: LocalStateStore!
    private var archive: ArchiveStore!
    private var quotas: AccountQuotaStore!
    private var activity: AgentActivity!
    private var commanders: [Commander] = []
    private var notices: [(title: String, body: String)] = []
    private var protector: WriteControlledProtector!

    private final class WriteControlledProtector: StateProtector {
        private let backing = TestStateProtector()
        var failsWrites = false
        func seal(_ plaintext: Data) throws -> Data {
            if failsWrites { throw CocoaError(.fileWriteOutOfSpace) }
            return try backing.seal(plaintext)
        }
        func open(_ ciphertext: Data) throws -> Data { try backing.open(ciphertext) }
    }

    final class Commander: CommanderSession {
        var onNote: (@Sendable (String) -> Void)?
        var onReply: (@Sendable (String) -> Void)?
        var onExit: (@Sendable (String) -> Void)?
        var sent: [String] = []
        var stopped = false
        // A test can finish the turn after requesting stop to control when it drains.
        var holdTurns = false
        private var heldTurn: CheckedContinuation<AgentTurnOutcome, Never>?
        var hasHeldTurn: Bool { heldTurn != nil }

        func start() async throws {}
        func sendAndAwaitTurn(_ text: String, timeout: TimeInterval) async -> AgentTurnOutcome {
            guard !stopped, !Task.isCancelled else { return .notSent }
            sent.append(text)
            if holdTurns { return await withCheckedContinuation { heldTurn = $0 } }
            return .completed
        }
        func completeHeldTurn(_ outcome: AgentTurnOutcome) {
            let turn = heldTurn
            heldTurn = nil
            turn?.resume(returning: outcome)
        }
        func stop() { stopped = true }
    }

    override func setUp() async throws {
        var folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-crs-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folder = folder.resolvingSymlinksInPath()
        root = folder
        protector = WriteControlledProtector()
        persistence = try LocalStateStore(root: folder.appendingPathComponent("state"), protector: protector)
        archive = ArchiveStore(persistence: persistence, runner: FakeCLIRunner([:]), status: WorkbenchStatus())
        archive.acceptLoadedState(SavedState())
        activity = AgentActivity()
        quotas = AccountQuotaStore(archiveStore: archive, reader: FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        if let cache { try? FileManager.default.removeItem(at: cache) }
    }

    final class NoPullRequests: PullRequestOpening, @unchecked Sendable {
        var isAvailable: Bool { false }
        func open(branch: String, title: String, body: String, repository: String?, in directory: URL) throws -> String { XCTFail("no gh here"); return "" }
    }

    final class Moved: @unchecked Sendable { var urls: [URL] = [] }

    private func makeStore(moved: Moved = Moved(), prepareProject: @escaping (String, String, [MemberID]) -> ProjectFlowDraft? = { _, _, _ in nil },
                           selectProject: @escaping (UUID) -> Void = { _ in },
                           delivery: CommandRoomDelivery? = nil, commander fixture: Commander? = nil)
        -> CommandRoomStore {
        CommandRoomStore(archiveStore: archive, activity: activity, quotas: quotas, runner: FakeCLIRunner([:]),
                         dataFolder: (cache ?? root).appendingPathComponent("support", isDirectory: true),
                         socketFolder: FileManager.default.temporaryDirectory,
                         toolExecutable: { URL(fileURLWithPath: "/usr/bin/true") },
                         makeCommander: { [unowned self] _, _, _, _, _, _ in
                             let commander = fixture ?? Commander()
                             self.commanders.append(commander)
                             return commander
                         },
                         delivery: delivery ?? CommandRoomDelivery(pullRequests: NoPullRequests()),
                         moveAside: { moved.urls.append($0) },
                         prepareProject: prepareProject, selectProject: selectProject,
                         notify: { [weak self] in self?.notices.append(($0, $1)) })
    }

    @discardableResult
    private func git(_ arguments: [String], in directory: URL) throws -> String {
        let result = try GitProcessRunner().run(arguments, in: directory, input: nil)
        XCTAssertTrue(result.succeeded, "git \(arguments) failed: \(result.stderr)")
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A paused room whose branch has one commit the room made, as after a member committed through it.
    private func pausedRoomWithACommit(in repository: URL, members: [MemberID] = [.codex],
                                       withHandBackCard: Bool = false) async throws -> UUID {
        var room = CommandRoom(title: "Readme", goal: "Polish the readme", folder: repository.path, commander: .claude,
                               members: members, status: .paused)
        room.branch = "command-room/20261205-readme"
        if withHandBackCard {
            room.approvals.append(CommandApproval(action: .openPullRequest(branch: room.branch), reason: .remote))
        }
        let workspace = RoomWorkspace(work: RoomWorkspace.workFolder(in: repository, branch: room.branch),
                                      gitDirectory: (cache ?? root).appendingPathComponent("support/\(room.id.uuidString).git", isDirectory: true))
        let worktree = CommandWorktree()
        let start = try await worktree.createWorkspace(workspace, from: repository, branch: room.branch, workerExecutors: [.claude, .codex])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try Data("hello\nworld\n".utf8).write(to: workspace.work.appendingPathComponent("readme.md"))
        let message = CommandCommitMessage.make(summary: "Add world", path: "readme.md", room: room.id, task: UUID(), member: "codex")
        room.head = try await worktree.commit(path: "readme.md", message: message, in: workspace, expectedHead: start)
        archive.state.archive.commandRooms.rooms.append(room)
        return room.id
    }

    private func makeRepository(outsideTemporary: Bool = false) async throws -> URL {
        var parent: URL = root
        if outsideTemporary {
            let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("dev.airoom.native.tests/store-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            cache = folder.resolvingSymlinksInPath()
            parent = cache!
        }
        let folder = parent.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("hello\n".utf8).write(to: folder.appendingPathComponent("readme.md"))
        try await CommandWorktree().ownerRepository.initializeRepository(at: folder, excluding: [])
        return folder
    }

    func testARelaunchMarksRunningWorkInterruptedAndSavesIt() throws {
        var room = CommandRoom(title: "Old", goal: "g", folder: "/nowhere", branch: "command-room/x", commander: .claude,
                               members: [.codex], status: .running)
        room.tasks = [CommandTask(member: .codex, instruction: "work", status: .running),
                      CommandTask(member: .codex, instruction: "done", status: .done)]
        let ended = CommandRoom(title: "Ended", goal: "g", folder: "/nowhere", commander: .claude, members: [], status: .stopped)
        archive.state.archive.commandRooms.rooms = [room, ended]
        makeStore().hub.recoverAfterLaunch()
        let saved = try persistence.load().commandRooms.rooms
        XCTAssertEqual(saved.count, 2, "the recovery is saved")
        guard saved.count == 2 else { return }
        XCTAssertEqual(saved[0].status, .paused)
        XCTAssertEqual(saved[0].tasks.map(\.status), [.interrupted, .done])
        XCTAssertEqual(saved[1].status, .stopped)
    }

    func testStartingARoomBuildsItsWorktreeAndStopAllStopsAndSavesIt() async throws {
        let repository = try await makeRepository()
        let store = makeStore()
        let id = try XCTUnwrap(store.create(title: "Readme", goal: "Polish the readme", folder: repository.path, commander: .claude,
                              members: [.claude], budgetLimit: 10))
        await store.start(id)
        XCTAssertNil(store.lastError)
        let room = try XCTUnwrap(store.room(id))
        XCTAssertEqual(room.status, .running)
        XCTAssertTrue(room.branch.hasPrefix("command-room/"))
        XCTAssertNotNil(room.head)
        XCTAssertTrue(FileManager.default.fileExists(atPath: RoomWorkspace.workFolder(in: repository, branch: room.branch)
            .appendingPathComponent("readme.md").path))
        let commander = try XCTUnwrap(commanders.last)
        for _ in 0..<100 where commander.sent.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(commander.sent.first?.contains("Polish the readme") == true)
        XCTAssertTrue(store.hub.anyRunning)
        XCTAssertTrue(activity.anythingRunning, "a running room counts as work in progress (menu bar, Stop All)")
        store.pause(id)
        XCTAssertTrue(store.hub.anyRunning, "a paused room still has its commander's CLI open")
        XCTAssertTrue(activity.commandRoomRunning, "so Stop All stays available")
        XCTAssertTrue(store.hasWorkToStop(id))

        store.hub.stopAll()
        XCTAssertTrue(commander.stopped)
        XCTAssertFalse(store.hub.anyRunning)
        XCTAssertFalse(activity.commandRoomRunning)
        XCTAssertFalse(store.hasWorkToStop(id), "after Stop there is nothing left to stop")
        XCTAssertEqual(try persistence.load().commandRooms.rooms.first?.status, .paused, "Stop All is saved at once")
    }

    func testUnavailableStorageRefusesACommandRoomBeforeGitOrCLI() async throws {
        let repository = try await makeRepository()
        let store = makeStore()
        let id = try XCTUnwrap(store.create(title: "Readme", goal: "g", folder: repository.path, commander: .claude,
                                            members: [.claude], budgetLimit: 0))
        archive.state.storageAvailable = false
        XCTAssertFalse(archive.storageAvailable)
        XCTAssertNil(store.create(title: "Blocked", goal: "g", folder: repository.path, commander: .claude,
                                  members: [.claude], budgetLimit: 0))
        await store.start(id)
        XCTAssertNotNil(store.lastError)
        XCTAssertEqual(store.rooms.map(\.id), [id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: repository.appendingPathComponent(RoomWorkspace.areaName).path))
        XCTAssertTrue(commanders.isEmpty)
    }

    func testFailedArchiveWriteStopsBeforeCreatingOrStartingACommandRoom() async throws {
        let repository = try await makeRepository()
        let store = makeStore()
        let id = try XCTUnwrap(store.create(title: "Readme", goal: "g", folder: repository.path, commander: .claude,
                                            members: [.claude], budgetLimit: 0))
        protector.failsWrites = true
        XCTAssertNil(store.create(title: "Blocked", goal: "g", folder: repository.path, commander: .claude,
                                  members: [.claude], budgetLimit: 0))
        await store.start(id)
        XCTAssertNotNil(store.lastError)
        XCTAssertEqual(try persistence.load().commandRooms.rooms.map(\.id), [id])
        XCTAssertEqual(store.rooms.map(\.id), [id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: repository.appendingPathComponent(RoomWorkspace.areaName).path))
        XCTAssertTrue(commanders.isEmpty)
    }

    func testBudgetApprovalUsesTheSameStorageCheckpointAsStart() async throws {
        let repository = try await makeRepository(outsideTemporary: true)
        let id = try await pausedRoomWithACommit(in: repository, members: [.claude])
        let approval = CommandApproval(action: .spend(calls: 1), reason: .budgetExhausted)
        archive.state.archive.commandRooms.rooms[0].approvals.append(approval)
        archive.state.archive.commandRooms.rooms[0].budget = CommandBudget(limit: 3, used: 3)
        try archive.saveArchive()
        let store = makeStore()
        let before = try XCTUnwrap(store.room(id))

        for storageAvailable in [false, true] {
            // Only suspend the Core fixture for the first pass. The second fails during the write.
            if !storageAvailable { archive.state.storageAvailable = false }
            XCTAssertEqual(archive.storageAvailable, storageAvailable)
            protector.failsWrites = storageAvailable
            await store.start(id)
            let startupError = try XCTUnwrap(store.lastError)
            store.clearError()

            await store.decide(id, approval: approval.id, approve: true, budgetLimit: 23)
            XCTAssertEqual(store.lastError, startupError)
            XCTAssertFalse(store.isOpen(id))
            XCTAssertTrue(commanders.isEmpty)
            XCTAssertEqual(store.room(id), before)
            XCTAssertEqual(try persistence.load().commandRooms.rooms.first, before)

            // A later save after storage recovers must still keep the original budget.
            if !storageAvailable { archive.acceptLoadedState(archive.archive) }
            XCTAssertTrue(archive.storageAvailable)
            protector.failsWrites = false
            archive.persist()
            XCTAssertEqual(try persistence.load().commandRooms.rooms.first, before)
        }

        await store.decide(id, approval: approval.id, approve: true, budgetLimit: 23)
        defer { store.hub.stopAll() }
        XCTAssertNil(store.lastError)
        XCTAssertEqual(store.room(id)?.budget.limit, 23)
        XCTAssertEqual(store.room(id)?.approvals.first?.decision, .approved)
        XCTAssertEqual(store.room(id)?.status, .running)
        XCTAssertEqual(commanders.count, 1)
        try await auditUntil { self.commanders.first?.sent.count == 1 }

        await store.decide(id, approval: approval.id, approve: true, budgetLimit: 99)
        XCTAssertEqual(store.room(id)?.budget.limit, 23)
        XCTAssertEqual(commanders.count, 1)
        try await auditUntil {
            let saved = try? self.persistence.load().commandRooms.rooms.first
            return saved?.budget.limit == 23 && saved?.approvals.first?.decision == .approved
        }
    }

    func testFailedArchiveWriteStopsConfirmedInitialisationBeforeGitInit() async throws {
        let plain = root.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let store = makeStore()
        let id = try XCTUnwrap(store.create(title: "Plain", goal: "g", folder: plain.path, commander: .claude,
                                            members: [.claude], budgetLimit: 0))
        await store.start(id)
        XCTAssertEqual(store.pendingRepository, id)
        protector.failsWrites = true
        await store.initializeRepository(id)?.value
        XCTAssertNotNil(store.lastError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plain.appendingPathComponent(".git").path))
        XCTAssertTrue(commanders.isEmpty)
    }

    func testAFolderThatIsNotARepositoryWaitsForTheOwner() async throws {
        let plain = root.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let store = makeStore()
        let id = try XCTUnwrap(store.create(title: "", goal: "g", folder: plain.path, commander: .claude, members: [], budgetLimit: 0))
        await store.start(id)
        XCTAssertEqual(store.pendingRepository, id)
        XCTAssertNil(store.lastError)
        XCTAssertEqual(store.room(id)?.status, .paused)
        XCTAssertTrue(commanders.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plain.appendingPathComponent(".git").path), "nothing is initialised before the owner agrees")
        store.cancelRepositoryInitialization()
        XCTAssertNil(store.pendingRepository)
        await store.initializeRepository(id)?.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: plain.appendingPathComponent(".git").path), "a cancelled request initialises nothing")
    }

    func testInitialisingLeavesSensitiveFilesOutOfHistoryThenStarts() async throws {
        let plain = root.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        try Data("notes\n".utf8).write(to: plain.appendingPathComponent("notes.md"))
        try Data("PASSWORD=crimson-otter\n".utf8).write(to: plain.appendingPathComponent(".env"))
        let store = makeStore()
        let id = try XCTUnwrap(store.create(title: "Plain", goal: "g", folder: plain.path, commander: .claude, members: [.claude], budgetLimit: 0))
        await store.start(id)
        let initialization = try XCTUnwrap(store.initializeRepository(id))
        XCTAssertNil(store.pendingRepository, "The button consumes consent synchronously.")
        store.cancelRepositoryInitialization()
        await initialization.value
        XCTAssertNil(store.lastError, store.lastError ?? "")
        XCTAssertEqual(store.room(id)?.status, .running)
        XCTAssertEqual(commanders.count, 1)
        let tracked = try GitProcessRunner().run(["ls-files"], in: plain, input: nil).output
        XCTAssertEqual(tracked.split(separator: "\n").map(String.init), ["notes.md"], "the secret never entered history")
        XCTAssertEqual(try GitProcessRunner().run(["status", "--porcelain"], in: plain, input: nil).output, "",
                       "the owner's files show no change: the secret is excluded, not added to .gitignore")
        store.hub.stopAll()
    }

    func testHandingTheBranchBackPushesEndsTheRoomAndRetiresTheWorktree() async throws {
        let repository = try await makeRepository(outsideTemporary: true)
        let origin = root.appendingPathComponent("origin.git", isDirectory: true)
        try git(["init", "--quiet", "--bare", origin.path], in: root)
        try git(["remote", "add", "origin", origin.path], in: repository)
        let moved = Moved()
        let store = makeStore(moved: moved)
        let id = try await pausedRoomWithACommit(in: repository)
        XCTAssertTrue(store.canDeliver(id))

        let plan = try await store.deliveryPlan(id).get()
        XCTAssertEqual(plan.commits.map(\.subject), ["Add world"])
        XCTAssertFalse(plan.canOpenPullRequest, "origin is not on GitHub")
        let done = await store.deliver(id, approved: plan, push: true, openPullRequest: true, title: "Readme", body: "body")
        XCTAssertEqual(done, .delivered)
        XCTAssertNil(store.lastError)

        let room = try XCTUnwrap(store.room(id))
        XCTAssertEqual(room.status, .finished)
        XCTAssertEqual(room.delivery?.pushed, true)
        XCTAssertEqual(room.delivery?.retired, true)
        XCTAssertNil(room.delivery?.pullRequestURL, "no pull request without gh and GitHub")
        XCTAssertEqual(notices.map(\.title), ["分支已交回"])
        XCTAssertEqual(notices.map(\.body), [room.branch])
        XCTAssertEqual(try git(["rev-parse", room.branch], in: origin), plan.head, "origin has the branch")
        XCTAssertEqual(try git(["rev-parse", "--abbrev-ref", "HEAD"], in: repository), "main", "the owner's checkout did not move")
        XCTAssertTrue(moved.urls.contains(RoomWorkspace.workFolder(in: repository, branch: room.branch)), "the WIP area went aside")
        XCTAssertFalse(store.hub.anyRunning)
        XCTAssertFalse(activity.commandRoomRunning)
        XCTAssertFalse(store.canDeliver(id), "a finished delivery is not repeated")
        XCTAssertFalse(store.canUpgrade(id), "the WIP area is gone")
        XCTAssertEqual(try persistence.load().commandRooms.rooms.first?.delivery?.pushed, true, "the outcome is saved at once")
    }

    func testPreviewLeavesAWorkingRoomRunningAndReconfirmsChangedFilesAndRemote() async throws {
        let repository = try await makeRepository(outsideTemporary: true)
        let original = root.appendingPathComponent("original.git")
        let changed = root.appendingPathComponent("changed.git")
        for remote in [original, changed] {
            try git(["init", "--quiet", "--bare", remote.path], in: root)
        }
        try git(["remote", "add", "origin", original.path], in: repository)
        let moved = Moved()
        let store = makeStore(moved: moved)
        let id = try await pausedRoomWithACommit(in: repository, withHandBackCard: true)
        let idle = try await store.deliveryPlan(id).get()
        XCTAssertFalse(store.isOpen(id), "previewing a closed room creates no engine")
        await store.start(id)
        let running = try XCTUnwrap(commanders.last)
        let approved = try await store.deliveryPlan(id).get()
        XCTAssertEqual(idle, approved)
        XCTAssertEqual(store.room(id)?.status, .running)
        XCTAssertFalse(running.stopped)
        // Leaving a preview does not stop the room, even if the user later opens another one.
        store.send(id, "Fixture instruction")
        XCTAssertTrue(store.room(id)?.entries.contains { $0.body == "Fixture instruction" } == true)
        let workspace = RoomWorkspace.workFolder(in: repository, branch: approved.branch)
        try Data("local uncommitted draft".utf8).write(to: workspace.appendingPathComponent("draft.md"))
        try git(["remote", "set-url", "origin", changed.path], in: repository)
        let stale = await store.deliver(id, approved: approved, push: true, openPullRequest: false, title: "Edited", body: "Edited text")
        guard case .previewChanged(let refreshed) = stale else { return XCTFail("Expected the new preview, got \(stale)") }
        XCTAssertEqual(refreshed.pushDestinations, [changed.path])
        XCTAssertEqual(refreshed.uncommitted, ["draft.md"])
        XCTAssertFalse(refreshed.branchExists)
        XCTAssertTrue(running.stopped)
        XCTAssertEqual(store.room(id)?.status, .paused)
        XCTAssertNil(store.room(id)?.delivery)
        XCTAssertEqual(store.room(id)?.pendingApprovals.count, 1)
        XCTAssertEqual(try git(["branch", "--list", approved.branch], in: repository), "")
        XCTAssertEqual(try git(["ls-remote", "--heads", original.path], in: repository), "")
        XCTAssertEqual(try git(["ls-remote", "--heads", changed.path], in: repository), "")
        XCTAssertTrue(moved.urls.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: workspace.path))
    }

    func testFailedLocalHandBackLeavesItsApprovalPendingForRetry() async throws {
        let repository = try await makeRepository(outsideTemporary: true)
        let store = makeStore()
        let id = try await pausedRoomWithACommit(in: repository, withHandBackCard: true)
        let room = try XCTUnwrap(store.room(id))
        let card = try XCTUnwrap(room.pendingApprovals.first)
        let ownerHead = try git(["rev-parse", "HEAD"], in: repository)
        try git(["branch", room.branch], in: repository)
        let blocked = try await store.deliveryPlan(id).get()
        XCTAssertEqual(blocked.localBranchHead, ownerHead)

        let failed = await store.deliver(id, approved: blocked, push: false, openPullRequest: false, title: "Readme", body: "")
        guard case .failed = failed else { return XCTFail("Expected the same-name branch to block delivery") }
        XCTAssertEqual(try git(["rev-parse", room.branch], in: repository), ownerHead)
        XCTAssertNil(store.room(id)?.delivery)
        XCTAssertEqual(store.room(id)?.pendingApprovals.map(\.id), [card.id])
        XCTAssertEqual(try persistence.load().commandRooms.rooms.first?.pendingApprovals.map(\.id), [card.id])
        XCTAssertTrue(store.canDeliver(id))
    }

    func testAFailedPushKeepsDeliveryAvailableForRetry() async throws {
        let repository = try await makeRepository(outsideTemporary: true)
        try git(["remote", "add", "origin", root.appendingPathComponent("missing.git").path], in: repository)
        let moved = Moved()
        let store = makeStore(moved: moved)
        let id = try await pausedRoomWithACommit(in: repository, withHandBackCard: true)
        let first = try await store.deliveryPlan(id).get()
        let handedBack = await store.deliver(id, approved: first, push: true, openPullRequest: false, title: "Readme", body: "")
        XCTAssertEqual(handedBack, .delivered, "Local hand-back succeeded.")
        XCTAssertEqual(store.room(id)?.delivery?.pushed, false)
        XCTAssertEqual(store.room(id)?.delivery?.retired, false)
        XCTAssertEqual(store.room(id)?.approvals.first?.decision, .approved)
        XCTAssertEqual(try persistence.load().commandRooms.rooms.first?.approvals.first?.decision, .approved)
        XCTAssertTrue(store.canDeliver(id))
        XCTAssertTrue(moved.urls.isEmpty)

        let origin = root.appendingPathComponent("origin.git", isDirectory: true)
        try git(["init", "--quiet", "--bare", origin.path], in: root)
        try git(["remote", "set-url", "origin", origin.path], in: repository)
        let retry = try await store.deliveryPlan(id).get()
        let done = await store.deliver(id, approved: retry, push: true, openPullRequest: false, title: "Readme", body: "")
        XCTAssertEqual(done, .delivered)
        XCTAssertEqual(store.room(id)?.delivery?.pushed, true)
        XCTAssertEqual(try git(["rev-parse", retry.branch], in: origin), first.head)
    }

    func testReplacingTheArchiveDiscardsOldCommandRoomEngines() async throws {
        let store = makeStore()
        let repository = try await makeRepository()
        let id = try XCTUnwrap(store.create(title: "Notes", goal: "Original", folder: repository.path, commander: .claude,
                              members: [.claude], budgetLimit: 0))
        var restored = archive.archive
        restored.commandRooms.rooms[0].goal = "Restored"
        await store.start(id)
        store.stop(id)
        store.send(id, "Only in the current room")
        archive.state.archive = restored
        store.hub.reloadAfterRestore()
        store.send(id, "After restore")
        XCTAssertEqual(store.room(id)?.goal, "Restored")
        XCTAssertEqual(store.room(id)?.entries.map(\.body), ["After restore"])
    }

    func testWorkStillRunningCannotWriteOverARestoredRoom() async throws {
        let commander = Commander()
        commander.holdTurns = true
        let store = makeStore(commander: commander)
        let repository = try await makeRepository()
        let id = try XCTUnwrap(store.create(title: "Notes", goal: "Original", folder: repository.path, commander: .claude,
                              members: [.claude], budgetLimit: 0))
        var restored = archive.archive
        restored.commandRooms.rooms[0].goal = "Restored"
        await store.start(id)
        try await auditUntil { commander.hasHeldTurn }
        archive.state.archive = restored
        store.hub.reloadAfterRestore()
        XCTAssertTrue(commander.stopped)
        let room = try XCTUnwrap(store.room(id))
        XCTAssertEqual(room.goal, "Restored")
        commander.completeHeldTurn(.completionUnconfirmed)
        try await Task.sleep(for: .milliseconds(50)) // The old engine winds down.
        XCTAssertEqual(store.room(id), room)
    }

    func testUpgradingMakesAProjectOnTheWorktreeAndEndsTheRoom() async throws {
        let repository = try await makeRepository(outsideTemporary: true)
        var selected: UUID?
        let store = makeStore(prepareProject: projectDraft, selectProject: { selected = $0 })
        let id = try await pausedRoomWithACommit(in: repository)
        let plan = try await store.deliveryPlan(id).get()
        await store.start(id)
        let commander = try XCTUnwrap(commanders.last)
        XCTAssertTrue(store.canUpgrade(id))
        await store.upgradeToProject(id)
        let room = try XCTUnwrap(store.room(id))
        let saved = try persistence.load()
        let project = try XCTUnwrap(saved.projectFlows.first)
        XCTAssertTrue(commander.stopped)
        XCTAssertEqual(project.folder, RoomWorkspace.workFolder(in: repository, branch: room.branch).path)
        XCTAssertEqual(Set(project.members), [.claude, .codex], "the commander and the room's members")
        XCTAssertEqual(room.project, project.id)
        XCTAssertEqual(saved.commandRooms.rooms.first?.project, selected)
        XCTAssertEqual(saved.commandRooms.rooms.first?.status, .stopped)
        XCTAssertEqual(saved.rooms.first(where: { $0.id == project.roomID })?.projectID, project.id)
        XCTAssertEqual(room.status, .stopped)
        XCTAssertFalse(store.hub.anyRunning)
        XCTAssertFalse(store.canDeliver(id), "the WIP area is the project's folder now")
        XCTAssertFalse(store.canUpgrade(id))
        let refused = await store.deliver(id, approved: plan, push: false, openPullRequest: false, title: "x", body: "")
        guard case .failed = refused else { return XCTFail("The project's worktree cannot be delivered.") }
        XCTAssertNil(store.room(id)?.delivery)
        store.send(id, "A note after it became a project")
        XCTAssertEqual(store.room(id)?.project, project.id, "the room's earlier engine is gone and cannot undo the link")
    }

    func testStopAllCancelsAnUpgradeBeforeSavingIt() async throws {
        try await assertUpgradeCanBeStopped { store, _ in store.hub.stopAll() }
    }

    func testRoomStopCancelsAnUpgradeBeforeSavingIt() async throws {
        try await assertUpgradeCanBeStopped { store, id in store.stop(id) }
    }

    private func assertUpgradeCanBeStopped(_ stop: (CommandRoomStore, UUID) -> Void) async throws {
        let repository = try await makeRepository(outsideTemporary: true)
        let commander = Commander()
        commander.holdTurns = true
        var selected: UUID?
        let store = makeStore(prepareProject: projectDraft, selectProject: { selected = $0 }, commander: commander)
        let id = try await pausedRoomWithACommit(in: repository)
        let original = try XCTUnwrap(store.room(id))
        defer { commander.completeHeldTurn(.completionUnconfirmed); store.hub.stopAll() }
        await store.start(id)
        try await auditUntil { commander.hasHeldTurn }

        let upgrading = Task { await store.upgradeToProject(id) }
        try await auditUntil { commander.stopped }
        XCTAssertTrue(store.hub.anyRunning)
        XCTAssertTrue(store.hasWorkToStop(id))
        XCTAssertFalse(store.canUpgrade(id))
        stop(store, id)
        commander.completeHeldTurn(.completionUnconfirmed)
        await upgrading.value

        XCTAssertNil(selected)
        XCTAssertNil(store.room(id)?.project)
        XCTAssertEqual(store.room(id)?.status, .paused)
        XCTAssertEqual(store.room(id)?.head, original.head)
        let saved = try persistence.load()
        XCTAssertTrue(saved.projectFlows.isEmpty)
        XCTAssertEqual(saved.commandRooms.rooms.first?.status, .paused)
        XCTAssertFalse(store.hub.anyRunning)
        XCTAssertTrue(store.canUpgrade(id))

        await store.upgradeToProject(id)
        XCTAssertNotNil(selected)
        XCTAssertEqual(store.room(id)?.project, selected)
        XCTAssertEqual(try persistence.load().projectFlows.map(\.id), [try XCTUnwrap(selected)])
    }

    func testAWriteFailureLeavesTheProjectAndItsLinkUnpublished() async throws {
        let repository = try await makeRepository(outsideTemporary: true)
        let store = makeStore(prepareProject: projectDraft, selectProject: { _ in XCTFail("No saved project to select") })
        let id = try await pausedRoomWithACommit(in: repository)
        let oldRooms = archive.archive.rooms
        protector.failsWrites = true
        await store.upgradeToProject(id)
        XCTAssertNotNil(store.lastError)
        XCTAssertNil(store.room(id)?.project)
        XCTAssertEqual(store.room(id)?.status, .paused)
        XCTAssertTrue(archive.archive.projectFlows.isEmpty)
        XCTAssertEqual(archive.archive.rooms, oldRooms)
        let saved = try persistence.load()
        XCTAssertTrue(saved.projectFlows.isEmpty)
        XCTAssertNil(saved.commandRooms.rooms.first?.project)
    }

    private func projectDraft(_ title: String, _ folder: String, _ members: [MemberID]) -> ProjectFlowDraft? {
        var flow = ProjectFlow(title: title, folder: folder, members: members, reviewLevel: .standard)
        let room = TeamRoom(title: title, participants: members, projectID: flow.id, readFolder: folder)
        flow.roomID = room.id
        return ProjectFlowDraft(flow: flow, room: room)
    }

    func testARoomOfOneMemberCannotBecomeAProject() async throws {
        let repository = try await makeRepository(outsideTemporary: true)
        let store = makeStore(prepareProject: { _, _, _ in XCTFail("no project for one member"); return nil })
        let id = try await pausedRoomWithACommit(in: repository, members: [.claude])
        XCTAssertEqual(store.hub.projectMembers(id), [.claude], "the commander working alone")
        XCTAssertFalse(store.canUpgrade(id), "a project needs two members")
        await store.upgradeToProject(id)
        XCTAssertNil(store.room(id)?.project)
    }

    func testARoomWhoseWorktreePointsElsewhereIsNotMadeAProject() async throws {
        let repository = try await makeRepository(outsideTemporary: true)
        let store = makeStore(prepareProject: projectDraft, selectProject: { _ in XCTFail("No project was made") })
        let id = try await pausedRoomWithACommit(in: repository)
        let branch = try XCTUnwrap(store.room(id)?.branch)
        let link = RoomWorkspace.workFolder(in: repository, branch: branch).appendingPathComponent(".git")
        try Data("gitdir: \(repository.path)/.git\n".utf8).write(to: link)
        await store.upgradeToProject(id)
        XCTAssertNotNil(store.lastError)
        XCTAssertNil(store.room(id)?.project)
        XCTAssertTrue(archive.archive.projectFlows.isEmpty)
    }

    func testAnUpgradeTheProjectsRefuseLeavesTheRoomAsItWas() async throws {
        let repository = try await makeRepository(outsideTemporary: true)
        let store = makeStore()
        let id = try await pausedRoomWithACommit(in: repository)
        await store.upgradeToProject(id)
        XCTAssertNotNil(store.lastError)
        XCTAssertNil(store.room(id)?.project)
        XCTAssertEqual(store.room(id)?.status, .paused)
    }

    func testCodexWorkersAreRefusedAProjectInATemporaryFolder() async throws {
        let repository = try await makeRepository() // under the temporary folder, which Codex's sandbox may write
        let store = makeStore()
        let id = try XCTUnwrap(store.create(title: "Temp", goal: "g", folder: repository.path, commander: .claude, members: [.codex], budgetLimit: 0))
        await store.start(id)
        XCTAssertTrue(store.lastError?.contains("Codex") == true, store.lastError ?? "nil")
        XCTAssertEqual(store.room(id)?.branch, "")
        XCTAssertTrue(commanders.isEmpty)
    }

    func testAMemberOutOfQuotaHoldsEveryoneOnTheSameAccount() throws {
        var state = archive.archive
        var second = try XCTUnwrap(state.members.first { $0.agent == .claude })
        second.agent = MemberID(rawValue: "m-second")
        second.name = "Second"
        state.members.append(second)
        archive.state.archive = state
        let store = makeStore()
        XCTAssertNil(store.quotaWaits.refreshAvailability(.claude))
        let reset = Int(Date().addingTimeInterval(3_600).timeIntervalSince1970)
        store.quotaWaits.record(.claude, executor: .claude, message: "You've hit your usage limit|\(reset)")
        XCTAssertNotNil(store.quotaWaits.refreshAvailability(.claude))
        XCTAssertNotNil(store.quotaWaits.refreshAvailability(second.agent), "members on one program share its account")
        XCTAssertNil(store.quotaWaits.refreshAvailability(.codex))
        XCTAssertEqual(try persistence.load().commandQuotaWaits.map(\.agent), [.claude], "the wait survives a relaunch")
        XCTAssertNotNil(makeStore().quotaWaits.refreshAvailability(.claude))
    }

    func testChangingExecutorsDoesNotTransferTheQuotaWait() throws {
        var second = try XCTUnwrap(archive.archive.members.first { $0.agent == .claude })
        second.agent = MemberID(rawValue: "m-quota-second")
        archive.state.archive.members.append(second)
        let reset = Date().addingTimeInterval(3_600)
        let legacy = FlowQuotaWait(agent: .claude, stage: "Old wait", resetAt: reset, message: "Usage limit")
        archive.state.archive.commandQuotaWaits = [try JSONDecoder().decode(FlowQuotaWait.self, from: JSONEncoder().encode(legacy))]
        XCTAssertNil(archive.archive.commandQuotaWaits.first?.executor)
        let store = makeStore()
        XCTAssertNotNil(store.quotaWaits.refreshAvailability(second.agent))

        store.quotaWaits.record(.claude, executor: .claude, message: "You've hit your usage limit|\(Int(reset.timeIntervalSince1970))")
        archive.state.archive.setExecutor(.codex, for: .claude)
        XCTAssertNotNil(store.quotaWaits.refreshAvailability(second.agent))
        XCTAssertNil(store.quotaWaits.refreshAvailability(.codex))
        XCTAssertNil(store.quotaWaits.refreshAvailability(.claude))
        XCTAssertEqual(try persistence.load().commandQuotaWaits.map(\.executor), [.claude])
    }

    func testCommanderQuotaFailureStaysWithItsOriginalExecutorAfterMemberSwitches() async throws {
        let repository = try await makeRepository(outsideTemporary: true)
        var peer = try XCTUnwrap(archive.archive.members.first { $0.agent == .claude })
        peer.agent = MemberID(rawValue: "m-quota-peer")
        archive.state.archive.members.append(peer)
        let commander = Commander()
        commander.holdTurns = true
        let store = makeStore(commander: commander)
        let id = try await pausedRoomWithACommit(in: repository)
        defer { commander.completeHeldTurn(.completionUnconfirmed); store.hub.stopAll() }
        await store.start(id)
        try await auditUntil { commander.hasHeldTurn }

        archive.state.archive.setExecutor(.codex, for: .claude)
        let reset = Int(Date().addingTimeInterval(3_600).timeIntervalSince1970)
        commander.completeHeldTurn(.failed("You've hit your usage limit|\(reset)"))
        try await auditUntil { !self.archive.archive.commandQuotaWaits.isEmpty }

        XCTAssertEqual(try persistence.load().commandQuotaWaits.map(\.executor), [.claude])
        XCTAssertNotNil(store.quotaWaits.unavailable(peer.agent))
        XCTAssertNil(store.quotaWaits.unavailable(.codex))
        XCTAssertNil(store.quotaWaits.unavailable(.claude))
    }

    func testReadingQuotaDoesNotClearOrSaveARecoveredWait() throws {
        let wait = FlowQuotaWait(agent: .claude, stage: "Command room", resetAt: Date().addingTimeInterval(-60),
                                 message: "Usage limit", executor: .claude)
        archive.state.archive.commandQuotaWaits = [wait]
        try archive.saveArchive()
        let quotaWaits = makeStore().quotaWaits

        XCTAssertNil(quotaWaits.unavailable(.claude))
        XCTAssertEqual(archive.archive.commandQuotaWaits, [wait])
        XCTAssertEqual(try persistence.load().commandQuotaWaits, [wait])

        XCTAssertNil(quotaWaits.refreshAvailability(.claude))
        XCTAssertTrue(archive.archive.commandQuotaWaits.isEmpty)
        XCTAssertTrue(try persistence.load().commandQuotaWaits.isEmpty)
    }

    func testStopAllCancelsDeliveryBeforeCreatingABranch() async throws {
        try await assertDeliveryStopsBeforeCreatingABranch { store, _ in store.hub.stopAll() }
    }

    func testRoomStopCancelsDeliveryBeforeCreatingABranch() async throws {
        try await assertDeliveryStopsBeforeCreatingABranch { store, id in store.stop(id) }
    }

    func testDeliverySheetOnlyBindsEscapeWhenIdle() throws {
        let idle = try XCTUnwrap(CommandRoomDeliverySheet.cancelShortcut(working: false))
        XCTAssertEqual(idle.key, .escape)
        XCTAssertTrue(idle.modifiers.isEmpty)
        XCTAssertNil(CommandRoomDeliverySheet.cancelShortcut(working: true))
    }

    private func assertDeliveryStopsBeforeCreatingABranch(_ stop: (CommandRoomStore, UUID) -> Void) async throws {
        let repository = try await makeRepository(outsideTemporary: true)
        let origin = root.appendingPathComponent("audit-origin.git", isDirectory: true)
        try git(["init", "--quiet", "--bare", origin.path], in: root)
        try git(["remote", "add", "origin", origin.path], in: repository)
        let gate = AuditDeliveryGit()
        let store = makeStore(delivery: CommandRoomDelivery(git: gate, pullRequests: NoPullRequests()))
        let id = try await pausedRoomWithACommit(in: repository)
        let plan = try await store.deliveryPlan(id).get()
        gate.arm()
        let delivery = Task { await store.deliver(id, approved: plan, push: true, openPullRequest: false, title: "", body: "") }
        defer { gate.proceed.signal() }
        try await auditUntil { gate.isWaiting }
        XCTAssertTrue(store.hub.anyRunning)
        let absent = try GitProcessRunner().run(["show-ref", "--verify", "--quiet", "refs/heads/" + plan.branch],
                                                in: origin, input: nil)
        XCTAssertFalse(absent.succeeded)
        stop(store, id)
        gate.proceed.signal()
        let outcome = await delivery.value
        guard case .failed(let issue) = outcome else { return XCTFail("Delivery should stop before creating a branch") }
        XCTAssertEqual(issue.kind, .deliveryStopped)
        let message = issue.displayText
        XCTAssertTrue(message.contains("中止") || message.contains("stopped"))
        XCTAssertEqual(store.lastError, message)
        XCTAssertEqual(try git(["branch", "--list", plan.branch], in: repository), "")
        XCTAssertEqual(try git(["ls-remote", "--heads", origin.path], in: repository), "")
        XCTAssertNil(store.room(id)?.delivery)
        XCTAssertTrue(store.canDeliver(id))
    }

    private func auditUntil(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Audit stage not reached")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private final class AuditDeliveryGit: GitRunning, @unchecked Sendable {
        let proceed = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var armed = false
        private var waiting = false
        private let git = GitProcessRunner()
        var isWaiting: Bool { lock.withLock { waiting } }
        func arm() { lock.withLock { armed = true } }

        func run(_ arguments: [String], in directory: URL, input: Data?, environment: [String: String]) throws -> GitResult {
            let shouldWait = lock.withLock {
                guard armed, !waiting, arguments.contains("log") else { return false }
                waiting = true
                return true
            }
            if shouldWait { _ = proceed.wait(timeout: .now() + 5) }
            return try git.run(arguments, in: directory, input: input, environment: environment)
        }
    }
}
