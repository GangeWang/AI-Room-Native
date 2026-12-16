import Foundation
import XCTest
@testable import AIROOMCore

/// Saved state in memory, with a real sealed store for attachments.
@MainActor
final class SealedState: SavedStateHolding {
    var archive: SavedState
    var storageAvailable = true
    let persistence: LocalStateStore?
    private(set) var saves = 0

    init(_ archive: SavedState, root: URL) throws {
        self.archive = archive
        persistence = try LocalStateStore(root: root, protector: BackupTestProtector())
    }
    func persist() { saves += 1 }
}

@MainActor
final class DeskEngineTests: XCTestCase {
    private lazy var activity = ActivityState()
    private var busy: Set<MemberID> {
        get { activity.busyAgents }
        set { activity.busyAgents = newValue }
    }
    private var reports: [String] = []
    private var notices: [(String, String)] = []
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-desk-engine-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeEngine(_ state: SealedState, runner: any CLITaskRunning) throws -> DeskEngine {
        let desk = try DeskWorkspace(root: root.appendingPathComponent("desk", isDirectory: true), trashSnapshot: { $0 })
        return DeskEngine(state: state, services: DeskServices(
            runner: runner, workspace: root,
            activity: activity,
            report: { [unowned self] in reports.append($0) },
            notify: { [unowned self] in notices.append(($0, $1)) }), deskWorkspace: desk)
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), "Timed out waiting.", file: file, line: line)
    }

    func testSubmitRunsARoundInThePersonalFolderAndKeepsTheSession() async throws {
        var topic = Conversation(agent: .claude)
        topic.draft = "Fixture draft"
        let state = try SealedState(SavedState(conversations: [topic]), root: root)
        let runner = ScriptedRunner()
        runner.script = { _ in "FIXTURE-REPLY" }
        let engine = try makeEngine(state, runner: runner)

        XCTAssertFalse(engine.submit(String(repeating: "x", count: 30_001), attachments: [], to: .claude))
        XCTAssertEqual(reports.count, 1)
        XCTAssertTrue(engine.submit("  Fixture question  ", attachments: [], to: .claude))
        XCTAssertTrue(busy.contains(.claude))
        XCTAssertEqual(state.archive.conversations.first?.draft, "")
        XCTAssertFalse(engine.submit("Again", attachments: [], to: .claude))
        try await waitUntil { busy.isEmpty }

        let done = try XCTUnwrap(state.archive.conversations.first)
        XCTAssertEqual(done.messages.map(\.body), ["Fixture question", "FIXTURE-REPLY"])
        XCTAssertEqual(done.title, TopicNaming.title(from: "Fixture question"))
        let request = try XCTUnwrap(runner.requests.first)
        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertEqual(request.access, .stagedWrite)
        XCTAssertTrue(request.prompt.contains("Fixture question"))
        XCTAssertEqual(notices.map(\.1), ["FIXTURE-REPLY"])
        XCTAssertNotNil(engine.folderURL(for: .claude))
        XCTAssertEqual(engine.changes[done.id], [])
    }

    func testAFailedRoundIsMarkedUnconfirmedAndForgetsTheSession() async throws {
        var topic = Conversation(agent: .codex)
        topic.sessionID = "old-session"
        let state = try SealedState(SavedState(conversations: [topic]), root: root)
        let runner = ScriptedRunner()
        runner.script = { _ in throw CocoaError(.fileReadUnknown) }
        let engine = try makeEngine(state, runner: runner)

        XCTAssertTrue(engine.submit("Fixture", attachments: [], to: .codex))
        try await waitUntil { busy.isEmpty }
        let failed = try XCTUnwrap(state.archive.conversations.first)
        XCTAssertTrue(failed.messages.last?.body.hasPrefix(LocalizedUI.text("執行失敗／結果尚待確認", language: state.archive.settings.language)) == true)
        XCTAssertNil(failed.sessionID)
    }

    func testRepeatedStopKeepsTheDeskBusyUntilTheCancelledRunSettles() async throws {
        let topic = Conversation(agent: .claude)
        let state = try SealedState(SavedState(conversations: [topic]), root: root)
        let runner = DeferredDeskRunner()
        defer { runner.finish() }
        let engine = try makeEngine(state, runner: runner)
        XCTAssertTrue(engine.submit("First", attachments: [], to: .claude))
        try await waitUntil { runner.pending != nil }
        let run = try XCTUnwrap(runner.pending)
        run.progress("working")
        try await waitUntil { engine.activeTopic(for: .claude)?.messages.last?.body == "working" }
        engine.stop(agent: .claude)
        engine.stop(agent: .claude)
        XCTAssertEqual(runner.cancelled, [run.id])
        XCTAssertEqual(reports.count, 1)
        XCTAssertTrue(busy.contains(.claude))
        XCTAssertFalse(engine.newTopic(for: .claude))
        XCTAssertFalse(engine.submit("Too early", attachments: [], to: .claude))
        // A server can finish successfully after the user cancelled.
        runner.finish()
        try await waitUntil { busy.isEmpty }
        let stopped = try XCTUnwrap(engine.activeTopic(for: .claude))
        XCTAssertNil(stopped.sessionID)
        XCTAssertNotEqual(stopped.messages.last?.body, "final")
        XCTAssertEqual(notices.count, 1)
        XCTAssertFalse(notices.contains { $0.1 == "final" })
        run.progress(String(repeating: "late", count: 100))
        await Task { @MainActor in }.value
        XCTAssertEqual(engine.activeTopic(for: .claude)?.messages.last?.body, stopped.messages.last?.body)
        XCTAssertTrue(engine.newTopic(for: .claude))
        XCTAssertEqual(state.archive.conversations.first?.messages.last?.body, stopped.messages.last?.body)
        XCTAssertTrue(try XCTUnwrap(engine.activeTopic(for: .claude)).messages.isEmpty)
    }

    func testLateProgressCannotOverwriteACompletedAnswerOrTheNextRun() async throws {
        let state = try SealedState(SavedState(conversations: [Conversation(agent: .claude)]), root: root)
        let runner = DeferredDeskRunner()
        defer { runner.finish() }
        let engine = try makeEngine(state, runner: runner)
        XCTAssertTrue(engine.submit("First", attachments: [], to: .claude))
        try await waitUntil { runner.pending != nil }
        let previous = try XCTUnwrap(runner.pending)
        runner.acceptsCancellation = false
        engine.stop(agent: .claude)
        XCTAssertEqual(reports.count, 1)
        runner.finish(model: "fixture-model")
        try await waitUntil { busy.isEmpty }
        XCTAssertEqual(engine.activeTopic(for: .claude)?.messages.last?.modelUsed, "fixture-model")
        XCTAssertEqual(engine.activeTopic(for: .claude)?.sessionID, "session")
        previous.progress("late progress after completion")
        await Task { @MainActor in }.value
        XCTAssertEqual(engine.activeTopic(for: .claude)?.messages.last?.body, "final")
        XCTAssertTrue(engine.submit("Second", attachments: [], to: .claude))
        try await waitUntil { runner.pending != nil }
        let current = try XCTUnwrap(runner.pending)
        XCTAssertNotEqual(current.id, previous.id)
        previous.progress("even longer progress from the first request")
        current.progress("current progress")
        try await waitUntil { engine.activeTopic(for: .claude)?.messages.last?.body == "current progress" }
        runner.finish()
        try await waitUntil { busy.isEmpty }
        XCTAssertEqual(engine.activeTopic(for: .claude)?.messages.map(\.body), ["First", "final", "Second", "final"])
    }

    func testAReplyCannotFollowItsMessageIDIntoAReplacementTopic() async throws {
        let state = try SealedState(SavedState(conversations: [Conversation(agent: .claude)]), root: root)
        let runner = DeferredDeskRunner()
        defer { runner.finish() }
        let engine = try makeEngine(state, runner: runner)
        XCTAssertTrue(engine.submit("First", attachments: [], to: .claude))
        try await waitUntil { runner.pending != nil }
        XCTAssertFalse(engine.newTopic(for: .claude))

        // The UI blocks switching while busy. Replace only the topic ID in the fixture
        // so the run, member and reply IDs still match and cannot mask a missing topic check.
        let original = try XCTUnwrap(engine.activeTopic(for: .claude))
        state.archive.conversations[0].id = UUID()
        let replacement = try XCTUnwrap(engine.activeTopic(for: .claude))
        XCTAssertNotEqual(original.id, replacement.id)
        XCTAssertEqual(original.messages.last?.id, replacement.messages.last?.id)
        runner.finish(model: "late-model")
        try await waitUntil { busy.isEmpty }
        XCTAssertEqual(engine.activeTopic(for: .claude), replacement)
    }

    func testSuspendedDeskRejectsTopicChangesAndDoesNotCreatePersonalDirectories() throws {
        let current = Conversation(agent: .claude, messages: [ChatMessage(role: .user, body: "Original")])
        let archived = Conversation(agent: .claude, archived: true)
        let state = InMemoryState(SavedState(conversations: [current, archived]))
        let runner = ScriptedRunner()
        let workspace = try DeskWorkspace(root: root.appendingPathComponent("desk"), trashSnapshot: { $0 })
        let engine = DeskEngine(state: state, services: DeskServices(
            runner: runner, workspace: root, activity: activity, report: { _ in }, notify: { _, _ in }),
            deskWorkspace: workspace)
        let original = state.archive
        state.storageAvailable = false
        engine.renameTopic(current.id, title: "Changed")
        engine.setTopicModel(.claude, model: "other", choices: [])
        engine.setTopicEffort(.claude, effort: "high")
        XCTAssertFalse(engine.newTopic(for: .claude))
        XCTAssertNil(engine.openTopic(archived.id))
        XCTAssertTrue(state.archive == original)
        for memory in [false, true] {
            state.memoryOnly = memory
            XCTAssertNil(engine.folderURL(for: .claude))
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("desk/members").path))
            engine.setTopicFolder(.claude, to: root)
            XCTAssertTrue(state.archive == original)
            XCTAssertEqual(state.saves, 0)
        }
        engine.renameTopic(current.id, title: "Memory")
        engine.setTopicModel(.claude, model: "other", choices: [])
        engine.setTopicEffort(.claude, effort: "high")
        XCTAssertEqual(engine.activeTopic(for: .claude)?.title, "Memory")
        XCTAssertEqual(engine.activeTopic(for: .claude)?.model, "other")
        XCTAssertEqual(engine.activeTopic(for: .claude)?.effort, "high")
        XCTAssertTrue(engine.newTopic(for: .claude))
        XCTAssertEqual(engine.openTopic(archived.id), .claude)
        state.storageAvailable = true
        XCTAssertNotNil(engine.folderURL(for: .claude))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("desk/members").path))
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testDeskWritesToLastOpenTopicAndReopeningChangesTheTarget() throws {
        let first = Conversation(agent: .claude, draft: "first")
        let current = Conversation(agent: .claude, updatedAt: Date(timeIntervalSince1970: 1), draft: "current")
        let other = Conversation(agent: .codex)
        let closed = Conversation(agent: .claude, archived: true)
        let state = try SealedState(SavedState(conversations: [first, current, other, closed]), root: root)
        let engine = try makeEngine(state, runner: ScriptedRunner())
        XCTAssertEqual(engine.activeTopic(for: .claude)?.id, current.id)
        engine.setTopicEffort(.claude, effort: "high")
        XCTAssertEqual(state.archive.conversations.map(\.effort), ["", "high", "", ""])
        XCTAssertEqual(engine.openTopic(closed.id), .claude)
        XCTAssertEqual(engine.activeTopic(for: .claude)?.id, closed.id)
        XCTAssertEqual(state.archive.conversations.map(\.archived), [false, true, false, false])
        XCTAssertEqual(engine.activeTopic(for: .codex)?.id, other.id)
    }

    func testNewTopicReusesAnEmptyTopicAndReopeningArchivesTheCurrentOne() throws {
        let old = Conversation(agent: .claude, messages: [ChatMessage(role: .user, body: "Old")])
        let state = try SealedState(SavedState(conversations: [old]), root: root)
        let engine = try makeEngine(state, runner: ScriptedRunner())

        XCTAssertTrue(engine.newTopic(for: .claude))
        XCTAssertEqual(state.archive.conversations.count, 2)
        XCTAssertTrue(state.archive.conversations[0].archived)
        XCTAssertFalse(engine.newTopic(for: .claude))
        XCTAssertEqual(state.archive.conversations.count, 2)

        XCTAssertEqual(engine.openTopic(old.id), .claude)
        XCTAssertEqual(state.archive.conversations.map(\.id), [old.id])
        XCTAssertFalse(state.archive.conversations[0].archived)
        XCTAssertNil(engine.openTopic(old.id))

        busy = [.claude]
        XCTAssertFalse(engine.newTopic(for: .claude))
    }
}

