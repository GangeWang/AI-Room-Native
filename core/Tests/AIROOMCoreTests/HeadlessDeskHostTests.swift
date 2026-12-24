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

    func testHeadlessDeskSeparatesLoadInputAndRestoreReports() async throws {
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        var original = SavedState(conversations: [Conversation(agent: .codex, draft: "Saved")])
        original.settings.language = .english
        original.autoChat.enabled = true
        try store.save(original)
        let source = try store.backup()
        var current = original
        current.settings.language = .zhTW
        try store.save(current)
        var reports: [HeadlessDeskHost.Report] = []
        let host = HeadlessDeskHost(store: store, runner: runner, report: { reports.append($0) })
        try await loaded(host)
        XCTAssertTrue(reports.isEmpty)
        let input = String(repeating: "Q", count: 30_001)
        host.setDraft(input, for: .codex)
        host.submit(to: .codex)
        XCTAssertEqual(host.draft(for: .codex), input)
        guard case .desk(.inputTooLong(limit: 30_000))? = reports.first else { return XCTFail("Expected input rejection") }
        host.restore(from: .backup(source))
        guard case .backup(.restored(.backup, previousLanguage: .zhTW, paused: true))? = reports.last
        else { return XCTFail("Expected backup completion with the previous language") }
        XCTAssertEqual(reports.count, 2)
        XCTAssertEqual(host.draft(for: .codex), "Saved")
        XCTAssertEqual(try store.load().settings.language, .english)
        XCTAssertFalse(try store.load().autoChat.enabled)
        XCTAssertTrue(runner.asked.isEmpty)
    }

    func testMissingStoreReportsFailureAndNeverAllowsRestore() async throws {
        var messages: [HeadlessDeskHost.Report] = []
        let host = HeadlessDeskHost(store: nil, runner: runner, report: { messages.append($0) })
        XCTAssertFalse(host.canRestore)
        try await loaded(host)
        XCTAssertNotNil(host.initialLoadError)
        XCTAssertEqual(messages.count, 1)
        guard case .loadFailed? = messages.first else { return XCTFail("Expected a load failure") }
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
        var failures: [HeadlessDeskHost.Report] = []
        let host = HeadlessDeskHost(store: store, runner: runner, activity: activity,
                                    obsShowInProgress: { gates.show }, proposingMemory: { gates.proposing },
                                    report: { failures.append($0) })
        try await loaded(host)
        XCTAssertNotNil(host.initialLoadError)
        XCTAssertEqual(failures.count, 1)
        guard case .loadFailed? = failures.first else { return XCTFail("Expected an initial load failure") }
        XCTAssertEqual(host.storage, .unavailable)
        XCTAssertTrue(host.canRestore)
        host.restore(from: .backup(source))
        let copy = try XCTUnwrap(host.unverifiedCopy)
        guard case .backup(.needsConfirmation(let reported))? = failures.last
        else { return XCTFail("Expected the safety copy") }
        XCTAssertEqual(reported, copy)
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
        guard case .backup(.restored(.confirmed, _, _))? = failures.last
        else { return XCTFail("Expected a confirmed restore") }
        XCTAssertEqual(failures.count, 3)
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

    @MainActor private final class NextReport {
        var action: (() -> Void)?
        private(set) var invoked = false

        func receive(_ message: HeadlessDeskHost.Report) {
            guard let action else { return }
            self.action = nil  // A broken guard must not recurse indefinitely.
            invoked = true
            action()
        }
    }

    private struct RestoreFixture {
        let host: HeadlessDeskHost
        let store: LocalStateStore
        let first: URL
        let second: URL
        let file: URL
        let access: CountingFileAccess
        let report: NextReport
        let clock: DraftTestClock
        let damaged = Data("unreadable-305".utf8)
    }

    private func restoreFixture() async throws -> RestoreFixture {
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        func save(_ draft: String) throws {
            try store.save(SavedState(conversations: [Conversation(agent: .codex, draft: draft)]))
        }
        try save("first")
        let first = try store.backup()
        try save("second")
        let second = try store.backup()
        try save("current")
        let access = CountingFileAccess(), report = NextReport(), clock = DraftTestClock()
        let host = HeadlessDeskHost(store: store, runner: runner, scheduler: clock,
                                    fileAccess: access, report: report.receive)
        try await loaded(host)
        XCTAssertEqual(host.storage, .saved)
        XCTAssertEqual(host.draft(for: .codex), "current")
        return RestoreFixture(host: host, store: store, first: first, second: second,
                              file: root.appendingPathComponent("state.aesgcm"),
                              access: access, report: report, clock: clock)
    }

    private func askToRestore(_ f: RestoreFixture) throws {
        // Damage the on-disk state only after loading the real topic and its attachments.
        try f.damaged.write(to: f.file)
        f.host.restore(from: .backup(f.first))
        XCTAssertNotNil(f.host.unverifiedCopy)
        XCTAssertEqual(f.host.storage, .unavailable)
        XCTAssertEqual(try Data(contentsOf: f.file), f.damaged)
    }

    private func attemptAnotherRestoreOnReport(_ f: RestoreFixture) {
        let second = f.second
        f.report.action = { [weak host = f.host] in host?.restore(from: .backup(second)) }
    }

    func testRestoreCannotReenterFromItsCompletionReport() async throws {
        let f = try await restoreFixture()
        attemptAnotherRestoreOnReport(f)
        f.host.restore(from: .backup(f.first))
        XCTAssertTrue(f.report.invoked)
        XCTAssertEqual(f.access.opened, [f.first])
        XCTAssertEqual(f.host.draft(for: .codex), "first")
        XCTAssertEqual(try f.store.load().conversations.first?.draft, "first")
        f.host.restore(from: .backup(f.second))
        XCTAssertEqual(f.access.opened, [f.first, f.second])
        XCTAssertEqual(f.host.draft(for: .codex), "second")
    }

    func testRestoreQuestionMustWaitForTheReportingCallToReturn() async throws {
        let f = try await restoreFixture()
        f.report.action = { [weak host = f.host] in
            host?.confirmRestore()
            host?.cancelRestore()
        }
        try askToRestore(f)
        XCTAssertTrue(f.report.invoked)
        XCTAssertEqual(f.access.opened, [f.first])
        f.host.confirmRestore()
        XCTAssertNil(f.host.unverifiedCopy)
        XCTAssertEqual(f.host.storage, .saved)
        XCTAssertEqual(f.host.draft(for: .codex), "first")
    }

    func testConfirmationReportCannotStartAnotherRestore() async throws {
        let f = try await restoreFixture()
        try askToRestore(f)
        attemptAnotherRestoreOnReport(f)
        f.host.confirmRestore()
        XCTAssertTrue(f.report.invoked)
        XCTAssertEqual(f.access.opened, [f.first, f.first])
        XCTAssertNil(f.host.unverifiedCopy)
        XCTAssertEqual(f.host.draft(for: .codex), "first")
        XCTAssertEqual(try f.store.load().conversations.first?.draft, "first")
        f.host.restore(from: .backup(f.second))
        XCTAssertEqual(f.host.draft(for: .codex), "second")
    }

    func testCancellationReportCannotStartAnotherRestore() async throws {
        let f = try await restoreFixture()
        try askToRestore(f)
        attemptAnotherRestoreOnReport(f)
        f.host.cancelRestore()
        XCTAssertTrue(f.report.invoked)
        XCTAssertEqual(f.access.opened, [f.first])
        XCTAssertNil(f.host.unverifiedCopy)
        XCTAssertEqual(f.host.storage, .memoryOnly)
        XCTAssertEqual(try Data(contentsOf: f.file), f.damaged)
        f.host.restore(from: .backup(f.second))
        XCTAssertNotNil(f.host.unverifiedCopy)
        f.host.confirmRestore()
        XCTAssertEqual(f.host.draft(for: .codex), "second")
    }

    func testMemoryOnlyDraftCannotScheduleASave() async throws {
        let f = try await restoreFixture()
        f.host.setDraft("saved", for: .codex)
        f.host.draftChanged(.codex)
        XCTAssertTrue(f.clock.hasPendingSave)
        f.clock.fire()
        XCTAssertEqual(try f.store.load().conversations.first?.draft, "saved")
        try askToRestore(f)
        f.host.cancelRestore()
        XCTAssertNil(f.host.unverifiedCopy)
        XCTAssertEqual(f.host.storage, .memoryOnly)
        f.host.setDraft("temporary", for: .codex)
        f.host.draftChanged(.codex)
        XCTAssertFalse(f.clock.hasPendingSave)
        f.clock.fire()
        XCTAssertEqual(f.host.draft(for: .codex), "temporary")
        XCTAssertEqual(f.host.activeTopic(for: .codex)?.draft, "saved")
        XCTAssertEqual(try Data(contentsOf: f.file), f.damaged)
    }

    func testMemoryOnlyAttachmentCannotBeRemoved() async throws {
        let f = try await restoreFixture()
        let input = root.appendingPathComponent("attachment.txt")
        try Data("test attachment".utf8).write(to: input)
        f.host.addAttachments([input], to: .codex)
        let item = try XCTUnwrap(f.host.attachments(for: .codex).first)
        XCTAssertEqual(try f.store.load().conversations.first?.draftAttachments, [item])
        try askToRestore(f)
        f.host.cancelRestore()
        XCTAssertNil(f.host.unverifiedCopy)
        XCTAssertEqual(f.host.storage, .memoryOnly)
        f.host.setDraft("temporary", for: .codex)
        XCTAssertEqual(f.host.draft(for: .codex), "temporary")
        f.host.removeAttachment(item.id, from: .codex)
        XCTAssertEqual(f.host.attachments(for: .codex), [item])
        XCTAssertEqual(f.host.activeTopic(for: .codex)?.draftAttachments, [item])
        XCTAssertEqual(f.host.activeTopic(for: .codex)?.draft, "current")
        XCTAssertEqual(try Data(contentsOf: f.file), f.damaged)
    }
}
