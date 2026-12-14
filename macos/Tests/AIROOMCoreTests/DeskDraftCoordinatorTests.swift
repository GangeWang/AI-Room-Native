import XCTest
@testable import AIROOMCore

@MainActor
final class DeskDraftCoordinatorTests: XCTestCase {
    @MainActor
    private final class Composer: DeskComposer {
        var chatDrafts: [MemberID: String] = [:]
        var chatAttachments: [MemberID: [ChatAttachment]] = [:]
        var problems: [String] = []
    }

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("desk-drafts-\(UUID())")
    private lazy var composer = Composer()
    private lazy var clock = DraftTestClock()
    private lazy var activity = ActivityState()
    private let access = CountingFileAccess()

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func fixture(_ topics: [Conversation]) throws -> (ArchiveState, DeskDraftCoordinator, LocalStateStore) {
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        let runner = CatalogRunner()
        let state = ArchiveState(persistence: store, runner: runner)
        state.acceptLoadedState(SavedState(conversations: topics,
                                         members: [MemberCard(agent: .claude), MemberCard(agent: .codex)]))
        let services = DeskServices(runner: runner, workspace: root, activity: activity,
                                    report: { [composer] in composer.problems.append($0) })
        let engine = DeskEngine(state: state, services: services)
        let desk = DeskDraftCoordinator(engine: engine, composer: composer, scheduler: clock,
                                        fileAccess: access, report: services.report)
        return (state, desk, store)
    }

    func testDeskAndSafetyBackupUseLastOpenTopicInArchiveOrder() throws {
        let earlier = Conversation(agent: .claude, updatedAt: .now, draft: "earlier")
        let current = Conversation(agent: .claude, updatedAt: Date(timeIntervalSince1970: 1), draft: "current")
        let other = Conversation(agent: .codex, draft: "other")
        let closed = Conversation(agent: .claude, archived: true, draft: "closed")
        let (state, desk, store) = try fixture([earlier, current, other, closed])
        desk.loadAfterLaunch()
        XCTAssertEqual(state.openTopicIndex(for: .claude), 1)
        XCTAssertEqual(composer.chatDrafts[.claude], "current")
        XCTAssertEqual(composer.chatDrafts[.codex], "other")
        try store.save(state.archive)
        let source = try store.backup()
        let file = ChatAttachment(fileName: "a.txt", kind: .text, mediaType: "text/plain", byteCount: 1)
        composer.chatDrafts[.claude] = "pending"
        composer.chatAttachments[.claude] = [file]
        desk.drafts.changed(.claude)
        let pending = try XCTUnwrap(desk.drafts.pendingBackupDrafts())
        XCTAssertEqual(state.archive.conversations, [earlier, current, other, closed])
        _ = try store.restore(from: source, drafts: pending)
        let safety = try XCTUnwrap(store.backups().first { $0.beforeRestore })
        let saved = try store.restore(from: safety.url)
        XCTAssertEqual(saved.conversations.map(\.id), [earlier.id, current.id, other.id, closed.id])
        XCTAssertEqual(saved.conversations.map(\.draft), ["earlier", "pending", "other", "closed"])
        XCTAssertEqual(saved.conversations.map(\.draftAttachments), [[], [file], [], []])
        clock.fire()
        XCTAssertEqual(state.archive.conversations.map(\.draft), saved.conversations.map(\.draft))
        XCTAssertEqual(state.archive.conversations.map(\.draftAttachments), saved.conversations.map(\.draftAttachments))
    }

    func testReloadFillsOnlyMissingDesksAndNeverAdoptsArchivedDrafts() throws {
        let archived = Conversation(agent: .claude, archived: true, draft: "private")
        let (state, desk, _) = try fixture([archived])
        for member in [MemberID.claude, .codex] {
            XCTAssertNil(state.openTopicIndex(for: member))
            XCTAssertEqual(desk.drafts.load(member).text, "")
            composer.chatDrafts[member] = "stale"
            desk.drafts.flush(member)
        }
        XCTAssertEqual(state.archive.conversations, [archived])
        desk.loadAfterLaunch()
        let loaded = state.archive.conversations
        XCTAssertEqual(loaded.map(\.agent), [.claude, .claude, .codex])
        XCTAssertEqual(composer.chatDrafts, [.claude: "", .codex: ""])
        composer.chatDrafts[.codex] = "discard on restore"
        desk.reloadAfterRestore()
        XCTAssertEqual(state.archive.conversations, loaded)
        XCTAssertEqual(composer.chatDrafts[.codex], "")
    }

