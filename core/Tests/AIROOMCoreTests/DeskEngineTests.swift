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
    var onSave: ((SavedState) -> Void)?

    init(_ archive: SavedState, root: URL) throws {
        self.archive = archive
        persistence = try LocalStateStore(root: root, protector: BackupTestProtector())
    }
    func persist() { saves += 1; onSave?(archive) }
}

@MainActor
final class DeskEngineTests: XCTestCase {
    private lazy var activity = ActivityState()
    private var busy: Set<MemberID> {
        get { activity.busyAgents }
        set { activity.busyAgents = newValue }
    }
    private var reports: [DeskReport] = []
    private var notices: [DeskNotice] = []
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
            notify: { [unowned self] in notices.append($0) }), deskWorkspace: desk)
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), "Timed out waiting.", file: file, line: line)
    }

    func testUndoingATurnIsNotedUnderTheReply() async throws {
        var topic = Conversation(agent: .claude)
        topic.draft = "Write a file"
        let state = try SealedState(SavedState(conversations: [topic]), root: root)
        let runner = ScriptedRunner()
        runner.script = { request in
            try Data("tea".utf8).write(to: URL(fileURLWithPath: request.settings.workspacePath).appendingPathComponent("tea.txt"))
            return "FIXTURE-REPLY"
        }
        let engine = try makeEngine(state, runner: runner)
        XCTAssertTrue(engine.submit("Write a file", attachments: [], to: .claude))
        try await waitUntil { state.archive.conversations.first?.messages.last?.body == "FIXTURE-REPLY" && engine.undoable.contains(topic.id) }
        engine.undoRound(.claude, topicID: topic.id)
        XCTAssertEqual(state.archive.conversations.first?.messages.last?.body, "FIXTURE-REPLY\n\n— 已撤銷這一輪的檔案變更 —")
        XCTAssertFalse(engine.undoable.contains(topic.id))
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
        guard case .inputTooLong(limit: 30_000)? = reports.first else { return XCTFail("Expected the input limit") }
        XCTAssertTrue(engine.submit("  Fixture question  ", attachments: [], to: .claude))
        XCTAssertTrue(busy.contains(.claude))
        XCTAssertEqual(state.archive.conversations.first?.draft, "")
        XCTAssertFalse(engine.submit("Again", attachments: [], to: .claude))
        try await waitUntil { busy.isEmpty }

        let done = try XCTUnwrap(state.archive.conversations.first)
        XCTAssertEqual(done.messages.map(\.body), ["Fixture question", "FIXTURE-REPLY"])
        XCTAssertEqual(done.messages.map(\.delivery), [nil, .completed])
        XCTAssertEqual(done.title, TopicNaming.title(from: "Fixture question"))
        let request = try XCTUnwrap(runner.requests.first)
        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertEqual(request.access, .stagedWrite)
        XCTAssertTrue(request.prompt.contains("Fixture question"))
        XCTAssertEqual(notices, [.reply(member: state.archive.memberName(.claude), text: "FIXTURE-REPLY")])
        XCTAssertNotNil(engine.folderURL(for: .claude))
        XCTAssertEqual(engine.changes[done.id], [])
    }

    #if os(Windows)
    func testWindowsUnconfirmedRepliesAreNotUsedByTheNextRequestOrMemoryProposal() async throws {
        let messages: [ChatMessage] = [
            ChatMessage(role: .user, body: "KEEP-OWNER"),
            ChatMessage(role: .assistant, body: "KEEP-LEGACY"),
            ChatMessage(role: .assistant, body: "KEEP-ANSWER", delivery: .completed),
            ChatMessage(role: .assistant, body: "DROP-HALF", delivery: .interrupted),
            ChatMessage(role: .assistant, body: "DROP-ERROR", delivery: .failed),
            ChatMessage(role: .assistant, body: "DROP-RUNNING", delivery: .inProgress)
        ]
        var topic = Conversation(agent: .claude, messages: messages)
        topic.sessionID = "stale"
        for index in messages.indices.suffix(3) {
            topic.sessionThrough = messages[index].id
            topic.messages = Array(messages.prefix(through: index))
            XCTAssertFalse(topic.canContinueSession)
        }
        let state = try SealedState(SavedState(conversations: [topic]), root: root)
        let runner = ScriptedRunner()
        let engine = try makeEngine(state, runner: runner)
        XCTAssertTrue(engine.submit("NEXT-ROUND", attachments: [], to: .claude))
        try await waitUntil { busy.isEmpty }
        let request = try XCTUnwrap(runner.requests.first)
        let session = try XCTUnwrap(request.options.session)
        XCTAssertNil(session.resumeID)
        XCTAssertTrue(request.prompt.contains("NEXT-ROUND"))
        let card = try XCTUnwrap(state.archive.members.first { $0.agent == .claude })
        let proposal = MemberLife.proposalPrompt(member: card, topic: topic, ownerName: "Owner")
        for text in [request.prompt, session.fallbackPrompt, proposal] {
            for message in messages.prefix(3) { XCTAssertTrue(text.contains(message.body), message.body) }
            for message in messages.suffix(3) { XCTAssertFalse(text.contains(message.body), message.body) }
        }
        XCTAssertEqual(Array(state.archive.conversations[0].messages.prefix(messages.count)), messages)
    }
    #endif

    func testAttachmentRefusalsPreserveExecutorAndOrderedNamesWithoutSending() throws {
        let topic = Conversation(agent: .claude, draft: "unsent")
        let state = try SealedState(SavedState(conversations: [topic]), root: root)
        let disk = try XCTUnwrap(state.persistence)
        let runner = ScriptedRunner()
        let engine = try makeEngine(state, runner: runner)
        let missing = try AttachmentPolicy.classify(fileName: "missing.txt", data: Data("gone".utf8))
        XCTAssertFalse(engine.submit(topic.draft, attachments: [missing], to: .claude))
        guard case .unreadableText(name: "missing.txt")? = reports.last else { return XCTFail("Missing file name") }

        let inputs = [("first.txt", String(repeating: "a", count: 20_000)), ("b.txt", "B"), ("a.txt", "A")]
        let files = try inputs.map { name, text in
            let bytes = Data(text.utf8)
            let attachment = try AttachmentPolicy.classify(fileName: name, data: bytes)
            try disk.storeAttachment(bytes, id: attachment.id)
            return attachment
        }
        state.archive.settings.language = .english
        XCTAssertFalse(engine.submit(topic.draft, attachments: files, to: .claude))
        guard case .omittedText(let names)? = reports.last else { return XCTFail("Missing omitted names") }
        XCTAssertEqual(names, ["b.txt", "a.txt"])

        state.archive.setExecutor(.deepseek, for: .claude)
        let image = ChatAttachment(fileName: "image.png", kind: .image, mediaType: "image/png", byteCount: 1)
        XCTAssertFalse(engine.submit(topic.draft, attachments: [image], to: .claude))
        guard case .textOnly(.deepseek)? = reports.last else { return XCTFail("Missing executor") }
        XCTAssertEqual(reports.count, 3)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(engine.activeTopic(for: .claude)?.draft, "unsent")
        XCTAssertTrue(notices.isEmpty)
    }

    func testDeskFailureIsSavedInTheChosenLanguageWithoutTranslatingModelDetails() async throws {
        let state = try SealedState(SavedState(settings: NativeSettings(language: .english),
                                              conversations: [Conversation(agent: .codex)]), root: root)
        let runner = ScriptedRunner()
        runner.script = { _ in throw NativeCLIError.processFailed("茶歇室") }
        let engine = try makeEngine(state, runner: runner)
        XCTAssertTrue(engine.submit("Fixture", attachments: [], to: .codex))
        try await waitUntil { busy.isEmpty }
        state.archive.settings.language = .zhTW
        let saved = try JSONDecoder().decode(SavedState.self, from: JSONEncoder().encode(state.archive))
        let text = try XCTUnwrap(saved.conversations.first?.messages.last?.body)
        XCTAssertTrue(text.hasPrefix("Failed / Outcome Unknown: "))
        XCTAssertTrue(text.contains("茶歇室"))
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
        let expected = state.archive.settings.language == .english ? "Failed / Outcome Unknown" : "執行失敗／結果尚待確認"
        XCTAssertTrue(failed.messages.last?.body.hasPrefix(expected) == true)
        XCTAssertEqual(failed.messages.map(\.delivery), [nil, .failed])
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
        guard case .stopRequested(let name)? = reports.first else { return XCTFail("Expected an accepted stop") }
        XCTAssertEqual(name, state.archive.memberName(.claude))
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
        XCTAssertEqual(notices, [.unfinished(member: state.archive.memberName(.claude))])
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
        guard case .stopNotAccepted? = reports.first else { return XCTFail("Expected a declined stop") }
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
            runner: runner, workspace: root, activity: activity, report: { _ in }, notify: { _ in }),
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
