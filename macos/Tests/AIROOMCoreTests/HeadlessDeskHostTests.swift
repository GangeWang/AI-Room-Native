import Foundation
import XCTest
import AIROOMCore

@MainActor
final class HeadlessDeskHostTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("headless-\(UUID())")
    private let runner = CatalogRunner()

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private enum WaitFailure: Error { case launchTimedOut }

    private func loaded(_ host: HeadlessDeskHost) async throws {
        let limit = ContinuousClock.now + .seconds(5)
        while !host.isLoaded {
            guard ContinuousClock.now < limit else { throw WaitFailure.launchTimedOut }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testObserversSeePreviousInputAndActivityAndCanDetachIndependently() async throws {
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        try store.save(SavedState(conversations: [Conversation(agent: .codex, draft: "old")]))
        let activity = ActivityState()
        let host = HeadlessDeskHost(store: store, runner: runner, activity: activity)
        host.setDraft("too early", for: .codex)
        XCTAssertEqual(host.draft(for: .codex), "")
        try await loaded(host)
        var first: [String] = []
        var second: [Bool] = []
        let cancelFirst = host.observeWillChange { first.append(host.draft(for: .codex)) }
        let cancelSecond = host.observeWillChange { second.append(host.isBusy(.codex)) }
        host.setDraft("new", for: .codex)
        cancelFirst()
        cancelFirst()
        activity.busyAgents.insert(.codex)
        XCTAssertTrue(host.isBusy(.codex))
        cancelSecond()
        activity.busyAgents.remove(.codex)
        XCTAssertEqual(first, ["old"])
        XCTAssertEqual(second, [false, false])
        XCTAssertTrue(host.canRestore)
    }

    func testMissingStoreReportsFailureAndNeverAllowsRestore() async throws {
        var messages: [String] = []
        let host = HeadlessDeskHost(store: nil, runner: runner, report: { messages.append($0) })
        XCTAssertFalse(host.canRestore)
        try await loaded(host)
        XCTAssertNotNil(host.initialLoadError)
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(host.storage, .unavailable)
        XCTAssertFalse(host.canRestore)
        XCTAssertTrue(runner.asked.isEmpty)
        XCTAssertNil(runner.observer)
    }

    func testLaunchAndRestoreRecoverSavedCommandsWithoutStartingWork() async throws {
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        let task = CommandTask(member: .codex, instruction: "fixture", status: .running)
        let room = CommandRoom(title: "test", goal: "test", folder: "", commander: .claude,
                               members: [.codex], status: .running, tasks: [task])
        var saved = SavedState(rooms: [])
        saved.commandRooms = CommandRoomList([room])
        try store.save(saved)
        let source = try store.backup()
        let host = HeadlessDeskHost(store: store, runner: runner)
        XCTAssertFalse(host.isLoaded)
        XCTAssertFalse(host.canRestore)
        try await loaded(host)
        XCTAssertNil(host.initialLoadError)

        func checkRecovery() throws {
            let disk = try store.load()
            XCTAssertEqual(disk.rooms.count, 1)
            XCTAssertTrue(try XCTUnwrap(disk.rooms.first).isLounge)
            let recovered = try XCTUnwrap(disk.commandRooms.rooms.first)
            XCTAssertEqual(recovered.id, room.id)
            XCTAssertEqual(recovered.status, .paused)
            XCTAssertEqual(recovered.tasks.first?.id, task.id)
            XCTAssertEqual(recovered.tasks.first?.status, .interrupted)
            XCTAssertNotNil(recovered.tasks.first?.finishedAt)
            XCTAssertTrue(host.canRestore)
            XCTAssertFalse(host.isBusy(.codex))
            XCTAssertTrue(runner.asked.isEmpty)
        }

        try checkRecovery()
        let afterLaunch = try store.load().rooms.first?.id
        host.restore(from: .backup(source))
        try checkRecovery()
        XCTAssertNotEqual(try store.load().rooms.first?.id, afterLaunch)
    }

    func testBusyConfirmationKeepsTheOriginalQuestionAndUnreadableBytes() async throws {
        final class Gates { var show = false; var proposing = false }
        let gates = Gates()
        let activity = ActivityState()
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        let original = Conversation(agent: .codex, draft: "original")
        try store.save(SavedState(conversations: [original]))
        let source = try store.backup()
        try store.save(SavedState(conversations: [Conversation(agent: .codex, draft: "different")]))
        let other = try store.backup()
        let file = root.appendingPathComponent("state.aesgcm")
        let damaged = Data("damaged-281".utf8)
        try damaged.write(to: file)
        var failures: [String] = []
        let host = HeadlessDeskHost(store: store, runner: runner, activity: activity,
                                    obsShowInProgress: { gates.show }, proposingMemory: { gates.proposing },
                                    report: { failures.append($0) })
        try await loaded(host)
        XCTAssertNotNil(host.initialLoadError)
        XCTAssertEqual(failures.count, 1)
        XCTAssertEqual(host.storage, .unavailable)
        XCTAssertTrue(host.canRestore)
        host.restore(from: .backup(source))
        let copy = try XCTUnwrap(host.unverifiedCopy)
        host.restore(from: .backup(other))
        XCTAssertEqual(host.unverifiedCopy, copy)
        let topic = host.activeTopic(for: .codex)
        host.newTopic(for: .codex)
        XCTAssertEqual(host.activeTopic(for: .codex), topic)
        host.setDraft("blocked", for: .codex)
        XCTAssertEqual(host.draft(for: .codex), "")

        func attemptWhileBusy() throws {
            XCTAssertFalse(host.canRestore)
            host.confirmRestore()
            XCTAssertEqual(host.unverifiedCopy, copy)
            XCTAssertEqual(host.storage, .unavailable)
            XCTAssertEqual(try Data(contentsOf: file), damaged)
        }

        activity.commandRoomRunning = true
        try attemptWhileBusy()
        activity.commandRoomRunning = false
        gates.show = true
        try attemptWhileBusy()
        gates.show = false
        gates.proposing = true
        try attemptWhileBusy()
        gates.proposing = false
        host.confirmRestore()
        XCTAssertEqual(host.storage, .saved)
        XCTAssertNil(host.unverifiedCopy)
        XCTAssertEqual(host.activeTopic(for: .codex)?.id, original.id)
        XCTAssertEqual(host.draft(for: .codex), "original")
        XCTAssertEqual(try Data(contentsOf: copy), damaged)
    }

    func testAnotherMembersDraftAndFilesSurviveClosingAndReopeningATopic() async throws {
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        let old = Conversation(agent: .codex, messages: [ChatMessage(role: .user, body: "earlier")])
        let other = Conversation(agent: .claude, draft: "other")
        try store.save(SavedState(conversations: [old, other]))
        let clock = DraftTestClock()
        let access = CountingFileAccess()
        let host = HeadlessDeskHost(store: store, runner: runner, scheduler: clock, fileAccess: access)
        try await loaded(host)
        let file = root.appendingPathComponent("input.txt")
        try Data("fixture".utf8).write(to: file)
        host.addAttachments([file], to: .codex)
        XCTAssertEqual(access.opened, [file])
        let item = try XCTUnwrap(host.attachments(for: .codex).first)
        host.setDraft("pending", for: .codex)
        host.draftChanged(.codex)
        host.newTopic(for: .codex)
        XCTAssertNotEqual(host.activeTopic(for: .codex)?.id, old.id)
        XCTAssertTrue(host.attachments(for: .codex).isEmpty)
        host.openTopic(old.id)
        clock.fire()
        XCTAssertEqual(host.activeTopic(for: .codex)?.id, old.id)
        XCTAssertEqual(host.draft(for: .codex), "pending")
        XCTAssertEqual(host.attachments(for: .codex), [item])
        XCTAssertEqual(host.draft(for: .claude), "other")
        host.removeAttachment(item.id, from: .codex)
        let disk = try store.load()
        XCTAssertEqual(disk.conversations.first { $0.id == old.id }?.draftAttachments, [])
        XCTAssertEqual(disk.conversations.first { $0.id == other.id }?.draft, "other")
    }
}