    func testBlockedSwitchDoesNotFlushAndPendingSaveFollowsReopenedTopic() throws {
        let target = Conversation(agent: .claude, archived: true, draft: "return here")
        let current = Conversation(agent: .claude)
        let (state, desk, store) = try fixture([target, current, Conversation(agent: .codex)])
        desk.loadAfterLaunch()
        let file = ChatAttachment(fileName: "unsent.txt", kind: .text, mediaType: "text/plain", byteCount: 1)
        composer.chatAttachments[.claude] = [file]
        desk.drafts.changed(.claude)
        activity.busyAgents = [.claude]
        desk.openTopic(target.id)
        desk.newTopic(for: .claude)
        activity.busyAgents = []
        desk.openTopic(UUID())
        desk.openTopic(current.id)
        XCTAssertEqual(state.archive.conversations[1], current)
        XCTAssertEqual(composer.chatAttachments[.claude], [file])

        desk.openTopic(target.id)
        XCTAssertEqual(composer.chatDrafts[.claude], "return here")
        XCTAssertEqual(composer.chatAttachments[.claude], [])
        composer.chatDrafts[.claude] = "latest"
        clock.fire()
        let topics = try store.load().conversations
        let previous = try XCTUnwrap(topics.first { $0.id == current.id })
        XCTAssertTrue(previous.archived)
        XCTAssertEqual(previous.draftAttachments, [file])
        XCTAssertEqual(topics.last?.id, target.id)
        XCTAssertEqual(topics.last?.draft, "latest")
        XCTAssertEqual(topics.last?.draftAttachments, [])
    }

    func testNewTopicReusesAnEmptyDeskAndFlushesBeforeArchivingMessages() throws {
        let topic = Conversation(agent: .claude)
        let (state, desk, store) = try fixture([topic])
        desk.loadAfterLaunch()
        composer.chatDrafts[.claude] = "unsent"
        desk.newTopic(for: .claude)
        XCTAssertEqual(state.archive.conversations.first?.id, topic.id)
        XCTAssertEqual(state.archive.conversations.count, 2)
        XCTAssertEqual(composer.chatDrafts[.claude], "unsent")
        state.archive.conversations[0].messages = [ChatMessage(role: .user, body: "sent earlier")]
        composer.chatDrafts[.claude] = "new edit"
        desk.newTopic(for: .claude)
        let saved = try store.load().conversations
        XCTAssertEqual(saved.count, 3)
        XCTAssertTrue(saved[0].archived)
        XCTAssertEqual(saved[0].draft, "new edit")
        XCTAssertEqual(composer.chatDrafts[.claude], "")
    }

    func testAttachmentsRequireStorageAndPersistWithTheLatestText() throws {
        let (state, desk, store) = try fixture([Conversation(agent: .claude)])
        desk.loadAfterLaunch()
        let file = root.appendingPathComponent("note.txt")
        try Data("note".utf8).write(to: file)
        state.storageAvailable = false
        desk.addAttachments([file], to: .claude)
        XCTAssertTrue(access.opened.isEmpty)
        XCTAssertEqual(composer.chatAttachments[.claude], [])
        state.storageAvailable = true
        let missing = root.appendingPathComponent("missing.txt")
        composer.chatDrafts[.claude] = "with file"
        desk.addAttachments([missing, file], to: .claude)
        XCTAssertEqual(access.opened, [missing, file])
        XCTAssertEqual(composer.problems.count, 1)
        let added = try XCTUnwrap(composer.chatAttachments[.claude]?.first)
        XCTAssertEqual(try store.loadAttachment(id: added.id), Data("note".utf8))
        let saved = try XCTUnwrap(store.load().conversations.first)
        XCTAssertEqual(saved.draft, "with file")
        XCTAssertEqual(saved.draftAttachments, [added])

        let overlong = String(repeating: "x", count: 30_001)
        composer.chatDrafts[.claude] = overlong
        desk.submit(to: .claude)
        XCTAssertEqual(composer.problems.count, 2)
        XCTAssertEqual(composer.chatDrafts[.claude], overlong)
        XCTAssertEqual(composer.chatAttachments[.claude], [added])
        XCTAssertTrue(activity.busyAgents.isEmpty)
        composer.chatDrafts[.claude] = "without file"
        desk.removeDraftAttachment(added.id, from: .claude)
        let removed = try XCTUnwrap(store.load().conversations.first)
        XCTAssertEqual(removed.draft, "without file")
        XCTAssertEqual(removed.draftAttachments, [])
    }
}
