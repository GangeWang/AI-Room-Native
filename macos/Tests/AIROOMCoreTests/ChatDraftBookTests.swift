import XCTest
@testable import AIROOMCore

@MainActor
final class DraftTestClock: DraftSaveScheduling {
    private var pending: (@MainActor () -> Void)?
    var hasPendingSave: Bool { pending != nil }
    func replace(after milliseconds: Int, _ save: @escaping @MainActor () -> Void) {
        XCTAssertEqual(milliseconds, 800)
        pending = save
    }
    func cancel() { pending = nil }
    func fire() {
        let work = pending
        pending = nil
        work?()
    }
}

@MainActor
final class ChatDraftBookTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("draft-book-\(UUID())")
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func fixture() throws -> SealedState {
        var archive = SavedState()
        archive.conversations = [Conversation(agent: .claude, title: "a", messages: []),
                                 Conversation(agent: .codex, title: "b", messages: [])]
        return try SealedState(archive, root: root)
    }

    func testFirstRecoveryPauseCancelsAnAlreadyScheduledSave() {
        let state = InMemoryState(SavedState(conversations: [Conversation(agent: .claude, draft: "saved")]))
        let clock = DraftTestClock()
        let book = ChatDraftBook(state: state, scheduler: clock) { _ in ("unsaved", []) }

        book.changed(.claude)
        XCTAssertTrue(clock.hasPendingSave)
        // Observe cancellation itself. A later callback also checks storage and can mask a missed cancel.
        book.suspend(preserving: book.pendingBackupDrafts())
        XCTAssertFalse(clock.hasPendingSave, "An active draft timer must be cancelled before the restore question")

        state.storageAvailable = false
        clock.fire()
        XCTAssertEqual(state.archive.conversations.first?.draft, "saved")
    }

    func testSuspendedComposerCannotStartOrFinishASaveOrOverwriteAFrozenDraft() throws {
        let state = InMemoryState(SavedState(conversations: [Conversation(agent: .claude, draft: "old")]))
        let clock = DraftTestClock()
        let book = ChatDraftBook(state: state, scheduler: clock) { _ in ("edited", []) }
        book.changed(.claude)
        XCTAssertTrue(clock.hasPendingSave)
        state.storageAvailable = false
        clock.fire()
        book.flush(.claude)
        XCTAssertEqual(book.load(.claude).text, "old")
        XCTAssertEqual(state.saves, 0)
        for memory in [false, true] {
            state.memoryOnly = memory
            book.changed(.claude)
            XCTAssertFalse(clock.hasPendingSave)
        }
        book.flush(.claude)
        XCTAssertEqual(book.load(.claude).text, "edited")
        XCTAssertEqual(state.saves, 0)
    }

    func testOnlyOneSaveUsesLatestContentsAndCountsCharacters() throws {
        let state = try fixture(), clock = DraftTestClock()
        var text = "first"
        let item = ChatAttachment(fileName: "a.txt", kind: .text, mediaType: "text/plain", byteCount: 1)
        let book = ChatDraftBook(state: state, scheduler: clock) { _ in (text, [item]) }
        for _ in 0..<100 { book.changed(.claude) }
        text = String(repeating: "🍵", count: 30_001)
        XCTAssertEqual(state.saves, 0)
        clock.fire()
        clock.fire()
        XCTAssertEqual(state.saves, 1)
        XCTAssertEqual(book.load(.claude).text.count, 30_000)
        XCTAssertEqual(book.load(.claude).attachments, [item])
        XCTAssertNil(book.pendingBackupDrafts())
        book.changed(.claude)
        book.discard()
        clock.fire()
        XCTAssertEqual(state.saves, 1)
    }

    func testQuitFlushUsesCurrentAttachmentAndNeverWritesSuspendedDrafts() throws {
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        let state = ArchiveState(persistence: store, runner: FakeCLIRunner([:]))
        state.acceptLoadedState(SavedState(conversations: [Conversation(agent: .claude)]))
        let clock = DraftTestClock()
        let item = ChatAttachment(fileName: "last.txt", kind: .text, mediaType: "text/plain", byteCount: 3)
        try store.storeAttachment(Data("abc".utf8), id: item.id)
        let book = ChatDraftBook(state: state, scheduler: clock) { _ in ("new", [item]) }
        book.changed(.claude)
        state.saveBeforeQuit(book)
        XCTAssertFalse(clock.hasPendingSave)
        let saved = try store.load()
        let topic = try XCTUnwrap(saved.conversations.first)
        XCTAssertEqual(topic.draftAttachments, [item])
        XCTAssertEqual(topic.draft, "new")
        let blocked = InMemoryState(saved)
        let frozen = ChatDraftBook(state: blocked, scheduler: clock) { _ in ("do not write", []) }
        frozen.changed(.claude)
        frozen.suspend(preserving: frozen.pendingBackupDrafts())
        blocked.storageAvailable = false
        blocked.memoryOnly = true
        XCTAssertFalse(frozen.flushPending())
        XCTAssertEqual(blocked.saves, 0)
        XCTAssertEqual(blocked.archive, saved)
    }

    func testSuspensionFreezesOnlyTheDirtyTopicForTheSafetyBackup() throws {
        let state = try fixture(), clock = DraftTestClock()
        let store = try XCTUnwrap(state.persistence)
        try store.save(state.archive)
        let source = try store.backup()
        var text = "before"
        let book = ChatDraftBook(state: state, scheduler: clock) { _ in (text, []) }
        book.changed(.claude)
        book.suspend(preserving: book.pendingBackupDrafts())
        state.storageAvailable = false
        text = "memory only"
        clock.fire()
        XCTAssertEqual(state.saves, 0)
        _ = try store.restore(from: source, drafts: book.pendingBackupDrafts())
        let safety = try XCTUnwrap(store.backups().first { $0.beforeRestore })
        let saved = try store.restore(from: safety.url)
        XCTAssertEqual(saved.conversations.map(\.draft), ["before", ""])
        book.discard()
        XCTAssertNil(book.pendingBackupDrafts())
    }
}
