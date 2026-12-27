import Foundation
import XCTest
@testable import AIROOMCore

@MainActor
final class CommandLockPublicationTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("locks-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    func testOnlyChangesToTheLockTablePublishAndBatchesAreAtomic() async throws {
        let services = CommandRoomServices(runner: ScriptedRunner(), dataFolder: root, socketFolder: root,
                                           toolExecutable: { nil }, settings: { NativeSettings() },
                                           executor: { _ in .claude }, memberName: { $0.rawValue })
        let workspace = RoomWorkspace(work: root, gitDirectory: root.appendingPathComponent("git"))
        var events = 0
        let locks = CommandRoomCommits(services: services) { _ in events += 1 }
        let a = UUID(), b = UUID()
        XCTAssertNil(locks.claimFiles(["pending"], for: a))
        locks.prepareFileLocks(in: workspace, pendingApprovals: [])
        XCTAssertEqual(events, 0)
        XCTAssertEqual(locks.claimFiles(["a", "b", "c"], for: a), .granted(["a", "b", "c"]))
        XCTAssertEqual(events, 1)
        XCTAssertEqual(locks.claimFiles(["./A"], for: a), .granted(["a"]))
        XCTAssertEqual(locks.claimFiles(["a", "extra"], for: b), .busy(["a": a]))
        XCTAssertEqual(locks.claimFiles(["../outside"], for: b), .invalid(["../outside"]))
        locks.releaseFile("a", for: b)
        locks.releaseFiles(for: b)
        XCTAssertTrue(locks.heldFiles(of: b).isEmpty)
        XCTAssertEqual(events, 1)
        locks.releaseAfterRun(a, keeping: ["a"])
        XCTAssertEqual(locks.heldFiles(of: a), ["a"])
        XCTAssertEqual(events, 2)
        locks.releaseAfterRun(a, keeping: ["a"])
        XCTAssertEqual(events, 2)
        locks.releaseFile("a", for: a)
        locks.releaseFile("a", for: a)
        XCTAssertEqual(events, 3)
        let approvals = ["b", "c"].map {
            CommandApproval(action: .commit(path: $0, change: .deleted, removedFraction: 1), reason: .deletesFile,
                            taskID: b, snapshot: CommandApprovalSnapshot(before: "old", after: ""))
        }
        locks.prepareFileLocks(in: workspace, pendingApprovals: approvals)
        locks.prepareFileLocks(in: workspace, pendingApprovals: approvals)
        XCTAssertEqual(locks.heldFiles(of: b), ["b", "c"])
        XCTAssertEqual(events, 4)
        locks.releaseFiles(for: b)
        XCTAssertEqual(events, 5)
        _ = locks.claimFiles(["one", "two"], for: a)
        locks.clearFileLocks()
        locks.clearFileLocks()
        XCTAssertEqual(events, 7)
        XCTAssertEqual(locks.heldFiles(of: a), [])
    }

    func testClaimIsVisibleInTheCallbackWithoutEditingTheSavedRoom() async throws {
        let task = CommandTask(member: .codex, instruction: "edit", status: .running)
        let room = CommandRoom(title: "Test", goal: "Check", folder: root.path, branch: "command-room/test",
                               commander: .claude, members: [.codex], status: .running, tasks: [task])
        let runner = ScriptedRunner()
        let services = CommandRoomServices(runner: runner, dataFolder: root, socketFolder: root,
                                           toolExecutable: { nil }, settings: { NativeSettings() },
                                           executor: { _ in .claude }, memberName: { $0.rawValue })
        let engine = CommandRoomEngine(room: room, services: services)
        // Resume establishes the lock table before looking for a commander executable.
        // Stop there: the pre-existing task alone supplies the worker call below.
        do { try await engine.start(); XCTFail("No commander tool in this fixture") }
        catch CommandRoomError.toolsMissing {}
        var snapshots: [[String]] = []
        engine.onChange = { [weak engine] saved in
            XCTAssertEqual(saved, room)
            snapshots.append(engine?.heldFiles(of: task.id) ?? [])
        }
        let first = await engine.handle(.worker(room: room.id, task: task.id), .claimFiles(paths: ["notes.md"]))
        XCTAssertFalse(first.isError)
        XCTAssertEqual(snapshots, [["notes.md"]])
        _ = await engine.handle(.worker(room: room.id, task: task.id), .claimFiles(paths: ["./NOTES.md"]))
        _ = await engine.handle(.worker(room: room.id, task: task.id), .claimFiles(paths: ["../outside"]))
        XCTAssertEqual(snapshots, [["notes.md"]])
        XCTAssertEqual(engine.room, room)
    }

    func testManagedClaimDoesNotTouchTheArchiveOrQueueASave() async throws {
        let task = CommandTask(member: .codex, instruction: "edit", status: .running)
        let room = CommandRoom(title: "Saved", goal: "Check", folder: root.path, branch: "command-room/test",
                               commander: .claude, members: [.codex], status: .running, tasks: [task])
        let runner = ScriptedRunner()
        let disk = try LocalStateStore(root: root.appendingPathComponent("state"), protector: BackupTestProtector())
        let state = ArchiveState(persistence: disk, runner: FakeCLIRunner([:]))
        var saved = SavedState()
        saved.commandRooms.rooms = [room]
        state.acceptLoadedState(saved)
        let records = CommandRoomRecords(state: state)
        let quotas = AccountQuotas(state: state, reader: CountingQuotaReader())
        let engines = CommandRoomEngines(records: records,
            quotaWaits: CommandQuotaWaits(state: state, quotas: quotas, notify: { _ in }), runner: runner,
            worktree: CommandWorktree(), dataFolder: root, socketFolder: root, toolExecutable: { nil },
            makeCommander: { _, _, _, _, _, _ in throw CommandRoomError.toolsMissing }, notify: { _ in })
        let engine = try XCTUnwrap(engines.open(room.id))
        do { try await engine.start(); XCTFail("No commander tool in this fixture") }
        catch CommandRoomError.toolsMissing {}
        records.saveNow()
        state.archive.commandRooms.rooms[0].title = "Unsaved marker"
        var archiveUpdates = 0, fileUpdates = 0, roomUpdates = 0
        let subscription = state.observeWillChange { archiveUpdates += 1 }
        defer { subscription.cancel() }
        engines.onRoomChange = { roomUpdates += 1 }
        engines.onLocksChange = { fileUpdates += 1 }
        let reply = await engine.handle(.worker(room: room.id, task: task.id), .claimFiles(paths: ["notes.md"]))
        XCTAssertFalse(reply.isError)
        XCTAssertEqual(fileUpdates, 1)
        XCTAssertEqual(roomUpdates, 0)
        XCTAssertEqual(archiveUpdates, 0)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(records.room(room.id)?.title, "Unsaved marker")
        XCTAssertEqual(try disk.load().commandRooms.rooms.first?.title, "Saved")
        engines.close(room.id)
        _ = await engine.handle(.worker(room: room.id, task: task.id), .claimFiles(paths: ["other.md"]))
        XCTAssertEqual(fileUpdates, 1)
        XCTAssertEqual(archiveUpdates, 0)
    }

    func testHubPublishesRestoredClaimsBeforeLaunchingTheCommander() async throws {
        let task = CommandTask(member: .codex, instruction: "edit")
        let card = CommandApproval(action: .commit(path: "notes.md", change: .deleted, removedFraction: 1),
                                   reason: .deletesFile, taskID: task.id,
                                   snapshot: CommandApprovalSnapshot(before: "old", after: ""))
        let room = CommandRoom(title: "Saved", goal: "Check", folder: root.path, branch: "command-room/test",
                               commander: .claude, members: [.codex], status: .paused, tasks: [task], approvals: [card])
        let runner = ScriptedRunner()
        let disk = try LocalStateStore(root: root.appendingPathComponent("state"), protector: BackupTestProtector())
        let state = ArchiveState(persistence: disk, runner: FakeCLIRunner([:]))
        var saved = SavedState()
        saved.commandRooms.rooms = [room]
        state.acceptLoadedState(saved)
        var published = 0, beforeTools: Int?
        let hub = CommandRoomHub(archiveStore: state, activity: ActivityState(),
            quotas: AccountQuotas(state: state, reader: CountingQuotaReader()), runner: runner, dataFolder: root,
            socketFolder: root, toolExecutable: { beforeTools = published; return nil }, notify: { _ in })
        hub.onChange = { [weak hub] in
            if hub?.heldFiles(room.id, task: task.id) == ["notes.md"] { published += 1 }
        }
        await hub.start(room.id)
        XCTAssertEqual(beforeTools, 1)
    }
}
