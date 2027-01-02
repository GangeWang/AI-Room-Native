import Foundation
import XCTest
import AIROOMCore

/// The public entry is enough to run a workstation from launch to end: every call goes
/// through `WorkstationHost` or a type it exposes. Nothing here reads the owner's files,
/// talks to VTube Studio or OBS, or runs a real CLI.
@MainActor
final class WorkstationHostTests: XCTestCase {
    private enum WaitFailure: Error { case timedOut }

    /// The account probe blocks, so the core runs it off the main actor.
    private final class ProbeLog: @unchecked Sendable {
        private let lock = NSLock()
        private var record: [Executor] = []
        func add(_ executor: Executor) { lock.withLock { record.append(executor) } }
        var asked: [Executor] { lock.withLock { record } }
    }

    /// A broadcast whose show can stay on while nothing runs, to tell the OBS gate from busy work.
    private final class GateBroadcast: LiveBroadcasting {
        var showInProgress = false
        func showStarted(_ settings: OBSSettings, topic: String) { showInProgress = true }
        func showEnded() { showInProgress = false }
        func caption(speaker: String, line: String) async {}
        func note(_ who: String, _ text: String) async {}
    }

    private var root: URL!
    private let held = FakeCLIRunner.Stub(result: .failure(CancellationError()), waitsForRelease: true)
    private lazy var runner = FakeCLIRunner([.claude: held, .codex: held])
    private let probe = ProbeLog()
    private var reports: [WorkstationReport] = []
    private var notices: [WorkstationNotice] = []

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("workstation-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    // MARK: Fixtures

    private var stateRoot: URL { root.appendingPathComponent("state", isDirectory: true) }

    private func meeting(participants: [MemberID] = [.claude]) -> TeamRoom {
        TeamRoom(title: "Meeting", participants: participants, lounge: LoungeState(style: .meeting))
    }

    private var liveRoom: TeamRoom { TeamRoom(title: "Live", participants: [.claude], isLiveRoom: true) }

    private var showSettings: (liveShow: LiveShowSettings, liveStage: LiveStageSettings) {
        (LiveShowSettings(topic: "Fixture", turnDelaySeconds: 0, maxTurns: 2),
         LiveStageSettings(agentBodies: false, obs: OBSSettings(enabled: false)))
    }

    private func store(_ state: SavedState) throws -> LocalStateStore {
        let store = try LocalStateStore(root: stateRoot, protector: BackupTestProtector())
        try store.save(state)
        return store
    }

    private func services(stage: @escaping @MainActor () -> any LiveStagePerforming = { SilentStage() },
                          broadcast: (any LiveBroadcasting)? = nil, scheduler: (any DraftSaveScheduling)? = nil,
                          now: @escaping @MainActor () -> Date = { .now }) -> WorkstationServices {
        var services = WorkstationServices(quotaReader: CountingQuotaReader(), stage: stage,
                                           broadcast: broadcast ?? RecordingBroadcast(), draftScheduler: scheduler,
                                           home: root.appendingPathComponent("home", isDirectory: true), environment: [:], now: now)
        services.accountProbe = { [probe] executor, _ in
            probe.add(executor)
            return .notLoggedIn
        }
        return services
    }

    private func launch(_ store: LocalStateStore?, runner: any CLIRunning, services: WorkstationServices,
                        startsBackgroundWork: Bool = false) async throws -> WorkstationHost {
        let host = WorkstationHost(store: store, runner: runner, services: services, startsBackgroundWork: startsBackgroundWork,
                                   outlets: WorkstationOutlets(report: { self.reports.append($0) },
                                                               notify: { self.notices.append($0) }))
        try await wait { host.isLoaded }
        return host
    }

    private func wait(file: StaticString = #filePath, line: UInt = #line, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else {
                XCTFail("The workstation did not reach the expected state.", file: file, line: line)
                throw WaitFailure.timedOut
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func startRequest(_ start: () -> Void) async throws -> UUID {
        let before = runner.requests.count
        start()
        try await wait { self.runner.requests.count == before + 1 }
        return try XCTUnwrap(runner.requests.last?.id)
    }

    /// Saved work that a relaunch must settle without resuming any of it.
    private func interruptedState() -> SavedState {
        var room = meeting()
        room.entries = [RoomEntry(speaker: .assistant, agent: .claude, displayName: "Claude",
                                  body: "partial", delivery: .inProgress)]
        var saved = SavedState(rooms: [room, liveRoom], liveShow: showSettings.liveShow, liveStage: showSettings.liveStage)
        let task = CommandTask(member: .codex, instruction: "fixture", status: .running)
        saved.commandRooms = CommandRoomList([CommandRoom(title: "Deploy", goal: "Wait", folder: "", commander: .claude,
                                                          members: [.codex], status: .running, tasks: [task])])
        // Due already, inside the grace period: only a running scheduler picks it up.
        saved.schedules = [ScheduledActivity(name: "stand-up", action: .reminder, text: "Stand up.", hour: 9, minute: 0,
                                             kind: .once, onceAt: Date.now.addingTimeInterval(-5))]
        return saved
    }

    private func reminders() -> Int {
        reports.filter { if case .room(.reminder) = $0 { return true }; return false }.count
    }

    // MARK: Launch

    func testLaunchRecoversEveryRoomWithoutStartingBackgroundWork() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let saved = interruptedState()
        let room = try XCTUnwrap(saved.rooms.first)
        let store = try store(saved)
        let host = try await launch(store, runner: runner, services: services(now: { now }))

        XCTAssertNil(host.initialLoadError)
        XCTAssertEqual(host.storage, .saved)
        XCTAssertNil(host.quitReason)
        XCTAssertEqual(host.selectedRoomID, room.id)
        XCTAssertEqual(host.activeRoom?.id, room.id)
        XCTAssertTrue(host.canRestore)
        XCTAssertFalse(host.anythingRunning)
        let disk = try store.load()
        XCTAssertEqual(disk.rooms.map(\.id), saved.rooms.map(\.id))
        XCTAssertEqual(disk.rooms.first?.entries.first?.delivery, .interrupted)
        let recovered = try XCTUnwrap(disk.commandRooms.rooms.first)
        XCTAssertEqual(recovered.status, .paused)
        XCTAssertEqual(recovered.tasks.first?.status, .interrupted)
        XCTAssertEqual(recovered.tasks.first?.finishedAt, now, "the injected clock marks the interruption")
        XCTAssertEqual(disk.scheduleRuns, [])
        XCTAssertEqual(disk.schedules.first?.enabled, true)
        XCTAssertNil(disk.dailyOpening.lastDay)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertNil(runner.observer)
        XCTAssertTrue(probe.asked.isEmpty)
    }

    func testLaunchWithBackgroundWorkStartsSchedulesAndDiscoversAccountsAndModels() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = try store(interruptedState())
        let runner = CatalogRunner()
        let host = try await launch(store, runner: runner, services: services(now: { now }), startsBackgroundWork: true)
        try await wait { self.probe.asked.count == Executor.allCases.count }
        try await wait {
            host.cliAccounts.statuses.count == Executor.allCases.count && host.modelCatalogs.loading.isEmpty
        }
        try await wait { !host.archive.scheduleRuns.isEmpty }

        // The checks run concurrently, so only which programs were asked is fixed.
        XCTAssertEqual(probe.asked.count, Executor.allCases.count)
        XCTAssertEqual(Set(probe.asked), Set(Executor.allCases))
        XCTAssertEqual(Set(host.cliAccounts.statuses.values), [.notLoggedIn])
        // DeepSeek and ZCode have fixed lists and are never asked.
        XCTAssertEqual(Set(runner.asked), [.claude, .codex, .antigravity])
        XCTAssertNotNil(runner.observer)
        let disk = try store.load()
        XCTAssertEqual(disk.scheduleRuns.last?.name, "stand-up")
        XCTAssertEqual(disk.scheduleRuns.last?.outcome, .done)
        XCTAssertEqual(disk.schedules.first?.enabled, false, "a one-time schedule switches itself off")
        XCTAssertEqual(disk.dailyOpening.lastDay, LocalAutomation.dayKey(now))
        XCTAssertEqual(disk.commandRooms.rooms.first?.tasks.first?.finishedAt, now)
        try await wait { self.reminders() == 1 && self.notices == [.room(.reminder(name: "stand-up"), "Stand up.")] }
    }

