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

    private func makeEngine(_ state: SealedState, runner: ScriptedRunner) throws -> DeskEngine {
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
