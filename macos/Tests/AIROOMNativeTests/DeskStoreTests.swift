import Combine
import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative
import AIROOMWording

final class DeskStoreTests: XCTestCase {
    @MainActor
    func testDeskFixtureLoadsSavedDraftsBeforeTheFirstEdit() throws {
        let topic = Conversation(agent: .claude, draft: "Saved before launch")
        let other = Conversation(agent: .codex, draft: "Separate member")
        let fixture = try Fixture(state: SavedState(conversations: [topic, other]))
        XCTAssertEqual(fixture.store.chatDrafts[.claude], topic.draft)
        XCTAssertEqual(fixture.store.chatDrafts[.codex], other.draft)
    }

    @MainActor
    func testReopeningTopicsRestoresEachDraftAndAttachment() throws {
        let first = Conversation(agent: .claude, messages: [ChatMessage(role: .assistant, body: "First reply")])
        let fixture = try Fixture(state: SavedState(conversations: [first]))
        let desk = fixture.store
        let firstFile = fixture.root.appendingPathComponent("first.txt")
        let secondFile = fixture.root.appendingPathComponent("second.txt")
        try Data("First attachment".utf8).write(to: firstFile)
        try Data("Second attachment".utf8).write(to: secondFile)

        desk.chatDrafts[.claude] = "Unsent first draft"
        desk.addAttachments([firstFile], to: .claude)
        let firstAttachment = try XCTUnwrap(desk.chatAttachments[.claude]?.first)
        desk.newTopic(for: .claude)
        let secondID = try XCTUnwrap(desk.activeTopic(for: .claude)?.id)
        XCTAssertNotEqual(secondID, first.id)
        XCTAssertEqual(desk.chatDrafts[.claude], "")
        XCTAssertEqual(desk.chatAttachments[.claude], [])

        desk.chatDrafts[.claude] = "Unsent second draft"
        desk.addAttachments([secondFile], to: .claude)
        let secondAttachment = try XCTUnwrap(desk.chatAttachments[.claude]?.first)
        desk.openTopic(first.id)
        XCTAssertEqual(desk.chatDrafts[.claude], "Unsent first draft")
        XCTAssertEqual(desk.chatAttachments[.claude], [firstAttachment])
        XCTAssertEqual(desk.attachmentData(firstAttachment.id), Data("First attachment".utf8))

        desk.openTopic(secondID)
        XCTAssertEqual(desk.chatDrafts[.claude], "Unsent second draft")
        XCTAssertEqual(desk.chatAttachments[.claude], [secondAttachment])
        desk.removeDraftAttachment(secondAttachment.id, from: .claude)
        desk.renameTopic(secondID, title: " Fixture topic ")
        let saved = try fixture.persistence.load().conversations
        XCTAssertEqual(saved.first(where: { $0.id == first.id })?.draftAttachments, [firstAttachment])
        XCTAssertEqual(saved.first(where: { $0.id == secondID })?.draftAttachments, [])
        XCTAssertEqual(saved.first(where: { $0.id == secondID })?.title, "Fixture topic")
        XCTAssertEqual(saved.first(where: { $0.id == secondID })?.titleLocked, true)
    }