    func testDefaultAccountProbeReadsTheGivenHomeAndEnvironment() throws {
        let home = root.appendingPathComponent("home", isDirectory: true)
        let bin = home.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        #if os(Windows)
        // Windows treats only a name in PATHEXT as an executable.
        let name = "zcode.COM"
        #else
        let name = "zcode"
        #endif
        let zcode = bin.appendingPathComponent(name)
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: zcode)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: zcode.path)
        var settings = NativeSettings()
        settings.setPath(zcode.path, for: .zcode)
        let services = WorkstationServices(stage: { SilentStage() }, broadcast: RecordingBroadcast(),
                                           home: home, environment: ["PATH": ""])
        // Nothing signed in under this home, whatever the owner's own home says.
        XCTAssertEqual(services.accountProbe(.zcode, settings), .notLoggedIn)

        let v2 = home.appendingPathComponent(".zcode/v2", isDirectory: true)
        try FileManager.default.createDirectory(at: v2, withIntermediateDirectories: true)
        try Data(#"{"zcodejwttoken":"enc:v2:os:opaque"}"#.utf8).write(to: v2.appendingPathComponent("credentials.json"))
        XCTAssertEqual(services.accountProbe(.zcode, settings), .unreadableSignIn)
    }

    // MARK: Sending and stopping

    func testStoppingOneRoomEndsOnlyItsOwnRequest() async throws {
        let room = meeting(participants: [.codex])
        let store = try store(SavedState(rooms: [room]))
        let host = try await launch(store, runner: runner, services: services())
        defer { runner.requests.forEach { runner.release($0.id) } }
        let desk = try await startRequest {
            host.newTopic(for: .claude)
            host.setDraft("Hold the desk reply.", for: .claude)
            host.submit(to: .claude)
        }
        let topic = try XCTUnwrap(host.activeTopic(for: .claude))
        var turn = try XCTUnwrap(host.createRoom(carryOver: false))
        XCTAssertEqual(host.activeRoom?.id, turn)
        turn = try await startRequest {
            XCTAssertTrue(host.lounge.send("One meeting turn.", to: turn, target: nil, answering: nil))
        }
        XCTAssertTrue(host.isBusy(.claude))
        XCTAssertTrue(host.roomRunning)
        XCTAssertFalse(host.canRestore)

        host.stopDesk(.claude)
        XCTAssertEqual(runner.cancellations, [desk])
        XCTAssertTrue(host.roomRunning, "the lounge turn goes on")
        try await wait { !host.busyAgents.contains(.claude) }
        XCTAssertEqual(host.activeTopic(for: .claude)?.id, topic.id)
        host.lounge.stop()
        XCTAssertEqual(runner.cancellations, [desk, turn])
        try await wait { !host.anythingRunning }
        XCTAssertEqual(runner.requests.count, 2, "nothing is sent again")
        XCTAssertTrue(host.canRestore)
    }

    func testStopAllEndsEveryRoomOnceAndNothingIsResent() async throws {
        let lounge = meeting()
        let store = try store(SavedState(rooms: [lounge]))
        let host = try await launch(store, runner: runner, services: services())
        defer { runner.requests.forEach { runner.release($0.id) } }
        let folders = ["plan", "legacy"].map { root.appendingPathComponent($0, isDirectory: true) }
        for folder in folders { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

        // Start in reverse order. Use request IDs because the same members work on several jobs.
        let planID = try XCTUnwrap(host.projectFlow.create(title: "New project", folder: folders[0].path,
                                                           members: [.claude, .codex], reviewLevel: .standard))
        let plan = try await startRequest { host.projectFlow.chooseLead(planID, agent: .claude) }
        XCTAssertTrue(host.legacyProjects.addProject(title: "Old project", folder: folders[1].path, task: "Build it."))
        let legacyID = try XCTUnwrap(host.archive.projects.first?.id)
        let legacy = try await startRequest {
            XCTAssertTrue(host.legacyProjects.discussProject(id: legacyID, request: "Discuss the original request."))
        }
        XCTAssertNotNil(host.roundtable.open(title: "Review", kind: .review, material: "Review this.", attachments: [],
                                            members: [.claude, .codex], lead: .claude, peerReview: false))
        try await wait { self.runner.requests.count == 4 }
        let preparations = Set(runner.requests.suffix(2).map(\.id))
        let room = try await startRequest {
            XCTAssertTrue(host.lounge.send("One meeting turn.", to: lounge.id, target: nil, answering: nil))
        }
        let desk = try await startRequest {
            host.setDraft("Hold the desk reply.", for: .codex)
            host.submit(to: .codex)
        }
        XCTAssertTrue(runner.cancellations.isEmpty)

        host.stopAll()
        let cancelled = runner.cancellations
        XCTAssertEqual(Array(cancelled.prefix(2)), [desk, room])
        // The two preparations run concurrently and have no order relative to one another.
        XCTAssertEqual(Set(cancelled.dropFirst(2).prefix(2)), preparations)
        XCTAssertEqual(Array(cancelled.suffix(2)), [legacy, plan])
        XCTAssertEqual(Set(cancelled), preparations.union([desk, room, legacy, plan]))
        host.stopAll()
        XCTAssertEqual(Set(runner.cancellations), Set(cancelled), "a second stop touches no other request")
        try await wait { !host.anythingRunning }
        XCTAssertEqual(runner.requests.count, 6, "nothing is sent again")
        let disk = try store.load()
        XCTAssertEqual(disk.rooms.first(where: \.isLounge)?.entries.last?.delivery, .interrupted)
        XCTAssertEqual(disk.roundtableTopics.first?.completed, 0)
        XCTAssertEqual(disk.teamWorkflows.first(where: { $0.id == legacyID })?.discussion.last?.delivery, .failed)
        XCTAssertEqual(disk.projectFlows.first?.paused, true)
        XCTAssertTrue(host.canRestore)
    }

    /// Nothing else runs, so no other stop saves the whole archive: only the command hub's
    /// own flush can put the deferred change on disk.
    func testStopAllOnAnIdleWorkstationFlushesPendingCommandChangesAtOnce() async throws {
        let store = try store(SavedState(rooms: [meeting()]))
        let host = try await launch(store, runner: runner, services: services())
        let command = try XCTUnwrap(host.commands.create(title: "Idle", goal: "Wait", folder: root.path,
                                                         commander: .claude, members: [], budgetLimit: 3))
        host.commands.setBudget(command, limit: 9)
        XCTAssertFalse(host.anythingRunning)
        XCTAssertEqual(host.commands.room(command)?.budget.limit, 9)
        // Stay on the main actor until the stop: the deferred save would otherwise land on its own.
        XCTAssertEqual(try store.load().commandRooms.rooms.first?.budget.limit, 3)
        host.stopAll()
        XCTAssertEqual(try store.load().commandRooms.rooms.first?.budget.limit, 9)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertTrue(runner.cancellations.isEmpty)
    }

    func testLiveShowRunsOnTheGivenStageAndBroadcastAndStopAllEndsIt() async throws {
        let store = try store(SavedState(rooms: [liveRoom], liveShow: showSettings.liveShow, liveStage: showSettings.liveStage))
        let stage = SilentStage(), broadcast = RecordingBroadcast()
        let host = try await launch(store, runner: runner, services: services(stage: { stage }, broadcast: broadcast))
        defer { runner.requests.forEach { runner.release($0.id) } }
        let show = try await startRequest { host.live.start() }
        try await wait { broadcast.showInProgress }
        XCTAssertFalse(host.canRestore)
        XCTAssertTrue(host.anythingRunning)

        host.stopAll()
        XCTAssertEqual(runner.cancellations, [show])
        try await wait { !host.anythingRunning }
        try await wait { broadcast.ends == 1 }
        XCTAssertTrue(stage.stopped)
        XCTAssertEqual(runner.requests.count, 1)
        let room = try XCTUnwrap(try store.load().rooms.first(where: \.isLiveRoom))
        XCTAssertEqual(room.entries.filter { $0.delivery == .interrupted }.count, 1)
        XCTAssertTrue(host.canRestore)
    }

    // MARK: Replacing the data

    func testRestoreWaitsForIdleWorkThenReloadsEveryRoom() async throws {
        let lounge = meeting()
        let store = try store(SavedState(conversations: [Conversation(agent: .codex, draft: "original")], rooms: [lounge]))
        let host = try await launch(store, runner: runner, services: services())
        defer { runner.requests.forEach { runner.release($0.id) } }
        host.backup()
        guard case .backup(.backedUp(let backup))? = reports.last else { return XCTFail("Expected the backup location") }
        XCTAssertNotEqual(host.createRoom(carryOver: false), lounge.id)
        let command = try XCTUnwrap(host.commands.create(title: "Gone after restore", goal: "Wait", folder: root.path,
                                                         commander: .claude, members: [], budgetLimit: 0))
        host.setDraft("changed", for: .codex)
        _ = try await startRequest { host.submit(to: .codex) }
        let settled = reports.count
        XCTAssertFalse(host.canRestore)
        host.restore(from: .backup(backup))
        XCTAssertEqual(reports.count, settled, "a busy workstation keeps its data")
        XCTAssertEqual(host.archive.rooms.count, 2)
        XCTAssertEqual(host.commands.rooms.map(\.id), [command])

        host.stopAll()
        try await wait { !host.anythingRunning }
        let idle = reports.count
        host.restore(from: .backup(backup))
        XCTAssertEqual(host.selectedRoomID, lounge.id)
        XCTAssertEqual(host.archive.rooms.map(\.id), [lounge.id])
        XCTAssertTrue(host.commands.rooms.isEmpty)
        XCTAssertEqual(host.draft(for: .codex), "original")
        XCTAssertEqual(host.storage, .saved)
        XCTAssertTrue(host.canRestore)
        XCTAssertEqual(reports.count, idle + 1)
        guard case .backup(.restored(.backup, let previous, paused: false))? = reports.last else {
            return XCTFail("Expected the restore to complete")
        }
        XCTAssertEqual(previous, host.archive.settings.language)
        XCTAssertEqual(try store.load().rooms.map(\.id), [lounge.id])
    }

    func testARestoreWaitsWhileOBSIsStillEndingAShow() async throws {
        let gate = GateBroadcast()
        gate.showInProgress = true
        let lounge = meeting()
        let store = try store(SavedState(rooms: [lounge]))
        let backup = try store.backup()
        let host = try await launch(store, runner: runner, services: services(broadcast: gate))
        XCTAssertFalse(host.anythingRunning)
        XCTAssertFalse(host.canRestore)
        host.restore(from: .backup(backup))
        XCTAssertEqual(host.archive.rooms.map(\.id), [lounge.id])
        XCTAssertTrue(reports.isEmpty)
        XCTAssertEqual(try store.load().rooms.map(\.id), [lounge.id])

        gate.showInProgress = false
        XCTAssertTrue(host.canRestore)
    }

    func testARestoreWaitsWhileAMemberIsProposingMemories() async throws {
        let topic = Conversation(agent: .codex, messages: [ChatMessage(role: .assistant, body: "An earlier answer")])
        let store = try store(SavedState(conversations: [topic]))
        let host = try await launch(store, runner: runner, services: services())
        defer { runner.requests.forEach { runner.release($0.id) } }
        XCTAssertTrue(host.canRestore)
        let proposal = try await startRequest { host.memberLife.proposeMemories(topicID: topic.id) }
        XCTAssertEqual(host.memberLife.proposingMemory, [topic.id])
        // Nothing else runs, so only the proposal keeps the restore out; stop-all leaves it alone.
        XCTAssertFalse(host.anythingRunning)
        XCTAssertFalse(host.canRestore)

        runner.release(proposal)
        try await wait { host.memberLife.proposingMemory.isEmpty }
        XCTAssertTrue(host.canRestore)
    }

    private final class WriteGate: StateProtector {
        var refusesWrite = false
        var attempts = 0
        private let key = BackupTestProtector()
        func seal(_ plaintext: Data) throws -> Data {
            // Count account writes independently of private staging receipts.
            if (try? JSONDecoder().decode(SavedState.self, from: plaintext)) != nil { attempts += 1 }
            if refusesWrite { throw CocoaError(.fileWriteNoPermission) }
            return try key.seal(plaintext)
        }
        func open(_ ciphertext: Data) throws -> Data { try key.open(ciphertext) }
    }

    private func pendingRoom(_ host: WorkstationHost, _ text: String = "owner-pending") throws -> UUID {
        let id = try XCTUnwrap(host.commands.create(title: "Pending", goal: "Wait", folder: root.path,
                                                    commander: .claude, members: [], budgetLimit: 3))
        host.commands.send(id, text)
        XCTAssertFalse(host.anythingRunning)
        XCTAssertTrue(host.commands.room(id)?.entries.contains { $0.body == text } == true)
        return id
    }

    private func commandIsSaved(_ state: SavedState, _ id: UUID, _ text: String = "owner-pending") -> Bool {
        state.commandRooms.rooms.contains { $0.id == id && $0.entries.contains { $0.body == text } }
    }

    func testQuitSavesTheLastCommandMessageWithoutAnEditorAndWithoutAnExtraWrite() async throws {
        let gate = WriteGate()
        let disk = try LocalStateStore(root: stateRoot, protector: gate)
        let host = try await launch(disk, runner: runner, services: services())
        let id = try pendingRoom(host)
        XCTAssertFalse(commandIsSaved(try disk.load(), id))
        let attempts = gate.attempts
        XCTAssertNil(host.quitReason)
        XCTAssertEqual(gate.attempts, attempts)
        XCTAssertNil(host.prepareToQuit())
        XCTAssertTrue(commandIsSaved(try disk.load(), id))
        XCTAssertEqual(gate.attempts, attempts + 1)
        XCTAssertNil(host.prepareToQuit())
        host.backup()
        XCTAssertEqual(gate.attempts, attempts + 1)
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testQuitCoalescesTheDeskAndCommandsAndKeepsFailureUntilRetry() async throws {
        let gate = WriteGate(), clock = DraftTestClock()
        let disk = try LocalStateStore(root: stateRoot, protector: gate)
        try disk.save(SavedState(conversations: [Conversation(agent: .claude, draft: "before")]))
        let host = try await launch(disk, runner: runner, services: services(scheduler: clock))
        let id = try pendingRoom(host)
        host.setDraft("also pending", for: .claude)
        host.draftChanged(.claude)
        let attempts = gate.attempts
        gate.refusesWrite = true
        XCTAssertEqual(host.prepareToQuit(), .saveFailed)
        XCTAssertEqual(gate.attempts, attempts + 1)
        XCTAssertFalse(clock.hasPendingSave)
        XCTAssertFalse(commandIsSaved(try disk.load(), id))
        gate.refusesWrite = false
        XCTAssertNil(host.prepareToQuit())
        let saved = try disk.load()
        XCTAssertTrue(commandIsSaved(saved, id))
        XCTAssertEqual(saved.conversations.first { $0.agent == .claude }?.draft, "also pending")
        XCTAssertEqual(gate.attempts, attempts + 2)
    }

    func testManualBackupFlushesCommandEditsWithoutCancellingTheDeskTimer() async throws {
        let clock = DraftTestClock()
        let disk = try store(SavedState(conversations: [Conversation(agent: .claude, draft: "before")]))
        let host = try await launch(disk, runner: runner, services: services(scheduler: clock))
        let id = try pendingRoom(host)
        host.setDraft("new draft", for: .claude)
        host.draftChanged(.claude)
        host.backup()
        let file = try XCTUnwrap(disk.backups().first)
        let reader = try LocalStateStore(root: root.appendingPathComponent("reader"), protector: BackupTestProtector())
        let copy = try reader.restore(from: file.url)
        XCTAssertTrue(commandIsSaved(copy, id))
        XCTAssertTrue(commandIsSaved(try disk.load(), id))
        XCTAssertEqual(copy.conversations.first { $0.agent == .claude }?.draft, "new draft")
        XCTAssertTrue(clock.hasPendingSave)
        clock.fire()
        XCTAssertTrue(commandIsSaved(try disk.load(), id))
    }

    func testCommandExportIncludesImmediateChangesAndRescuesAFailedWrite() async throws {
        let gate = WriteGate()
        let disk = try LocalStateStore(root: stateRoot, protector: gate, exportCrypto: fixtureExportCrypto)
        let host = try await launch(disk, runner: runner, services: services())
        let id = try pendingRoom(host)
        let file = root.appendingPathComponent("rescue.airoomexport")
        let key = "fixture-only"
        XCTAssertTrue(host.desk.backups.exportPortable(to: file, password: key))
        XCTAssertTrue(commandIsSaved(try disk.openPortable(file, password: key).state, id))
        XCTAssertTrue(commandIsSaved(try disk.load(), id))
        host.commands.setBudget(id, limit: 9)
        gate.refusesWrite = true
        XCTAssertTrue(host.desk.backups.exportPortable(to: file, password: key))
        XCTAssertEqual(try disk.openPortable(file, password: key).state.commandRooms.rooms.first?.budget.limit, 9)
        XCTAssertEqual(try disk.load().commandRooms.rooms.first?.budget.limit, 3)
        XCTAssertEqual(host.quitReason, .saveFailed)
        gate.refusesWrite = false
        XCTAssertNil(host.prepareToQuit())
        XCTAssertEqual(try disk.load().commandRooms.rooms.first?.budget.limit, 9)
    }

    func testRestoreProtectsPendingCommandEntriesBeforeReplacingTheArchive() async throws {
        let disk = try store(SavedState())
        let file = try disk.backup()
        let host = try await launch(disk, runner: runner, services: services())
        let id = try pendingRoom(host)
        host.restore(from: .backup(file))
        XCTAssertNil(host.commands.room(id))
        let before = try XCTUnwrap(disk.backups().first { $0.beforeRestore && !$0.unverified })
        let reader = try LocalStateStore(root: root.appendingPathComponent("safety"), protector: BackupTestProtector())
        XCTAssertTrue(commandIsSaved(try reader.restore(from: before.url), id))
        XCTAssertFalse(commandIsSaved(try disk.load(), id))
    }

    func testCorruptStateSurvivesCommandFlushQuitAndThePendingRestoreQuestion() async throws {
        let disk = try store(SavedState())
        let other = try disk.backup()
        let host = try await launch(disk, runner: runner, services: services())
        let id = try pendingRoom(host)
        let file = stateRoot.appendingPathComponent("state.aesgcm")
        let broken = Data("synthetic-broken".utf8)
        try broken.write(to: file)
        host.restore(from: .backup(other))
        let unverified = try XCTUnwrap(host.unverifiedCopy)
        XCTAssertEqual(try Data(contentsOf: unverified), broken)
        XCTAssertNotNil(host.prepareToQuit())
        host.backup()
        XCTAssertFalse(host.desk.backups.exportPortable(to: root.appendingPathComponent("none"), password: "fixture-only"))
        XCTAssertEqual(try Data(contentsOf: file), broken)
        host.confirmRestore()
        let saved = try XCTUnwrap(disk.backups().first { $0.beforeRestore && !$0.unverified })
        let reader = try LocalStateStore(root: root.appendingPathComponent("safe"), protector: BackupTestProtector())
        XCTAssertTrue(commandIsSaved(try reader.restore(from: saved.url), id))
        XCTAssertEqual(try Data(contentsOf: unverified), broken)
    }

    func testQuitRecoversAnUnflushedCommandAfterDamageToTheLoadedFile() async throws {
        let disk = try store(SavedState(conversations: [Conversation(agent: .claude, draft: "already saved")]))
        let host = try await launch(disk, runner: runner, services: services())
        let id = try pendingRoom(host)
        let file = stateRoot.appendingPathComponent("state.aesgcm")
        try Data("unreadable-before-quit".utf8).write(to: file)
        XCTAssertNil(host.prepareToQuit())
        let saved = try disk.load()
        XCTAssertTrue(commandIsSaved(saved, id))
        XCTAssertEqual(saved.conversations.first { $0.agent == .claude }?.draft, "already saved")
    }

    func testQuitRecoversAPendingDraftAfterDamageToTheLoadedFile() async throws {
        let clock = DraftTestClock()
        let disk = try store(SavedState(conversations: [Conversation(agent: .claude, draft: "old")]))
        let host = try await launch(disk, runner: runner, services: services(scheduler: clock))
        try Data("broken".utf8).write(to: stateRoot.appendingPathComponent("state.aesgcm"))
        host.setDraft("last keystroke", for: .claude)
        host.draftChanged(.claude)
        XCTAssertTrue(clock.hasPendingSave)
        XCTAssertNil(host.prepareToQuit())
        XCTAssertFalse(clock.hasPendingSave)
        XCTAssertEqual(try disk.load().conversations.first { $0.agent == .claude }?.draft, "last keystroke")
    }

    func testQuitRetriesAFailedSaveAfterDamageToTheLoadedFileWithoutAnotherEdit() async throws {
        let gate = WriteGate(), clock = DraftTestClock()
        let disk = try LocalStateStore(root: stateRoot, protector: gate)
        try disk.save(SavedState(conversations: [Conversation(agent: .claude, draft: "old")]))
        let host = try await launch(disk, runner: runner, services: services(scheduler: clock))
        host.setDraft("retry me", for: .claude)
        host.draftChanged(.claude)
        gate.refusesWrite = true
        clock.fire()
        XCTAssertEqual(host.quitReason, .saveFailed)
        XCTAssertFalse(clock.hasPendingSave)
        try Data("broken".utf8).write(to: stateRoot.appendingPathComponent("state.aesgcm"))
        let attempts = gate.attempts
        gate.refusesWrite = false
        XCTAssertNil(host.prepareToQuit())
        XCTAssertEqual(try disk.load().conversations.first { $0.agent == .claude }?.draft, "retry me")
        XCTAssertNil(host.prepareToQuit())
        XCTAssertEqual(gate.attempts, attempts + 1)
    }

    func testBackupAndExportLeaveADamagedFileAloneUntilActualQuit() async throws {
        let disk = try LocalStateStore(root: stateRoot, protector: BackupTestProtector(), exportCrypto: fixtureExportCrypto)
        let host = try await launch(disk, runner: runner, services: services())
        let id = try pendingRoom(host)
        let file = stateRoot.appendingPathComponent("state.aesgcm")
        let output = root.appendingPathComponent("protected.airoomexport")
        let broken = Data("unreadable-before-copy".utf8)
        try broken.write(to: file)
        host.backup()
        XCTAssertTrue(disk.backups().isEmpty)
        XCTAssertEqual(host.quitReason, .saveFailed)
        XCTAssertEqual(try Data(contentsOf: file), broken)
        XCTAssertFalse(host.desk.backups.exportPortable(to: output, password: "fixture-only"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(try Data(contentsOf: file), broken)
        XCTAssertNil(host.prepareToQuit())
        XCTAssertTrue(commandIsSaved(try disk.load(), id))
    }

    func testRescueCopiesAfterAFailedSaveKeepTheCommandTimerAlive() async throws {
        let gate = WriteGate(), clock = DraftTestClock()
        let disk = try LocalStateStore(root: stateRoot, protector: gate, exportCrypto: fixtureExportCrypto)
        try disk.save(SavedState(conversations: [Conversation(agent: .claude, draft: "old")]))
        let host = try await launch(disk, runner: runner, services: services(scheduler: clock))
        let id = try XCTUnwrap(host.commands.create(title: "Timer", goal: "Wait", folder: root.path,
                                                    commander: .claude, members: [], budgetLimit: 3))
        host.setDraft("unsaved", for: .claude)
        host.draftChanged(.claude)
        gate.refusesWrite = true
        clock.fire()
        XCTAssertEqual(host.quitReason, .saveFailed)
        gate.refusesWrite = false
        host.commands.send(id, "after failure")
        let file = root.appendingPathComponent("rescue.airoomexport")
        host.backup()
        let reader = try LocalStateStore(root: root.appendingPathComponent("reader"), protector: BackupTestProtector())
        let copy = try reader.restore(from: XCTUnwrap(disk.backups().first).url)
        XCTAssertTrue(commandIsSaved(copy, id, "after failure"))
        XCTAssertTrue(host.desk.backups.exportPortable(to: file, password: "fixture-only"))
        let exported = try disk.openPortable(file, password: "fixture-only").state
        XCTAssertTrue(commandIsSaved(exported, id, "after failure"))
        XCTAssertEqual(host.quitReason, .saveFailed)
        XCTAssertFalse(commandIsSaved(try disk.load(), id, "after failure"))
        let attempts = gate.attempts
        // Neither another edit nor a quit may be needed to recover.
        try await wait { host.quitReason == nil }
        let saved = try disk.load()
        XCTAssertTrue(commandIsSaved(saved, id, "after failure"))
        XCTAssertEqual(saved.conversations.first { $0.agent == .claude }?.draft, "unsaved")
        XCTAssertEqual(gate.attempts, attempts + 1)
    }

    func testFailedSaveWarnsUntilARealRetrySucceeds() async throws {
        let gate = WriteGate(), clock = DraftTestClock()
        let store = try LocalStateStore(root: stateRoot, protector: gate)
        try store.save(SavedState(conversations: [Conversation(agent: .claude, draft: "on disk")]))
        let host = try await launch(store, runner: runner, services: services(scheduler: clock))
        gate.refusesWrite = true
        var failures: Int { reports.filter { if case .saveFailed = $0 { return true }; return false }.count }
        let before = failures
        host.setDraft("unsaved", for: .claude)
        host.draftChanged(.claude)
        clock.fire()
        XCTAssertEqual(failures, before + 1, "an ordinary timer failure must be reported")
        XCTAssertEqual(host.storage, .saved, "the store must still accept retries")
        let attempts = gate.attempts
        XCTAssertEqual(host.quitReason, .saveFailed)
        XCTAssertEqual(gate.attempts, attempts)
        XCTAssertEqual(host.prepareToQuit(), .saveFailed)
        XCTAssertEqual(gate.attempts, attempts + 1)
        XCTAssertEqual(failures, before + 1, "a quit retry must not post a second notice")
        XCTAssertEqual(host.draft(for: .claude), "unsaved")
        XCTAssertEqual(try store.load().conversations.first?.draft, "on disk")
        gate.refusesWrite = false
        host.backup()
        XCTAssertEqual(host.quitReason, .saveFailed, "copying the old file is not saving the edits")
        XCTAssertNil(host.prepareToQuit(), "retry without a new edit once the disk is writable")
        XCTAssertEqual(try store.load().conversations.first?.draft, "unsaved")
        let successful = gate.attempts
        XCTAssertNil(host.prepareToQuit())
        XCTAssertEqual(gate.attempts, successful)
        gate.refusesWrite = true
        host.setDraft("pending", for: .claude)
        host.draftChanged(.claude)
        XCTAssertEqual(host.prepareToQuit(), .saveFailed)
        XCTAssertEqual(gate.attempts, successful + 1, "a failed drain must not be retried in the same request")
        XCTAssertEqual(failures, before + 1, "draining a new draft must only show the quit warning")
        XCTAssertEqual(host.draft(for: .claude), "pending")
        XCTAssertEqual(try store.load().conversations.first?.draft, "unsaved")
        host.setDraft("after cancel", for: .claude)
        host.draftChanged(.claude)
        clock.fire()
        XCTAssertEqual(failures, before + 2, "a later edit must still report a failed timer save")
        gate.refusesWrite = false
        host.setDraft("retried", for: .claude)
        host.draftChanged(.claude)
        clock.fire()
        XCTAssertNil(host.quitReason)
        XCTAssertEqual(try store.load().conversations.first?.draft, "retried")

        // A failed save and a newer pending edit coexist. The retry must drain
        // the edit even though lastSaveFailed alone already requires a write.
        gate.refusesWrite = true
        host.setDraft("seed", for: .claude)
        host.draftChanged(.claude)
        clock.fire()
        XCTAssertEqual(host.quitReason, .saveFailed)
        gate.refusesWrite = false
        host.setDraft("seedk", for: .claude)
        host.draftChanged(.claude)
        XCTAssertTrue(clock.hasPendingSave)
        let beforeRetry = gate.attempts
        XCTAssertNil(host.prepareToQuit())
        XCTAssertEqual(gate.attempts, beforeRetry + 1)
        XCTAssertFalse(clock.hasPendingSave)
        XCTAssertEqual(try store.load().conversations.first?.draft, "seedk")
    }

    func testImmediateQuitDrainsBothComposersButReadingReasonDoesNotWrite() async throws {
        let clock = DraftTestClock()
        let store = try store(SavedState(conversations: [Conversation(agent: .claude), Conversation(agent: .codex)]))
        let host = try await launch(store, runner: runner, services: services(scheduler: clock))
        for agent in [MemberID.claude, .codex] {
            host.setDraft(agent.rawValue, for: agent)
            host.draftChanged(agent)
        }
        XCTAssertNil(host.quitReason)
        XCTAssertTrue(clock.hasPendingSave)
        XCTAssertTrue(try store.load().conversations.allSatisfy { $0.draft.isEmpty })
        XCTAssertNil(host.prepareToQuit())
        XCTAssertFalse(clock.hasPendingSave)
        XCTAssertEqual(try store.load().conversations.map(\.draft), [MemberID.claude.rawValue, MemberID.codex.rawValue])
    }

    func testOnlyLiveWritesChangeTheFailureFlagAndRestoreTakesPrecedence() throws {
        let gate = WriteGate()
        let store = try LocalStateStore(root: stateRoot, protector: gate)
        let state = ArchiveState(persistence: store, runner: runner)
        state.acceptLoadedState(SavedState())
        let other = SavedState(settings: NativeSettings(userName: "candidate"))
        gate.refusesWrite = true
        XCTAssertThrowsError(try state.saveArchive(other))
        XCTAssertFalse(state.lastSaveFailed)
        XCTAssertThrowsError(try state.saveArchive())
        XCTAssertTrue(state.lastSaveFailed)
        gate.refusesWrite = false
        try state.saveArchive(other)
        XCTAssertTrue(state.lastSaveFailed)
        state.storageAvailable = false
        let blocked = gate.attempts
        let drafts = ChatDraftBook(state: state) { _ in ("", []) }
        state.saveBeforeQuit(drafts)
        XCTAssertEqual(gate.attempts, blocked)
        XCTAssertTrue(state.lastSaveFailed)
        XCTAssertEqual(state.quitReason(restoreQuestionPending: true), .restoreQuestion)
        state.memoryOnly = true
        XCTAssertEqual(state.quitReason(restoreQuestionPending: false), .memoryOnly)
        state.acceptLoadedState(try store.load())
        XCTAssertFalse(state.lastSaveFailed)
        XCTAssertNil(state.quitReason(restoreQuestionPending: false))
    }

    /// The answer is about this save. An earlier one that worked says nothing when this one failed or never reached the disk.
    func testAConfirmedSaveIsAboutThatSaveOnly() throws {
        let gate = WriteGate()
        let store = try LocalStateStore(root: stateRoot, protector: gate)
        let state = ArchiveState(persistence: store, runner: runner)
        func confirm(_ name: String) -> Bool {
            state.archive.settings.userName = name
            return state.persistConfirmed()
        }
        XCTAssertFalse(confirm("not loaded yet"))
        state.acceptLoadedState(SavedState())
        XCTAssertTrue(confirm("first"))
        XCTAssertEqual(try store.load().settings.userName, "first")
        gate.refusesWrite = true
        XCTAssertFalse(confirm("refused"))
        gate.refusesWrite = false
        XCTAssertTrue(confirm("second"))
        state.storageAvailable = false
        XCTAssertFalse(state.lastSaveFailed)
        XCTAssertFalse(confirm("not written"))
        XCTAssertEqual(try store.load().settings.userName, "second")
        XCTAssertFalse(ArchiveState(persistence: nil, runner: runner).persistConfirmed())
    }

    func testHeadlessQuitSeesFailureDuringFlushAndCanRetry() async throws {
        let gate = WriteGate(), clock = DraftTestClock()
        let store = try LocalStateStore(root: stateRoot, protector: gate)
        try store.save(SavedState(conversations: [Conversation(agent: .claude, draft: "old")]))
        var failures = 0
        let desk = HeadlessDeskHost(store: store, runner: runner, scheduler: clock, report: {
            if case .saveFailed = $0 { failures += 1 }
        })
        try await wait { desk.isLoaded }
        gate.refusesWrite = true
        desk.setDraft("lost without guard", for: .claude)
        desk.draftChanged(.claude)
        XCTAssertEqual(desk.prepareToQuit(), .saveFailed)
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(desk.prepareToQuit(), .saveFailed)
        XCTAssertEqual(failures, 0)
        XCTAssertFalse(clock.hasPendingSave)
        XCTAssertEqual(try store.load().conversations.first?.draft, "old")
        gate.refusesWrite = false
        XCTAssertNil(desk.prepareToQuit())
        XCTAssertEqual(try store.load().conversations.first?.draft, "lost without guard")
        desk.setDraft("newest", for: .claude)
        desk.draftChanged(.claude)
        XCTAssertNil(desk.prepareToQuit())
        XCTAssertEqual(try store.load().conversations.first?.draft, "newest")

        // A failed save and a newer pending edit coexist. The retry must drain
        // the edit even though lastSaveFailed alone already requires a write.
        gate.refusesWrite = true
        desk.setDraft("seed", for: .claude)
        desk.draftChanged(.claude)
        clock.fire()
        XCTAssertEqual(desk.quitReason, .saveFailed)
        gate.refusesWrite = false
        desk.setDraft("seedk", for: .claude)
        desk.draftChanged(.claude)
        XCTAssertTrue(clock.hasPendingSave)
        let beforeRetry = gate.attempts
        XCTAssertNil(desk.prepareToQuit())
        XCTAssertEqual(gate.attempts, beforeRetry + 1)
        XCTAssertFalse(clock.hasPendingSave)
        XCTAssertEqual(try store.load().conversations.first?.draft, "seedk")
    }

    func testCancelledRestoreKeepsEditsInMemoryAndEndingThenNeedsConfirmation() async throws {
        let clock = DraftTestClock()
        let store = try LocalStateStore(root: stateRoot, protector: BackupTestProtector())
        func save(_ draft: String) throws {
            try store.save(SavedState(conversations: [Conversation(agent: .codex, draft: draft)]))
        }
        try save("first")
        let first = try store.backup()
        try save("second")
        let second = try store.backup()
        let file = stateRoot.appendingPathComponent("state.aesgcm")
        let damaged = Data("unreadable-398".utf8)
        try damaged.write(to: file)
        let host = try await launch(store, runner: runner, services: services(scheduler: clock))
        XCTAssertNotNil(host.initialLoadError)
        XCTAssertEqual(host.storage, .unavailable)
        XCTAssertTrue(host.canRestore, "a failed load still allows a restore")
        XCTAssertNil(host.quitReason)
        XCTAssertNil(host.prepareToQuit())
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        guard case .loadFailed? = reports.first else { return XCTFail("Expected the load failure") }

        host.restore(from: .backup(first))
        let copy = try XCTUnwrap(host.unverifiedCopy)
        XCTAssertEqual(host.storage, .unavailable)
        XCTAssertEqual(host.quitReason, .restoreQuestion)
        host.setDraft("blocked", for: .codex)
        XCTAssertEqual(host.draft(for: .codex), "", "nothing may change while the question waits")
        host.cancelRestore()
        XCTAssertNil(host.unverifiedCopy)
        XCTAssertEqual(host.storage, .memoryOnly)
        XCTAssertEqual(host.quitReason, .memoryOnly)
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        guard case .backup(.cancelled(let kept))? = reports.last else { return XCTFail("Expected the cancellation") }
        XCTAssertEqual(kept, copy)

        var member = try XCTUnwrap(host.member(.codex))
        let savedName = member.name
        member.name = "session-only"
        host.updateMember(member)
        XCTAssertEqual(host.member(.codex)?.name, "session-only")
        host.setDraft("temporary", for: .codex)
        host.draftChanged(.codex)
        XCTAssertFalse(clock.hasPendingSave, "a memory-only draft never schedules a save")
        XCTAssertEqual(host.prepareToQuit(), .memoryOnly)
        XCTAssertEqual(try Data(contentsOf: file), damaged)

        host.restore(from: .backup(second))
        XCTAssertNotNil(host.unverifiedCopy)
        XCTAssertEqual(host.quitReason, .restoreQuestion)
        XCTAssertEqual(host.prepareToQuit(), .restoreQuestion)
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        host.confirmRestore()
        XCTAssertNil(host.unverifiedCopy)
        XCTAssertEqual(host.storage, .saved)
        XCTAssertNil(host.quitReason)
        XCTAssertEqual(host.member(.codex)?.name, savedName)
        XCTAssertEqual(host.draft(for: .codex), "second")
        XCTAssertEqual(try Data(contentsOf: copy), damaged)
        guard case .backup(.restored(.confirmed, _, _))? = reports.last else { return XCTFail("Expected the confirmed restore") }
    }

    // MARK: Observers, members, topics, settings

    func testObserversMembersTopicsAndSettingsGoThroughTheHost() async throws {
        let old = Conversation(agent: .codex, messages: [ChatMessage(role: .user, body: "earlier")])
        let store = try store(SavedState(conversations: [old], rooms: [meeting()]))
        let host = try await launch(store, runner: runner, services: services())
        var drafts: [String] = []
        let stopObserving = host.observeWillChange { drafts.append(host.draft(for: .codex)) }
        host.setDraft("new", for: .codex)
        stopObserving()
        stopObserving()
        host.setDraft("newer", for: .codex)
        XCTAssertEqual(drafts, [""], "observers hear the previous value, then detach")
        XCTAssertEqual(host.draft(for: .codex), "newer")

        host.newTopic(for: .codex)
        let topic = try XCTUnwrap(host.activeTopic(for: .codex))
        XCTAssertNotEqual(topic.id, old.id)
        host.openTopic(old.id)
        XCTAssertEqual(host.activeTopic(for: .codex)?.id, old.id)

        let nova = try XCTUnwrap(host.addMember(template: nil, executor: .claude, name: "Nova"))
        XCTAssertEqual(host.member(nova)?.name, "Nova")
        XCTAssertTrue(host.enabledMemberIDs.contains(nova))
        host.setExecutor(.codex, for: nova)
        XCTAssertEqual(host.executor(of: nova), .codex)
        XCTAssertEqual(try store.load().members.first { $0.agent == nova }?.executor, .codex)
        host.setDraft("gone", for: nova)
        host.removeMember(nova)
        XCTAssertNil(host.member(nova))
        XCTAssertFalse(host.enabledMemberIDs.contains(nova))
        XCTAssertEqual(host.draft(for: nova), "", "a removed member's draft goes with them")

        host.preferences.setUserName("小明")
        XCTAssertEqual(try store.load().settings.userName, "小明")
        XCTAssertTrue(runner.requests.isEmpty)
    }
}
