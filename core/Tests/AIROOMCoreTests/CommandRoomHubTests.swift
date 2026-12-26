import Foundation
import XCTest
@testable import AIROOMCore

/// The command-room hub on its own, without the App's stores; the full flows are in the
/// App's CommandRoomStoreTests, which run through the same hub.
@MainActor
final class CommandRoomHubTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-hub-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func hub(_ state: ArchiveState, activity: ActivityState? = nil) -> CommandRoomHub {
        CommandRoomHub(archiveStore: state, activity: activity ?? ActivityState(),
                       quotas: AccountQuotas(state: state, reader: CountingQuotaReader()), runner: ScriptedRunner(),
                       dataFolder: root.appendingPathComponent("command-rooms"), socketFolder: root,
                       toolExecutable: { nil }, notify: { _ in })
    }

    func testARoomIsNotCreatedWhileNothingCanBeSavedAndTheReasonIsShown() throws {
        let state = ArchiveState(persistence: try LocalStateStore(root: root, protector: BackupTestProtector()),
                                 runner: CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer()))
        let rooms = hub(state)
        var errorWhenNotified: [CommandRoomIssue?] = []
        rooms.onChange = { errorWhenNotified.append(rooms.lastError) }
        XCTAssertNil(rooms.create(title: "", goal: "g", folder: root.path, commander: .claude, members: [.codex], budgetLimit: 5))
        XCTAssertTrue(rooms.rooms.isEmpty)
        XCTAssertEqual(rooms.lastError, CommandRoomIssue(kind: .storageUnavailable, language: .zhTW))
        XCTAssertEqual(errorWhenNotified, [nil], "told before the change, like @Published")
        rooms.clearError()
        XCTAssertNil(rooms.lastError)
    }

    func testACreatedRoomIsSavedWithADefaultTitleAndNothingRunsUntilStarted() throws {
        let persistence = try LocalStateStore(root: root, protector: BackupTestProtector())
        let state = ArchiveState(persistence: persistence, runner: CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer()))
        state.acceptLoadedState(SavedState())
        let activity = ActivityState()
        let rooms = hub(state, activity: activity)
        let id = try XCTUnwrap(rooms.create(title: "  ", goal: "g", folder: root.path, commander: .claude,
                                            members: [.codex], budgetLimit: 5))
        XCTAssertEqual(rooms.room(id)?.title, "指揮室")
        XCTAssertEqual(try persistence.load().commandRooms.rooms.map(\.id), [id], "saved before it is returned")
        XCTAssertFalse(rooms.isOpen(id))
        XCTAssertFalse(rooms.anyRunning)
        XCTAssertFalse(activity.commandRoomRunning)
        XCTAssertFalse(rooms.canDeliver(id), "nothing to hand back before any work")
    }

    func testFlushingPendingRoomChangesRespectsSuspendedAndIdleStorage() throws {
        let persistence = try LocalStateStore(root: root, protector: BackupTestProtector())
        let state = ArchiveState(persistence: persistence, runner: CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer()))
        state.acceptLoadedState(SavedState())
        let rooms = hub(state)
        let id = try XCTUnwrap(rooms.create(title: "Room", goal: "Review", folder: root.path,
                                            commander: .claude, members: [.codex], budgetLimit: 6))
        let file = root.appendingPathComponent("state.aesgcm")
        let original = try Data(contentsOf: file)
        state.archive.settings.userName = "Only in memory"
        rooms.flushPendingSave()
        XCTAssertEqual(try Data(contentsOf: file), original, "an idle room has nothing to flush")
        rooms.setBudget(id, limit: 10)
        state.storageAvailable = false
        rooms.flushPendingSave()
        XCTAssertEqual(try Data(contentsOf: file), original)
        state.memoryOnly = true
        rooms.flushPendingSave()
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testABranchIsHandedBackOnlyWhileThatIsStillUnfinished() throws {
        let state = ArchiveState(persistence: try LocalStateStore(root: root, protector: BackupTestProtector()),
                                 runner: CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer()))
        var room = CommandRoom(title: "Room", goal: "g", folder: root.path, branch: "command-room/a", commander: .claude, members: [.codex])
        room.head = "abc"
        var saved = SavedState()
        saved.commandRooms.rooms = [room]
        state.acceptLoadedState(saved)
        let rooms = hub(state)
        func canDeliver(_ change: (inout CommandRoom) -> Void) -> Bool {
            state.archive.commandRooms.rooms = [room]
            change(&state.archive.commandRooms.rooms[0])
            return rooms.canDeliver(room.id)
        }
        XCTAssertTrue(canDeliver { _ in })
        XCTAssertTrue(canDeliver { $0.delivery = CommandDeliveryOutcome(branch: room.branch, head: "abc") }, "handed back locally only")
        XCTAssertFalse(canDeliver { $0.delivery = CommandDeliveryOutcome(branch: room.branch, head: "abc", pushed: true) },
                       "already pushed, even though its area was kept")
        XCTAssertFalse(canDeliver { $0.delivery = CommandDeliveryOutcome(branch: room.branch, head: "abc", retired: true) })
        XCTAssertFalse(canDeliver { $0.project = UUID() }, "its folder is the project's now")
        XCTAssertFalse(canDeliver { $0.branch = "" })
        XCTAssertFalse(canDeliver { $0.head = nil })
    }
}
