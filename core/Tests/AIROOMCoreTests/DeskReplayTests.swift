import Foundation
import XCTest
import AIROOMCore

// AIROOMNativeTests supplies the Mac adapter. AIROOMCoreTests runs the same assertions
// against both HeadlessDeskHost and WorkstationHost, including on Linux. A symlink
// would not survive a Windows checkout, and depending on another test target runs its tests twice,
// so ArchitectureBudgetTests keeps the two copies byte-identical. Neither path records or updates
// the expected results.
private typealias Checkpoint = [String: String]

struct ReplayProtector: StateProtector {
    // These synthetic archives need to distinguish the damaged file. No Keychain or user data.
    func seal(_ plaintext: Data) throws -> Data { Data([0x47, 0x39]) + plaintext }
    func open(_ ciphertext: Data) throws -> Data {
        guard ciphertext.starts(with: [0x47, 0x39]) else { throw StateProtectionError.invalidCiphertext }
        return Data(ciphertext.dropFirst(2))
    }
}

@MainActor
private final class ReplayClock: DraftSaveScheduling {
    private var now = 0
    private var pending: (deadline: Int, save: @MainActor () -> Void)?

    func replace(after milliseconds: Int, _ save: @escaping @MainActor () -> Void) {
        pending = (now + milliseconds, save)
    }

    func cancel() { pending = nil }

    func advance(by milliseconds: Int) {
        now += milliseconds
        guard let work = pending, work.deadline <= now else { return }
        pending = nil
        work.save()
    }
}

typealias ReplayHostFactory = @MainActor (LocalStateStore, FakeCLIRunner, any DraftSaveScheduling) -> DeskReplayHost

@MainActor
private final class Replay {
    private let topic = UUID(uuidString: "00000000-0000-0000-0000-000000000279")!
    private let damage = Data("damaged-279".utf8)
    private let store: LocalStateStore
    private let file: URL
    let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "answer-279")), waitsForRelease: true)])
    let clock = ReplayClock()
    let host: DeskReplayHost
    let backup: URL

    init(root: URL, damaged: Bool, rooms: [TeamRoom], makeHost: ReplayHostFactory) throws {
        store = try LocalStateStore(root: root, protector: ReplayProtector())
        file = root.appendingPathComponent("state.aesgcm")
        var member = MemberCard(id: UUID(uuidString: "00000000-0000-0000-0000-000000000227")!, agent: .claude)
        member.name = "Tea"
        let conversation = Conversation(id: topic, agent: .claude, updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                                        draft: "initial")
        try store.save(SavedState(conversations: [conversation], members: [member], rooms: rooms))
        backup = try store.backup()
        if damaged { try damage.write(to: file) }
        host = makeHost(store, runner, clock)
    }

    func savedTopic() throws -> Conversation {
        try XCTUnwrap(store.load().conversations.first { $0.id == topic })
    }

    func savedSettings() throws -> NativeSettings { try store.load().settings }
    func savedRooms() throws -> [TeamRoom] { try store.load().rooms }

    func capture(_ scenario: String, _ action: String) throws -> Checkpoint {
        let bytes = try Data(contentsOf: file)
        let disk = bytes == damage ? nil : try store.load()
        let saved = disk?.conversations.first { $0.id == topic }
        let messages = saved?.messages ?? []
        let draft = host.draft
        let storage: String
        switch host.status {
        case .saved: storage = "saved"
        case .unavailable: storage = "unavailable"
        case .memoryOnly: storage = "memoryOnly"
        }
        let calls = runner.requests
        return [
            "case": scenario, "action": action, "storage": storage,
            "pending": String(host.pending), "busy": String(host.busy), "canRestore": String(host.canRestore),
            "draft": draft.count > 40 ? "length=\(draft.count)" : draft,
            "name": host.member?.name ?? "-", "disk": disk == nil ? "identical damaged bytes" : "decoded",
            "diskName": disk?.members.first { $0.agent == .claude }?.name ?? "-",
            "savedDraft": saved?.draft ?? "-", "topic": saved == nil ? "-" : "same-id",
            "messages": String(messages.count),
            "sent": String(messages.contains { $0.role == .user && $0.body == "T-279" }),
            "answer": String(messages.contains { $0.role == .assistant && $0.body == "answer-279" }),
            "calls": String(calls.count), "cancels": String(runner.cancellations.count),
            "cliInput": String(calls.contains { $0.agent == .claude && $0.prompt.contains("T-279") })
        ]
    }
}

@MainActor
final class DeskReplayTests: XCTestCase {
    private var scenarios: DeskReplayScenarios {
        DeskReplayScenarios(test: self, makeHost: DeskReplayHost.init)
    }

    func testLaunchAndRestoreCreateARoomOnlyForAnEmptyArchive() async throws {
        try await scenarios.checkLaunchAndRestoreCreateARoomOnlyForAnEmptyArchive()
    }

    func testSettingsEditsReachTheArchiveWithoutStartingARequest() async throws {
        try await scenarios.checkSettingsEditsReachTheArchiveWithoutStartingARequest()
    }