/// Keeps completion independent of cancellation, so the test can deliver an out-of-order frame.
private final class DeferredDeskRunner: CLITaskRunning {
    struct Pending {
        let id: UUID
        let progress: (String) -> Void
        let completion: CheckedContinuation<CLIRunResult, Never>
    }
    private let lock = NSLock()
    private var request: Pending?
    var pending: Pending? { lock.withLock { request } }
    // Both cancel and its assertions run synchronously on the desk's main actor.
    private(set) var cancelled: [UUID] = []
    var acceptsCancellation = true

    func modelChoice(for agent: MemberID) -> (model: String, effort: String) { ("", "") }
    func reserve(_ id: UUID) {}
    func cancel(id: UUID) -> Bool {
        cancelled.append(id)
        return acceptsCancellation
    }

    func runDetailed(id: UUID, agent: MemberID, prompt: String, settings: NativeSettings,
                     fallbackWorkspace: URL, access: ExecutionAccess, options: CLIRunOptions,
                     onUpdate: @escaping (String) -> Void) async throws -> CLIRunResult {
        await withCheckedContinuation { completion in
            lock.withLock { request = Pending(id: id, progress: onUpdate, completion: completion) }
        }
    }

    func finish(model: String? = nil) {
        let current = lock.withLock {
            defer { request = nil }
            return request
        }
        current?.completion.resume(returning: CLIRunResult(text: "final", model: model, sessionID: "session"))
    }
}