    @MainActor
    func testSwitchingToTextOnlyKeepsMixedDraftUntilImageIsRemoved() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "OK")))])
        let fixture = try Fixture(runner: runner)
        let desk = fixture.store
        let image = fixture.root.appendingPathComponent("pixel.png")
        let bytes = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l2UAAAAASUVORK5CYII="))
        try bytes.write(to: image)
        let note = fixture.root.appendingPathComponent("note.txt")
        try Data("inline fixture".utf8).write(to: note)
        desk.chatDrafts[.claude] = "Read these together."
        desk.addAttachments([image, note], to: .claude)
        let draft = try XCTUnwrap(desk.activeTopic(for: .claude))
        XCTAssertEqual(draft.draftAttachments.map(\.kind), [.image, .text])
        let picture = try XCTUnwrap(draft.draftAttachments.first)
        fixture.setExecutor(.deepseek)

        desk.submit(to: .claude)

        XCTAssertFalse(desk.isBusy(.claude))
        XCTAssertTrue(fixture.status.message?.contains("草稿已保留") == true)
        XCTAssertEqual(desk.chatDrafts[.claude], "Read these together.")
        XCTAssertEqual(desk.chatAttachments[.claude], draft.draftAttachments)
        XCTAssertEqual(desk.activeTopic(for: .claude)?.messages, [])
        let saved = try XCTUnwrap(try fixture.persistence.load().conversations.first { $0.id == draft.id })
        XCTAssertEqual(saved.draft, "Read these together.")
        XCTAssertEqual(saved.draftAttachments, draft.draftAttachments)
        XCTAssertTrue(saved.messages.isEmpty)
        XCTAssertEqual(desk.attachmentData(picture.id), bytes)
        try await waitFor { !desk.isBusy(.claude) }
        XCTAssertTrue(runner.requests.isEmpty)

        desk.removeDraftAttachment(picture.id, from: .claude)
        desk.submit(to: .claude)
        try await waitFor { !desk.isBusy(.claude) }
        XCTAssertEqual(runner.requests.count, 1)
        let request = try XCTUnwrap(runner.requests.first)
        XCTAssertTrue(request.prompt.contains("inline fixture"))
        XCTAssertTrue(request.options.attachments.isEmpty)
        XCTAssertEqual(desk.activeTopic(for: .claude)?.messages.first?.attachments.map(\.kind), [.text])
    }

    @MainActor
    func testPDFOnlyDraftCanBeRetriedAfterSwitchingBack() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "OK")))])
        var state = SavedState()
        state.settings.language = .english
        let fixture = try Fixture(state: state, runner: runner)
        let desk = fixture.store
        let pdf = fixture.root.appendingPathComponent("spec.pdf")
        try Data("%PDF-1.4\n%%EOF".utf8).write(to: pdf)
        desk.addAttachments([pdf], to: .claude)
        let attachment = try XCTUnwrap(desk.chatAttachments[.claude]?.first)
        XCTAssertEqual(attachment.kind, .pdf)
        fixture.setExecutor(.deepseek)

        desk.submit(to: .claude)

        XCTAssertFalse(desk.isBusy(.claude))
        XCTAssertTrue(fixture.status.message?.contains("PDF") == true)
        XCTAssertTrue(fixture.status.message?.contains("draft") == true)
        XCTAssertEqual(desk.chatAttachments[.claude], [attachment])
        XCTAssertEqual(desk.activeTopic(for: .claude)?.messages, [])
        try await waitFor { !desk.isBusy(.claude) }
        XCTAssertTrue(runner.requests.isEmpty)

        fixture.setExecutor(.claude)
        desk.submit(to: .claude)
        try await waitFor { !desk.isBusy(.claude) }
        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertEqual(runner.requests.first?.options.attachments.map(\.attachment), [attachment])
        XCTAssertEqual(desk.chatAttachments[.claude], [])
        XCTAssertEqual(desk.activeTopic(for: .claude)?.messages.first?.attachments, [attachment])
    }

    @MainActor
    func testTextOnlyFollowUpDoesNotRequireOrResendHistoricalFiles() async throws {
        let files = try [AttachmentPolicy.classify(fileName: "old.png", data: Data()),
                         AttachmentPolicy.classify(fileName: "old.pdf", data: Data())]
        let history = ChatMessage(role: .user, body: "Old question", attachments: files)
        let topic = Conversation(agent: .claude, messages: [history])
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "OK")))])
        let fixture = try Fixture(state: SavedState(conversations: [topic]), runner: runner)
        fixture.setExecutor(.deepseek)
        let desk = fixture.store
        desk.chatDrafts[.claude] = "New question"

        desk.submit(to: .claude)
        try await waitFor { !desk.isBusy(.claude) }

        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertTrue(try XCTUnwrap(runner.requests.first).options.attachments.isEmpty)
        XCTAssertEqual(desk.activeTopic(for: .claude)?.messages.first, history)
    }

    @MainActor
    func testMissingTextAttachmentPreservesSavedDraftAndReportsName() async throws {
        let missing = try AttachmentPolicy.classify(fileName: "missing.txt", data: Data("lost".utf8))
        let topic = Conversation(agent: .claude, draft: "Read my note", draftAttachments: [missing])
        let runner = FakeCLIRunner([:])
        let fixture = try Fixture(state: SavedState(conversations: [topic]), runner: runner)
        fixture.archive.persist()
        let desk = fixture.store
        XCTAssertNil(desk.attachmentData(missing.id))

        desk.submit(to: .claude)

        XCTAssertFalse(desk.isBusy(.claude))
        try await waitFor { !desk.isBusy(.claude) }
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertTrue(fixture.status.message?.contains("missing.txt") == true)
        XCTAssertTrue(fixture.status.message?.contains("草稿已保留") == true)
        XCTAssertEqual(desk.chatDrafts[.claude], topic.draft)
        XCTAssertEqual(desk.chatAttachments[.claude], [missing])
        XCTAssertEqual(desk.activeTopic(for: .claude)?.messages, [])
        let saved = try XCTUnwrap(try fixture.persistence.load().conversations.first { $0.id == topic.id })
        XCTAssertEqual(saved.draft, topic.draft)
        XCTAssertEqual(saved.draftAttachments, [missing])
        XCTAssertTrue(saved.messages.isEmpty)
    }

    @MainActor
    func testUnreadableTextBlocksWholeDraftUntilRemoved() async throws {
        let bytes = Data("keep this content".utf8)
        let good = try AttachmentPolicy.classify(fileName: "good.txt", data: bytes)
        let missing = try AttachmentPolicy.classify(fileName: "lost.txt", data: Data("absent".utf8))
        let topic = Conversation(agent: .claude, draftAttachments: [good, missing])
        var state = SavedState(conversations: [topic])
        state.settings.language = .english
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "OK")))])
        let fixture = try Fixture(state: state, runner: runner)
        try fixture.persistence.storeAttachment(bytes, id: good.id)
        let desk = fixture.store

        desk.submit(to: .claude)

        XCTAssertFalse(desk.isBusy(.claude))
        try await waitFor { !desk.isBusy(.claude) }
        XCTAssertTrue(runner.requests.isEmpty)
        let notice = try XCTUnwrap(fixture.status.message)
        XCTAssertTrue(notice.contains("lost.txt"))
        XCTAssertTrue(notice.contains("draft"))
        XCTAssertFalse(notice.contains("good.txt"))
        XCTAssertEqual(desk.chatAttachments[.claude], [good, missing])
        XCTAssertEqual(desk.activeTopic(for: .claude)?.messages, [])

        desk.removeDraftAttachment(missing.id, from: .claude)
        desk.submit(to: .claude)
        try await waitFor { !desk.isBusy(.claude) }
        XCTAssertEqual(runner.requests.count, 1)
        let request = try XCTUnwrap(runner.requests.first)
        XCTAssertTrue(request.prompt.contains("keep this content"))
        XCTAssertFalse(request.prompt.contains("lost.txt"))
        XCTAssertEqual(desk.activeTopic(for: .claude)?.messages.first?.attachments, [good])
        XCTAssertEqual(desk.chatAttachments[.claude], [])
    }

    @MainActor
    func testTextBudgetReportsAllOmittedFilesAndPreservesDraftForRetry() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "OK")))])
        let fixture = try Fixture(runner: runner)
        let desk = fixture.store
        desk.chatDrafts[.claude] = "Read these together."
        let files = try attachTexts([String(repeating: "x", count: 20_000), "second note", "third note"], to: fixture)
        let topic = try XCTUnwrap(desk.activeTopic(for: .claude))

        desk.submit(to: .claude)

        XCTAssertFalse(desk.isBusy(.claude))
        try await waitFor { !desk.isBusy(.claude) }
        XCTAssertTrue(runner.requests.isEmpty)
        let notice = try XCTUnwrap(fixture.status.message)
        XCTAssertTrue(notice.contains("草稿已保留"))
        XCTAssertFalse(notice.contains("note-1.txt"))
        XCTAssertTrue(notice.contains("note-2.txt"))
        XCTAssertTrue(notice.contains("note-3.txt"))
        XCTAssertEqual(desk.chatDrafts[.claude], "Read these together.")
        XCTAssertEqual(desk.chatAttachments[.claude], files)
        XCTAssertEqual(desk.activeTopic(for: .claude)?.messages, [])
        let saved = try XCTUnwrap(try fixture.persistence.load().conversations.first { $0.id == topic.id })
        XCTAssertEqual(saved.draftAttachments, files)
        XCTAssertEqual(saved.draft, "Read these together.")
        XCTAssertTrue(saved.messages.isEmpty)

        desk.removeDraftAttachment(try XCTUnwrap(files.first).id, from: .claude)
        desk.submit(to: .claude)
        try await waitFor { !desk.isBusy(.claude) }
        XCTAssertEqual(runner.requests.count, 1)
        let prompt = try XCTUnwrap(runner.requests.first).prompt
        XCTAssertTrue(prompt.contains("second note"))
        XCTAssertTrue(prompt.contains("third note"))
        XCTAssertEqual(desk.activeTopic(for: .claude)?.messages.first?.attachments, Array(files.dropFirst()))
    }

    @MainActor
    func testTextBudgetAt200RemainingBlocksOnlyDeskSubmission() async throws {
        var state = SavedState()
        state.settings.language = .english
        let runner = FakeCLIRunner([:])
        let fixture = try Fixture(state: state, runner: runner)
        let files = try attachTexts([String(repeating: "字", count: 19_800), String(repeating: "y", count: 201)], to: fixture)
        let shared = try AttachmentPreparation.prepare(files, from: fixture.persistence)
        XCTAssertTrue(shared.inline.contains("note-1.txt"))
        XCTAssertFalse(shared.inline.contains("note-2.txt"))

        fixture.store.submit(to: .claude)

        XCTAssertFalse(fixture.store.isBusy(.claude))
        try await waitFor { !fixture.store.isBusy(.claude) }
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(fixture.store.chatAttachments[.claude], files)
        XCTAssertTrue(fixture.status.message?.contains("draft") == true)
        XCTAssertTrue(fixture.status.message?.contains("note-2.txt") == true)
    }

    @MainActor
    func testTextBudgetAt201RemainingIncludesBothFiles() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "OK")))])
        let fixture = try Fixture(runner: runner)
        let first = String(repeating: "字", count: 19_799)
        let second = String(repeating: "y", count: 201)
        try attachTexts([first, second], to: fixture)

        fixture.store.submit(to: .claude)
        try await waitFor { !fixture.store.isBusy(.claude) }

        let prompt = try XCTUnwrap(runner.requests.first).prompt
        XCTAssertTrue(prompt.contains(first))
        XCTAssertTrue(prompt.contains(second))
        XCTAssertFalse(prompt.contains("已截斷"))
    }

    @MainActor
    func testTextBudgetKeepsTruncationNoticeForSingleLargeFile() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "OK")))])
        let fixture = try Fixture(runner: runner)
        try attachTexts([String(repeating: "x", count: 20_000) + "END"], to: fixture)

        fixture.store.submit(to: .claude)
        try await waitFor { !fixture.store.isBusy(.claude) }

        let prompt = try XCTUnwrap(runner.requests.first).prompt
        XCTAssertTrue(prompt.contains("[……已截斷 3 字]"))
        XCTAssertFalse(prompt.contains("xEND"))
    }

    @MainActor
    @discardableResult
    private func attachTexts(_ contents: [String], to fixture: Fixture) throws -> [ChatAttachment] {
        let urls = try contents.enumerated().map { index, text in
            let file = fixture.root.appendingPathComponent("note-\(index + 1).txt")
            try Data(text.utf8).write(to: file)
            return file
        }
        fixture.store.addAttachments(urls, to: .claude)
        let files = try XCTUnwrap(fixture.store.chatAttachments[.claude])
        XCTAssertEqual(files.map(\.fileName), urls.map(\.lastPathComponent))
        return files
    }

    @MainActor
    func testTextBudgetSmallFileFitsAfterLargeFileAtDeskOnly() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "OK")))])
        let fixture = try Fixture(runner: runner)
        let first = String(repeating: "字", count: 19_850)
        let second = String(repeating: "茶", count: 50)
        let files = try attachTexts([first, second], to: fixture)
        let shared = try AttachmentPreparation.prepare(files, from: fixture.persistence)
        XCTAssertFalse(shared.inline.contains("note-2.txt"))

        fixture.store.submit(to: .claude)
        try await waitFor { !fixture.store.isBusy(.claude) }

        XCTAssertEqual(runner.requests.count, 1)
        let prompt = try XCTUnwrap(runner.requests.first).prompt
        XCTAssertTrue(prompt.contains(first))
        XCTAssertTrue(prompt.contains(second))
        XCTAssertFalse(prompt.contains("已截斷"))
        XCTAssertEqual(fixture.store.activeTopic(for: .claude)?.messages.first?.attachments, files)
        XCTAssertEqual(fixture.store.chatAttachments[.claude], [])
    }

    @MainActor
    func testTextBudgetSmallFilesCanUseLast200CharactersExactly() async throws {
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: "OK")))])
        let fixture = try Fixture(runner: runner)
        let second = String(repeating: "e\u{301}", count: 199)
        try attachTexts([String(repeating: "x", count: 19_800), second, "終"], to: fixture)

        fixture.store.submit(to: .claude)
        try await waitFor { !fixture.store.isBusy(.claude) }

        let prompt = try XCTUnwrap(runner.requests.first).prompt
        XCTAssertTrue(prompt.contains(second))
        XCTAssertTrue(prompt.contains("\n終\n"))
        XCTAssertFalse(prompt.contains("已截斷"))
    }

    @MainActor
    func testTextBudgetSmallFileThatDoesNotFitPreservesWholeDraft() async throws {
        let runner = FakeCLIRunner([:])
        let fixture = try Fixture(runner: runner)
        let desk = fixture.store
        desk.chatDrafts[.claude] = "Check all notes."
        let files = try attachTexts([String(repeating: "x", count: 19_850), String(repeating: "y", count: 149), "兩字"], to: fixture)

        desk.submit(to: .claude)
        try await waitFor { !desk.isBusy(.claude) }

        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(desk.activeTopic(for: .claude)?.messages, [])
        XCTAssertEqual(desk.chatDrafts[.claude], "Check all notes.")
        XCTAssertEqual(desk.chatAttachments[.claude], files)
        let notice = try XCTUnwrap(fixture.status.message)
        XCTAssertTrue(notice.contains("note-3.txt"))
        XCTAssertFalse(notice.contains("note-2.txt"))
        XCTAssertTrue(notice.contains("前面"))
    }

    @MainActor
    func testSubmitStagesChangesUntilApplyAndUndoRestoresOriginal() async throws {
        let reply = CLIRunResult(text: "The fixture copy is updated.", sessionID: "fixture-session")
        let runner = FakeCLIRunner([.claude: .init(result: .success(reply), waitsForRelease: true)])
        let fixture = try Fixture(runner: runner)
        defer { runner.requests.forEach { runner.release($0.id) } }
        let desk = fixture.store
        let source = fixture.root.appendingPathComponent("original", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let original = source.appendingPathComponent("note.txt")
        let attachment = fixture.root.appendingPathComponent("fixture-attachment.txt")
        try Data("Original text".utf8).write(to: original)
        try Data("Synthetic attachment contents".utf8).write(to: attachment)

        desk.setTopicFolder(.claude, to: source)
        XCTAssertEqual(desk.deskFolderURL(for: .claude)?.path, source.path)
        desk.addAttachments([attachment], to: .claude)
        desk.chatDrafts[.claude] = "Update the fixture note."
        desk.submit(to: .claude)
        XCTAssertTrue(desk.isBusy(.claude))
        try await waitFor { !runner.requests.isEmpty }
        let request = try XCTUnwrap(runner.requests.first)
        XCTAssertEqual(request.access, .stagedWrite)
        XCTAssertTrue(request.prompt.contains("Synthetic attachment contents"))
        let topicID = try XCTUnwrap(desk.activeTopic(for: .claude)?.id)
        let copy = try XCTUnwrap(desk.deskFolderURL(for: .claude))
        XCTAssertNotEqual(copy.resolvingSymlinksInPath().path, source.resolvingSymlinksInPath().path)
        let staged = copy.appendingPathComponent("note.txt")
        XCTAssertEqual(try String(contentsOf: staged, encoding: .utf8), "Original text")
        try Data("Edited text".utf8).write(to: staged)
        runner.release(request.id)
        try await waitFor { !desk.isBusy(.claude) }

        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "Original text")
        XCTAssertEqual(desk.deskChanges[topicID]?.map(\.path), ["note.txt"])
        XCTAssertTrue(desk.deskUndoable.contains(topicID))
        XCTAssertEqual(desk.chatDrafts[.claude], "")
        XCTAssertEqual(desk.chatAttachments[.claude], [])

        desk.applyDeskChanges(.claude)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "Edited text")
        XCTAssertEqual(desk.deskChanges[topicID], [])
        XCTAssertNil(desk.requestDeskUndo(.claude))
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "Original text")
        XCTAssertFalse(desk.deskUndoable.contains(topicID))
        let saved = try XCTUnwrap(try fixture.persistence.load().conversations.first { $0.id == topicID })
        XCTAssertEqual(saved.messages.first?.attachments.first?.fileName, "fixture-attachment.txt")
        XCTAssertEqual(saved.sessionID, reply.sessionID)
        XCTAssertTrue(saved.messages.last?.body.hasPrefix(reply.text) == true)
        XCTAssertFalse(saved.sessionNotes.isEmpty)
    }

    @MainActor
    func testDeskObserversReceiveDraftAndBusyUpdatesFromSharedState() throws {
        let fixture = try Fixture()
        let desk = fixture.store
        var snapshots: [(String?, Bool)] = []
        let subscription = desk.objectWillChange.sink {
            snapshots.append((desk.chatDrafts[.claude], desk.isBusy(.claude)))
        }

        fixture.archive.chatDrafts[.claude] = "Fixture draft"
        fixture.activity.state.busyAgents.insert(.claude)

        XCTAssertEqual(snapshots.map { $0.0 }, ["", "Fixture draft"])
        XCTAssertEqual(snapshots.map { $0.1 }, [false, false])
        XCTAssertTrue(desk.isBusy(.claude))
        XCTAssertEqual(desk.chatDrafts[.claude], "Fixture draft")
        withExtendedLifetime(subscription) {}
    }

    @MainActor
    private func waitFor(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else {
                XCTFail("The desk did not reach the expected state.")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    private final class Fixture {
        let root: URL
        let store: DeskStore
        let archive: ArchiveStore
        let activity = AgentActivity()
        let status = WorkbenchStatus()
        let persistence: LocalStateStore

        init(state: SavedState = SavedState(), runner: FakeCLIRunner = FakeCLIRunner([:])) throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-desk-store-\(UUID())", isDirectory: true)
            self.root = root
            persistence = try LocalStateStore(root: root.appendingPathComponent("state"), protector: TestStateProtector())
            archive = ArchiveStore(persistence: persistence, runner: runner, status: status)
            archive.acceptLoadedState(state)
            store = DeskStore.make(archiveStore: archive, activity: activity, status: status,
                                   runner: runner, workspace: root.appendingPathComponent("workspace"),
                                   loadDrafts: true).desk
        }

        func setExecutor(_ executor: Executor) {
            // Keep test switches out of the app-wide display directory.
            archive.state.onMembersChange = nil
            MemberRoster(state: archive.state, activity: activity.state, report: { [status, archive] in
                status.message = MemberPresentation(language: archive.archive.settings.language).text($0)
            })
                .setExecutor(executor, for: .claude)
            XCTAssertEqual(archive.executor(of: .claude), executor)
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }
}