    func testRecordedDeskAndRecovery() async throws {
        try await scenarios.checkRecordedDeskAndRecovery()
    }

    func testRestoreDoesNotReplaceARunningDeskOrCancelItsRequest() async throws {
        try await scenarios.checkRestoreDoesNotReplaceARunningDeskOrCancelItsRequest()
    }

    func testDraftTimerReplacesAndCancelsPendingSaves() async throws {
        try await scenarios.checkDraftTimerReplacesAndCancelsPendingSaves()
    }
}

/// Each XCTest suite declares its own methods for discovery and chooses only the host.
@MainActor
struct DeskReplayScenarios {
    let test: XCTestCase
    let makeHost: ReplayHostFactory

    private final class Listener {
        var names: [String] = []
    }

    private final class Lifetime {
        weak var listener: Listener?
    }

    private enum Failure: Error { case timeout }

    // Only bound the wait for a task to be scheduled. The fixture controls reply and draft timing.
    func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            if ContinuousClock.now >= deadline { throw Failure.timeout }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func start(damaged: Bool = false, rooms: [TeamRoom] = [TeamRoom()]) async throws -> Replay {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("desk-replay-\(UUID())")
        test.addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let replay = try Replay(root: root, damaged: damaged, rooms: rooms, makeHost: makeHost)
        try await waitFor { replay.host.loaded }
        return replay
    }

    func checkLaunchAndRestoreCreateARoomOnlyForAnEmptyArchive() async throws {
        let live = TeamRoom(title: "Live", participants: [.claude], isLiveRoom: true)
        let lounge = TeamRoom(title: "Lounge", participants: [.claude])
        for rooms in [[], [live], [live, lounge]] {
            let replay = try await start(rooms: rooms)
            func verifyRooms() throws {
                let saved = try replay.savedRooms()
                if rooms.isEmpty {
                    XCTAssertEqual(saved.count, 1)
                    XCTAssertTrue(try XCTUnwrap(saved.first).isLounge)
                } else {
                    XCTAssertEqual(saved.map(\.id), rooms.map(\.id))
                }
                XCTAssertTrue(replay.runner.requests.isEmpty)
            }
            try verifyRooms()
            replay.host.restore(replay.backup)
            try verifyRooms()
        }
    }

    func checkSettingsEditsReachTheArchiveWithoutStartingARequest() async throws {
        let replay = try await start()
        let preferences = replay.host.preferences
        for length in [39, 40, 41] {
            let name = String(repeating: "👩🏽‍💻", count: length)
            preferences.setUserName(name)
            XCTAssertEqual(try replay.savedSettings().userName, String(name.prefix(40)))
        }
        preferences.setWorkspacePath("/fixture/Tea table")
        preferences.setLanguage(.english)
        preferences.setCheckForUpdates(false)
        for executor in Executor.allCases {
            preferences.setExecutablePath("/fixture/" + executor.rawValue, for: executor)
        }
        let saved = try replay.savedSettings()
        XCTAssertEqual(saved.workspacePath, "/fixture/Tea table")
        XCTAssertEqual(saved.language, .english)
        XCTAssertFalse(saved.checkForUpdates)
        for executor in Executor.allCases {
            XCTAssertEqual(saved.configuredPath(for: executor), "/fixture/" + executor.rawValue)
        }
        XCTAssertEqual(try replay.savedTopic().draft, "initial")
        XCTAssertTrue(replay.runner.requests.isEmpty)
    }

