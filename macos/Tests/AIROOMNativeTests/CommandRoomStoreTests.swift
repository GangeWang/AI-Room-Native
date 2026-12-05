import Foundation
import XCTest
import AIROOMCore
@testable import AIROOMNative

@MainActor
final class CommandRoomStoreTests: XCTestCase {
    private var root: URL!
    private var persistence: LocalStateStore!
    private var archive: ArchiveStore!
    private var quotas: AccountQuotaStore!
    private var commanders: [Commander] = []

    final class Commander: CommanderSession {
        var onReply: (@Sendable (String) -> Void)?
        var onExit: (@Sendable (String) -> Void)?
        var sent: [String] = []
        var stopped = false
        func start() async throws {}
        func sendAndWait(_ text: String, timeout: TimeInterval) async -> Bool { sent.append(text); return true }
        func stop() { stopped = true }
    }

    override func setUp() async throws {
        var folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-crs-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folder = folder.resolvingSymlinksInPath()
        root = folder
        persistence = try LocalStateStore(root: folder.appendingPathComponent("state"), protector: TestStateProtector())
        archive = ArchiveStore(persistence: persistence, runner: FakeCLIRunner([:]), status: WorkbenchStatus())
        archive.acceptLoadedState(SavedState())
        quotas = AccountQuotaStore(archiveStore: archive, reader: FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func makeStore() -> CommandRoomStore {
        CommandRoomStore(archiveStore: archive, quotas: quotas, runner: FakeCLIRunner([:]),
                         dataFolder: root.appendingPathComponent("support", isDirectory: true),
                         socketFolder: FileManager.default.temporaryDirectory,
                         toolExecutable: { URL(fileURLWithPath: "/usr/bin/true") },
                         makeCommander: { [unowned self] _, _, _, _, _, _ in
                             let commander = Commander()
                             self.commanders.append(commander)
                             return commander
                         },
                         notify: { _, _ in })
    }

    private func makeRepository() async throws -> URL {
        let folder = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("hello\n".utf8).write(to: folder.appendingPathComponent("readme.md"))
        try await CommandWorktree().initializeRepository(at: folder, excluding: [])
        return folder
    }

    func testARelaunchMarksRunningWorkInterruptedAndSavesIt() throws {
        var room = CommandRoom(title: "Old", goal: "g", folder: "/nowhere", branch: "command-room/x", commander: .claude,
                               members: [.codex], status: .running)
        room.tasks = [CommandTask(member: .codex, instruction: "work", status: .running),
                      CommandTask(member: .codex, instruction: "done", status: .done)]
        let ended = CommandRoom(title: "Ended", goal: "g", folder: "/nowhere", commander: .claude, members: [], status: .stopped)
        archive.archive.commandRooms.rooms = [room, ended]
        makeStore().recoverAfterLaunch()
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
        let id = store.create(title: "Readme", goal: "Polish the readme", folder: repository.path, commander: .claude,
                              members: [.claude], budgetLimit: 10)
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
        XCTAssertTrue(store.anyRunning)

        store.stopAll()
        XCTAssertTrue(commander.stopped)
        XCTAssertFalse(store.anyRunning)
        XCTAssertEqual(try persistence.load().commandRooms.rooms.first?.status, .paused, "Stop All is saved at once")
    }

    func testAFolderThatIsNotARepositoryIsReported() async throws {
        let plain = root.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let store = makeStore()
        let id = store.create(title: "", goal: "g", folder: plain.path, commander: .claude, members: [], budgetLimit: 0)
        await store.start(id)
        XCTAssertNotNil(store.lastError)
        XCTAssertEqual(store.room(id)?.status, .paused)
        XCTAssertTrue(commanders.isEmpty)
    }

    func testCodexWorkersAreRefusedAProjectInATemporaryFolder() async throws {
        let repository = try await makeRepository() // under the temporary folder, which Codex's sandbox may write
        let store = makeStore()
        let id = store.create(title: "Temp", goal: "g", folder: repository.path, commander: .claude, members: [.codex], budgetLimit: 0)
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
        archive.archive = state
        let store = makeStore()
        XCTAssertNil(store.unavailable(.claude))
        let reset = Int(Date().addingTimeInterval(3_600).timeIntervalSince1970)
        store.recordQuotaWait(.claude, message: "You've hit your usage limit|\(reset)")
        XCTAssertNotNil(store.unavailable(.claude))
        XCTAssertNotNil(store.unavailable(second.agent), "members on one program share its account")
        XCTAssertNil(store.unavailable(.codex))
        XCTAssertEqual(try persistence.load().commandQuotaWaits.map(\.agent), [.claude], "the wait survives a relaunch")
        XCTAssertNotNil(makeStore().unavailable(.claude))
    }
}