    func checkRecordedDeskAndRecovery() async throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("core/Tests/Fixtures/desk-replay.json")
        let expected = try JSONDecoder().decode([Checkpoint].self, from: Data(contentsOf: fixture))
        var observed: [Checkpoint] = []
        for scenario in ["normal", "recovery", "cancel"] {
            let replay = try await start(damaged: scenario == "recovery")
            try observed.append(replay.capture(scenario, "launch"))
            if scenario == "recovery" {
                try recover(replay, into: &observed)
            } else {
                if scenario == "normal" { try editAndReject(replay, into: &observed) }
                try await send(replay, scenario: scenario, into: &observed)
            }
        }
        XCTAssertEqual(observed.count, 16)
        XCTAssertEqual(observed.count, expected.count)
        for (index, pair) in zip(observed, expected).enumerated() {
            for key in Set(pair.0.keys).union(pair.1.keys).sorted() {
                XCTAssertEqual(pair.0[key], pair.1[key],
                               "Checkpoint \(index + 1) \(pair.1["case"] ?? "?") / \(pair.1["action"] ?? "?"), \(key)")
            }
        }
    }

    private func recover(_ replay: Replay, into rows: inout [Checkpoint]) throws {
        let host = replay.host
        XCTAssertNil(host.quitReason)
        // The unreadable file produces a new roster. Use the live ID, not the backup's ID.
        var member = try XCTUnwrap(host.member)
        member.name = "blocked"
        host.edit(member)
        host.draft = "blocked"
        host.submit()
        try rows.append(replay.capture("recovery", "refuse"))
        host.restore(replay.backup)
        XCTAssertEqual(host.quitReason, .restoreQuestion)
        try rows.append(replay.capture("recovery", "restore"))
        host.cancelRestore()
        XCTAssertEqual(host.quitReason, .memoryOnly)
        member.name = "session-only"
        host.edit(member)
        host.draft = "pending"
        host.submit()
        try rows.append(replay.capture("recovery", "memory-edit"))
        host.restore(replay.backup)
        XCTAssertEqual(host.quitReason, .restoreQuestion)
        try rows.append(replay.capture("recovery", "retry"))
        host.confirmRestore()
        XCTAssertNil(host.quitReason)
        try rows.append(replay.capture("recovery", "confirm"))
    }

    private func editAndReject(_ replay: Replay, into rows: inout [Checkpoint]) throws {
        let host = replay.host
        let first = Listener()
        let lifetime = Lifetime()
        let cancelFirst = host.observeWillChange { [weak host] in
            first.names.append(host?.member?.name ?? "-")
        }
        let cancelSecond: () -> Void
        do {
            let second = Listener()
            lifetime.listener = second
            cancelSecond = host.observeWillChange { [weak host] in
                second.names.append(host?.member?.name ?? "-")
            }
        }
        var member = try XCTUnwrap(host.member)
        member.name = "new"
        host.edit(member)
        XCTAssertEqual(first.names.first, "Tea")
        XCTAssertEqual(lifetime.listener?.names.first, "Tea")
        XCTAssertEqual(host.member?.name, "new")
        let previous = first.names
        cancelFirst()
        lifetime.listener?.names.removeAll()
        member.name = "newer"
        host.edit(member)
        XCTAssertEqual(first.names, previous)
        XCTAssertEqual(lifetime.listener?.names.first, "new")
        XCTAssertEqual(host.member?.name, "newer")
        cancelSecond()
        XCTAssertNil(lifetime.listener)
        try rows.append(replay.capture("normal", "two-observers-detached"))
        let overlong = String(repeating: "茶", count: 30_001)
        host.draft = overlong
        host.submit()
        XCTAssertEqual(host.draft, overlong)
        try rows.append(replay.capture("normal", "reject-30001"))
    }

    private func send(_ replay: Replay, scenario: String, into rows: inout [Checkpoint]) async throws {
        let host = replay.host, runner = replay.runner
        defer { runner.requests.forEach { runner.release($0.id) } }
        host.draft = "T-279"
        host.submit()
        try await waitFor { !runner.requests.isEmpty }
        let request = try XCTUnwrap(runner.requests.first)
        XCTAssertEqual(request.access, .stagedWrite)
        try rows.append(replay.capture(scenario, "request"))
        host.draft = "duplicate"
        host.submit()
        try rows.append(replay.capture(scenario, "busy-reject"))
        if scenario == "normal" { runner.release(request.id) } else { host.stop() }
        try await waitFor { !host.busy }
        XCTAssertEqual(runner.cancellations, scenario == "cancel" ? [request.id] : [])
        try rows.append(replay.capture(scenario, scenario == "normal" ? "reply" : "cancel"))
    }

    func checkRestoreDoesNotReplaceARunningDeskOrCancelItsRequest() async throws {
        let replay = try await start()
        let host = replay.host
        defer { replay.runner.requests.forEach { replay.runner.release($0.id) } }
        host.draft = "T-279"
        host.submit()
        try await waitFor { replay.runner.requests.count == 1 }
        let running = try replay.savedTopic()
        XCTAssertTrue(host.busy)
        XCTAssertFalse(host.canRestore)
        host.restore(replay.backup)
        XCTAssertEqual(try replay.savedTopic(), running)
        XCTAssertFalse(host.pending)
        XCTAssertTrue(replay.runner.cancellations.isEmpty)
        let request = try XCTUnwrap(replay.runner.requests.first)
        replay.runner.release(request.id)
        try await waitFor { !host.busy }
        XCTAssertEqual(try replay.savedTopic().messages.last?.body, "answer-279")
        XCTAssertTrue(host.canRestore)
        host.restore(replay.backup)
        XCTAssertTrue(try replay.savedTopic().messages.isEmpty)
        XCTAssertEqual(host.draft, "initial")
        XCTAssertEqual(replay.runner.requests.count, 1)
    }

    func checkDraftTimerReplacesAndCancelsPendingSaves() async throws {
        let replay = try await start()
        let host = replay.host, clock = replay.clock
        host.draft = "early"
        host.draftChanged()
        clock.advance(by: 799)
        XCTAssertEqual(try replay.savedTopic().draft, "initial")
        host.draft = "latest"
        host.draftChanged()
        clock.advance(by: 799)
        XCTAssertEqual(try replay.savedTopic().draft, "initial")
        clock.advance(by: 1)
        XCTAssertEqual(try replay.savedTopic().draft, "latest")

        host.draft = "pending at restore"
        host.draftChanged()
        host.restore(replay.backup)
        XCTAssertEqual(host.draft, "initial")
        // An old timer reads the current composer, so leave an unscheduled value to catch it.
        host.draft = "not scheduled"
        clock.advance(by: 800)
        XCTAssertEqual(try replay.savedTopic().draft, "initial")
        XCTAssertTrue(replay.runner.requests.isEmpty)
    }
}
