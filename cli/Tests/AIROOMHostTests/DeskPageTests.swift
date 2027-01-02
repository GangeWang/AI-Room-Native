@testable import AIROOMCore
#if os(Windows)
import AIROOMFiles
#endif
@testable import AIROOMHostKit
import AIROOMIdentity
import AIROOMWording
import Foundation
import XCTest

/// What one member's desk sends, and what every call on it does or refuses.
@MainActor
final class DeskPageTests: XCTestCase {
    private var bench: DeskBench!

    override func tearDown() async throws { bench?.close() }

    func testCleanupNoticeDoesNotTurnACommittedUndoIntoAHostFailure() async throws {
        try await open()
        bench.host.state.archive.settings.language = .english
        let words = HostWords(bench.host)
        let remaining = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-481 this Mac to Trash 移到垃圾桶")
        for count in [nil, 2] as [Int?] {
            let notice = words.desk(.revertedWithSnapshot(selectionCount: count, remaining: remaining))
            XCTAssertFalse(notice.isProblem)
            XCTAssertTrue(notice.text.contains(count == nil ? "Restored" : "Reverted 2 selected"))
            XCTAssertTrue(notice.text.hasSuffix(remaining.path))
        }
        XCTAssertTrue(words.desk(.undoFailed(CocoaError(.fileWriteNoPermission))).isProblem)
    }

    private static func state(_ messages: [ChatMessage] = [], change: (inout Conversation) -> Void = { _ in }) -> SavedState {
        var state = SampleTestCase.empty(), topic = Conversation(id: SampleTestCase.id(1), agent: .claude, title: "整理發版清單", messages: messages)
        change(&topic)
        state.conversations = [topic]
        return state
    }
    private static let exchange = [ChatMessage(role: .user, body: "幫我列出來"), ChatMessage(role: .assistant, body: "好了", modelUsed: "sample", delivery: .completed)]

    private func open(_ state: SavedState? = nil, agent: MemberID = .claude) async throws { bench = try await DeskBench(state ?? Self.state(), agent: agent) }
    private func type(_ text: String, edit: Int = 1) async throws { try await bench.desk("draft", ["text": text, "edit": edit]) }

    // MARK: Writing and sending

    func testAMessageGoesOutGrowsAndEnds() async throws {
        try await open()
        try await type("  先跑測試  ", edit: 4)
        try await bench.desk("submit")
        try await bench.wait("sent") { bench.list("messages").count == 2 && bench.object("draft")["text"] as? String == "" }
        let sent = bench.list("messages")
        XCTAssertEqual(sent.map { $0["isOwn"] as? Bool }, [true, false])
        XCTAssertEqual(sent[1]["state"] as? String, "replying")
        XCTAssertEqual(bench.object("draft")["edit"] as? Int, 4, "The same count with another text: cleared here, not an echo.")
        XCTAssertEqual(bench.object("draft")["after"] as? String, sent[0]["id"] as? String)
        XCTAssertEqual(bench.value("isBusy") as? Bool, true)
        for (name, with) in [("submit", [:]), ("newTopic", [:]), ("setModel", ["model": "opus"]), ("attach", ["files": [String]()])] as [(String, [String: Any])] {
            try await bench.refused(name, with, code: "busy")
        }
        try await bench.wait("asked") { bench.runner.calls.count == 1 }
        XCTAssertTrue(bench.runner.calls[0].prompt.contains("先跑測試"))
        bench.runner.calls[0].progress("跑到一半")
        try await bench.wait("progress") { bench.list("messages")[1]["body"] as? String == "跑到一半" }
        bench.runner.answer(.success(CLIRunResult(text: "都過了", model: "sample-model", sessionID: "abc")))
        try await bench.wait("done") { bench.value("isBusy") as? Bool == false }
        let reply = bench.list("messages")[1]
        XCTAssertEqual(reply["body"] as? String, "都過了")
        XCTAssertEqual(reply["modelUsed"] as? String, "sample-model")
        XCTAssertNil(reply["state"] as? String)
        XCTAssertEqual(bench.object("topic")["continues"] as? Bool, true)
    }

    func testContinuationReflectsTheRunningRequestThroughProgressAndCompletion() async throws {
        try await open(Self.state(Self.exchange) {
            $0.sessionID = "existing"
            $0.sessionThrough = $0.messages.last?.id
        })
        XCTAssertEqual(bench.object("topic")["continues"] as? Bool, true)
        try await type("continue")
        try await bench.desk("submit")
        try await bench.wait("resumed and visible") {
            bench.runner.calls.count == 1 && bench.list("messages").count == 4 && bench.value("isBusy") as? Bool == true
        }
        XCTAssertEqual(bench.runner.calls[0].options.session?.resumeID, "existing")
        XCTAssertFalse(bench.host.archive.conversations[0].canContinueSession)
        XCTAssertEqual(bench.object("topic")["continues"] as? Bool, true)
        bench.runner.calls[0].progress("partial")
        try await bench.wait("stream") { bench.list("messages").last?["body"] as? String == "partial" }
        XCTAssertEqual(bench.object("topic")["continues"] as? Bool, true)
        bench.runner.answer(.success(CLIRunResult(text: "done", sessionID: "updated")))
        try await bench.wait("finished") { bench.value("isBusy") as? Bool == false }
        XCTAssertEqual(bench.object("topic")["continues"] as? Bool, true)
        try await type("stop this one", edit: 2)
        try await bench.desk("submit")
        try await bench.wait("resumed again") { bench.runner.calls.count == 2 && bench.value("isBusy") as? Bool == true }
        XCTAssertEqual(bench.runner.calls[1].options.session?.resumeID, "updated")
        XCTAssertEqual(bench.object("topic")["continues"] as? Bool, true)
        try await bench.desk("stop")
        try await bench.wait("cancelled") { bench.value("isBusy") as? Bool == false }
        XCTAssertEqual(bench.object("topic")["continues"] as? Bool, false)
    }

    func testRebuildingAMissingCopyDoesNotAdvertiseTheOldSessionDuringTheRound() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await open(Self.state(Self.exchange) {
            $0.workFolder = folder.path
            $0.sessionID = "old-copy"
            $0.sessionThrough = $0.messages.last?.id
        })
        XCTAssertTrue(bench.host.archive.conversations[0].canContinueSession)
        try await type("new copy")
        try await bench.desk("submit")
        try await bench.wait("copy created") {
            bench.runner.calls.count == 1 && bench.list("messages").count == 4 && bench.value("isBusy") as? Bool == true
        }
        XCTAssertNil(bench.runner.calls[0].options.session?.resumeID)
        XCTAssertEqual(bench.object("topic")["continues"] as? Bool, false)
        bench.runner.answer(.success(CLIRunResult(text: "ready", sessionID: "new-copy")))
        try await bench.wait("finished") { bench.value("isBusy") as? Bool == false }
        XCTAssertEqual(bench.object("topic")["continues"] as? Bool, true)
    }

    func testANewSessionIsNotAdvertisedAsContinuingWhileItRuns() async throws {
        try await open(Self.state(Self.exchange) {
            $0.sessionID = "stale"
            $0.sessionThrough = $0.messages.first?.id
        })
        try await type("start fresh")
        try await bench.desk("submit")
        try await bench.wait("fresh and visible") {
            bench.runner.calls.count == 1 && bench.list("messages").count == 4 && bench.value("isBusy") as? Bool == true
        }
        XCTAssertNil(bench.runner.calls[0].options.session?.resumeID)
        XCTAssertEqual(bench.object("topic")["continues"] as? Bool, false)
        bench.runner.answer(.success(CLIRunResult(text: "first", sessionID: "fresh")))
        try await bench.wait("finished") { bench.value("isBusy") as? Bool == false }
        XCTAssertEqual(bench.object("topic")["continues"] as? Bool, true)
    }

    func testAReplyThatFailsOrIsStoppedSaysSo() async throws {
        try await open()
        try await bench.refused("stop", code: "notWorking")
        try await type("一")
        try await bench.desk("submit")
        try await bench.wait("asked") { bench.runner.calls.count == 1 }
        bench.runner.acceptsStop = false
        try await bench.refused("stop", code: "failed")
        bench.runner.acceptsStop = true
        let answer = try await bench.desk("stop")
        XCTAssertNotNil(answer["notice"] as? String)
        // Not only "not busy": that is also what the page said before the round began.
        try await bench.wait("stopped") { bench.value("isBusy") as? Bool == false && bench.list("messages").count == 2 }
        XCTAssertEqual(bench.list("messages").last?["state"] as? String, "failed")
    }

    func testNothingIsSentThatTheMemberCannotTake() async throws {
        try await open()
        try await bench.refused("submit", code: "nothingToSend")
        try await type(" \n ")
        try await bench.refused("submit", code: "nothingToSend")
        let oversized = String(repeating: "字", count: 30_001)
        try await bench.refused("draft", ["text": oversized, "edit": 2], code: "draftTooLong")
        XCTAssertEqual(bench.host.draft(for: .claude), " \n ")
        // An overlong draft already in memory must still be refused at submit.
        bench.host.setDraft(oversized, for: .claude)
        try await bench.refused("submit", code: "failed")
        XCTAssertEqual(bench.host.draft(for: .claude).count, 30_001, "The draft stays.")
        XCTAssertTrue(bench.list("messages").isEmpty)
    }

    func testTheLastGraphemeAtTheDraftLimitIsKeptAfterARejectedEdit() async throws {
        try await open()
        let text = String(repeating: "字", count: 29_998) + "e\u{301}👩🏽‍💻"
        XCTAssertEqual(bench.value("draftLimit") as? Int, 30_000)
        try await type(text, edit: 7)
        try await bench.refused("draft", ["text": text + "尾", "edit": 8], code: "draftTooLong")
        try await bench.wait("draft") { bench.object("draft")["edit"] as? Int == 7 }
        XCTAssertEqual(bench.object("draft")["text"] as? String, text)
        XCTAssertEqual(bench.host.draft(for: .claude), text)
    }

    func testOnlyAStoppedReplyWithItsOwnTextNeedsAnInterruptionLabel() {
        let placeholder = ArchiveText.deskRunning.text(in: .english)
        var message = ChatMessage(role: .assistant, body: placeholder, delivery: .inProgress)
        XCTAssertFalse(message.needsInterruptionLabel)
        XCTAssertEqual(message.displayedBody(language: .english), placeholder)
        message.delivery = .interrupted
        XCTAssertFalse(message.needsInterruptionLabel)
        XCTAssertEqual(message.displayedBody(language: .zhTW), "回覆中斷，請先核對結果再決定是否重試。")
        XCTAssertEqual(message.displayedBody(language: .english), "Reply interrupted. Check the result before deciding whether to retry.")
        message.body = "partial answer"
        XCTAssertTrue(message.needsInterruptionLabel)
        XCTAssertEqual(message.displayedBody(language: .zhTW), "partial answer")
        message.delivery = .completed
        XCTAssertFalse(message.needsInterruptionLabel)
        message.role = .user
        message.delivery = .interrupted
        XCTAssertFalse(message.needsInterruptionLabel)
    }

    func testInterruptedPlaceholderIsTranslatedWithoutReplacingRealWordsOrTheArchive() async throws {
        let original = ArchiveText.deskRunning.text(in: .english)
        let partial = "我已完成前兩個段落，還要核對其餘文件。"
        let messages: [ChatMessage] = [
            ChatMessage(role: .user, body: original),
            ChatMessage(role: .assistant, body: original, delivery: .completed),
            ChatMessage(role: .assistant, body: partial, delivery: .inProgress),
            ChatMessage(role: .assistant, body: original, delivery: .inProgress)
        ]
        try await open(Self.state(messages))
        let rows = bench.list("messages")
        XCTAssertEqual(rows[0]["body"] as? String, original)
        XCTAssertEqual(rows[1]["body"] as? String, original)
        XCTAssertEqual(rows[2]["body"] as? String, partial)
        XCTAssertEqual(rows[3]["body"] as? String, "回覆中斷，請先核對結果再決定是否重試。")
        XCTAssertEqual(rows[3]["state"] as? String, "interrupted")
        XCTAssertTrue(bench.runner.calls.isEmpty)
        bench.host.state.archive.settings.language = .english
        try await bench.wait("English interrupt") {
            self.bench.list("messages")[3]["body"] as? String != rows[3]["body"] as? String
        }
        XCTAssertEqual(bench.list("messages")[3]["body"] as? String,
                       "Reply interrupted. Check the result before deciding whether to retry.")
        var recovered = messages
        recovered[2].delivery = .interrupted
        recovered[3].delivery = .interrupted
        XCTAssertEqual(bench.host.archive.conversations[0].messages, recovered)
    }

    func testAReplyLeftOverFromAnAppThatEndedIsNotShownAsRunning() async throws {
        try await open(Self.state([ChatMessage(role: .user, body: "跑"), ChatMessage(role: .assistant, body: "執行中", delivery: .inProgress)]))
        XCTAssertEqual(bench.list("messages")[1]["state"] as? String, "interrupted")
        bench.host.activity.busyAgents.insert(.claude)
        try await bench.wait("busy with other work") { bench.value("isBusy") as? Bool == true }
        XCTAssertEqual(bench.list("messages")[1]["state"] as? String, "interrupted")
    }

    // MARK: Attachments

    private func file(_ name: String, _ data: Data) throws -> String {
        let file = bench.root.appendingPathComponent(name)
        try data.write(to: file)
        return file.path
    }

    func testFilesAreAddedRemovedAndSent() async throws {
        try await open()
        let good = try file("需求.md", Data("三頁就好".utf8)), bad = try file("程式.bin", Data([0, 1, 2]))
        try await bench.refused("attach", ["files": [bad]], code: "failed")
        let answer = try await bench.desk("attach", ["files": [bad, good]])
        XCTAssertEqual(answer["added"] as? Int, 1)
        XCTAssertTrue((answer["problem"] as? String ?? "").contains("程式.bin"))
        try await bench.wait("chip") { (bench.value("attachments") as? [Any])?.count == 1 }
        let id = bench.host.attachments(for: .claude)[0].id.uuidString
        try await bench.refused("detach", ["attachment": UUID().uuidString], code: "noSuchAttachment")
        try await bench.desk("detach", ["attachment": id])
        try await bench.wait("no chip") { (bench.value("attachments") as? [Any])?.isEmpty == true }
        try await bench.desk("attach", ["files": [good]])
        try await bench.desk("submit")
        try await bench.wait("sent") { bench.runner.calls.count == 1 }
        XCTAssertTrue(bench.runner.calls[0].prompt.contains("三頁就好"))
        bench.runner.answer(.success(CLIRunResult(text: "好")))
        try await bench.wait("done") { bench.value("isBusy") as? Bool == false }
    }

    func testAPDFGoesToCodexWhenTheRunnerRendersItsPages() async throws {
        try await open(SampleTestCase.empty(), agent: .codex)
        bench.runner.rendersCodexPDF = true
        try await bench.desk("attach", ["files": [try file("菜單.pdf", Data("%PDF-1.4".utf8))]])
        try await bench.wait("attached") { (bench.value("attachments") as? [Any])?.count == 1 }
        XCTAssertNil(bench.value("attachmentProblem"))
        try await bench.desk("submit")
        try await bench.wait("sent") { bench.runner.calls.count == 1 }
        XCTAssertEqual(bench.runner.calls.first?.options.attachments.map { $0.attachment.kind }, [.pdf])
        bench.runner.answer(.success(CLIRunResult(text: "好")))
        try await bench.wait("done") { bench.value("isBusy") as? Bool == false }
    }

    func testAPDFForCodexIsRefusedBeforeItIsSent() async throws {
        try await open(SampleTestCase.empty(), agent: .codex)
        try await bench.desk("attach", ["files": [try file("菜單.pdf", Data("%PDF-1.4".utf8))]])
        try await bench.wait("warning") { bench.value("attachmentProblem") as? String != nil }
        XCTAssertTrue((bench.value("attachmentProblem") as? String ?? "").contains("這一版 Windows 還不能把 PDF 交給 Codex"))
        try await bench.refused("submit", code: "attachments")
        XCTAssertTrue(bench.runner.calls.isEmpty)
        bench.close()
        try await open()
        try await bench.desk("attach", ["files": [try file("菜單.pdf", Data("%PDF-1.4".utf8))]])
        XCTAssertNil(bench.value("attachmentProblem"), "Claude Code reads PDFs itself.")
    }

    // MARK: Topics

    func testTopicsAreOpenedRenamedAndLeft() async throws {
        var state = Self.state(Self.exchange)
        state.conversations.append(Conversation(id: SampleTestCase.id(2), agent: .claude, title: "舊的", messages: Self.exchange, updatedAt: .distantPast, archived: true, draft: "寫到一半"))
        try await open(state)
        XCTAssertEqual(bench.list("topics").map { $0["title"] as? String }, ["整理發版清單", "舊的"])
        let old = SampleTestCase.id(2).uuidString
        try await type("別弄丟")
        try await bench.call("desk.openTopic", ["topic": old])
        try await bench.wait("old topic") { bench.object("topic")["id"] as? String == old }
        XCTAssertEqual(bench.object("draft")["text"] as? String, "寫到一半")
        XCTAssertEqual(bench.host.archive.conversations.first { $0.title == "整理發版清單" }?.draft, "別弄丟")
        try await bench.refused("openTopic", ["topic": old], code: "alreadyOpen")
        try await bench.refused("openTopic", ["topic": UUID().uuidString], code: "noSuchTopic")
        try await bench.call("desk.renameTopic", ["topic": old, "title": "新名字"])
        try await bench.refused("renameTopic", ["topic": UUID().uuidString, "title": "x"], code: "noSuchTopic")
        try await bench.desk("newTopic")
        try await bench.wait("new topic") { bench.list("messages").isEmpty && bench.list("topics").count == 3 }
        XCTAssertTrue(bench.list("topics").contains { $0["title"] as? String == "新名字" && $0["isArchived"] as? Bool == true })
        try await bench.refused("newTopic", code: "stillEmpty")
    }

    func testOnlyInterruptedDeskOutputCannotStartMemoriesOrAdvertiseAResume() async throws {
        let partial = ChatMessage(role: .assistant, body: "尚未確認的輸出", delivery: .inProgress)
        try await open(Self.state([ChatMessage(role: .user, body: "整理清單"), partial]) {
            $0.sessionID = "stale"
            $0.sessionThrough = partial.id
        })
        XCTAssertEqual(bench.object("topic")["continues"] as? Bool, false)
        XCTAssertEqual(bench.object("topic")["canProposeMemories"] as? Bool, false)
        try await bench.refused("proposeMemories", ["topic": SampleTestCase.id(1).uuidString], code: "nothingToRemember")
        XCTAssertTrue(bench.runner.calls.isEmpty)
    }

    func testMemoriesAreProposedOnceThereIsAReply() async throws {
        try await open()
        try await bench.refused("proposeMemories", ["topic": SampleTestCase.id(1).uuidString], code: "nothingToRemember")
        bench.close()
        try await open(Self.state(Self.exchange))
        XCTAssertEqual(bench.object("topic")["canProposeMemories"] as? Bool, true)
        try await bench.call("desk.proposeMemories", ["topic": SampleTestCase.id(1).uuidString])
        try await bench.wait("asked") { bench.runner.calls.count == 1 && bench.object("topic")["isProposingMemories"] as? Bool == true }
        bench.runner.answer(.success(CLIRunResult(text: "[]")))
        // The member answers long after the call: the owner is told wherever they are.
        try await bench.wait("told") { bench.client.lines.contains { $0["event"] as? String == "notice" } }
        let notice = bench.client.lines.first { $0["event"] as? String == "notice" }?["with"] as? [String: Any]
        XCTAssertEqual(notice?["isProblem"] as? Bool, false)
    }

    // MARK: Model and folder

    func testModelAndEffortComeFromTheProgramsList() async throws {
        try await open()
        try await bench.refused("setModel", ["model": "unheard-of"], code: "noSuchModel")
        try await bench.desk("setModel", ["model": "haiku"])
        try await bench.wait("model") { bench.object("topic")["model"] as? String == "haiku" }
        XCTAssertEqual(bench.object("models")["efforts"] as? [String], ["low", "medium", "high"])
        try await bench.refused("setEffort", ["effort": "max"], code: "noSuchEffort")
        try await bench.desk("setEffort", ["effort": "low"])
        try await bench.desk("setModel", ["model": ""])
        bench.runner.models = [ModelChoice(id: "next", title: "Next", efforts: [], isDefault: true)]
        try await bench.desk("reloadModels")
        try await bench.wait("new list") { bench.object("models")["programDefault"] as? String == "Next" && bench.object("models")["isLoading"] as? Bool == false }
        XCTAssertEqual((bench.object("models")["choices"] as? [[String: String]])?.map { $0["id"] }, ["next"])
    }

    private func original() throws -> URL {
        let folder = bench.root.appendingPathComponent("tea-shop-site", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("old"), withIntermediateDirectories: true)
        for (name, text) in ["index.html": "<h1>茶</h1>\n", "old/menu-2019.html": "舊菜單\n", ".env": "KEY=1\n"] {
            try Data(text.utf8).write(to: folder.appendingPathComponent(name))
        }
        return folder
    }

    func testAFolderIsChosenAndWhatItsCopyLacksIsListed() async throws {
        try await open(Self.state(Self.exchange))
        let folder = try original()
        try await bench.refused("setFolder", ["path": bench.root.appendingPathComponent("nowhere").path], code: "noSuchFolder")
        try await bench.refused("setFolder", code: "sameFolder")
        try await bench.desk("setFolder", ["path": folder.path])
        try await bench.desk("look")
        try await bench.wait("withheld") { !((bench.object("withheld")["files"] as? [Any]) ?? []).isEmpty }
        let left = try XCTUnwrap(bench.object("withheld")["files"] as? [[String: Any]])
        XCTAssertEqual(left.map { $0["path"] as? String }, [".env"])
        XCTAssertEqual(left[0]["canRelease"] as? Bool, false)
        try await bench.refused("release", ["path": ".env", "isReleased": true], code: "noSuchFile")
        let place = try await bench.desk("folder")
        XCTAssertTrue((place["path"] as? String ?? "").hasSuffix("tea-shop-site"))
        try await bench.desk("setFolder")
        try await bench.wait("personal") { bench.object("topic")["workFolder"] as? String == "" }
        let personal = try await bench.desk("folder")
        XCTAssertTrue((personal["path"] as? String ?? "").contains("members/claude"))
    }

    func testAFileThatOnlyLooksSecretCanBeReleased() async throws {
        try await open(Self.state(Self.exchange))
        let folder = try original()
        try Data("token = ghp_\(String(repeating: "a1B2", count: 9))\n".utf8).write(to: folder.appendingPathComponent("notes.txt"))
        try await bench.desk("setFolder", ["path": folder.path])
        try await bench.desk("look")
        func notes() -> [String: Any]? { (bench.object("withheld")["files"] as? [[String: Any]])?.first { $0["path"] as? String == "notes.txt" } }
        try await bench.wait("withheld") { notes()?["canRelease"] as? Bool == true }
        for released in [true, false] {
            try await bench.desk("release", ["path": "notes.txt", "isReleased": released])
            try await bench.wait("released \(released)") { notes()?["isReleased"] as? Bool == released }
        }
    }

    // MARK: Changed files

    /// One round in which the member edits, adds and deletes a file.
    private func round(in folder: URL?) async throws {
        if let folder { try await bench.desk("setFolder", ["path": folder.path]) }
        bench.runner.edits = { work in
            try Data("<h1>新茶上市</h1>\n".utf8).write(to: work.appendingPathComponent("index.html"))
            try Data("素材\n".utf8).write(to: work.appendingPathComponent("cover.txt"))
            try? FileManager.default.removeItem(at: work.appendingPathComponent("old/menu-2019.html"))
        }
        try await type("改首頁")
        try await bench.desk("submit")
        let calls = bench.runner.calls.count
        try await bench.wait("asked") { bench.runner.calls.count > calls || !bench.runner.calls.isEmpty }
        bench.runner.answer(.success(CLIRunResult(text: "改好了")))
        try await bench.wait("done") { bench.value("isBusy") as? Bool == false && bench.object("changes")["canUndo"] as? Bool == true }
    }

    private var copyDirectory: URL {
        WorkspacePaths.folder(bench.data.appendingPathComponent("desk/copies", isDirectory: true), SampleTestCase.id(1))
    }

    #if os(Windows)
    func testDiscardRecyclesLongCopyAndUndoSnapshotWithoutAPermanentDeletionCommand() async throws {
        bench = try await DeskBench(Self.state(Self.exchange))
        let source = try original()
        try await round(in: source)
        let topic = try XCTUnwrap(bench.object("topic")["id"] as? String)
        let copy = copyDirectory
        let work = copy.appendingPathComponent("work", isDirectory: true)
        let note = work.appendingPathComponent("index.html")
        let before = try Data(contentsOf: note)
        let remove = try WindowsRecyclePageTests.addOversizedOutput(in: work)
        defer { remove() }
        let build = work.appendingPathComponent(".build", isDirectory: true)
        let deep = try XCTUnwrap(TransactionFiles().children(of: build).first)
        XCTAssertGreaterThanOrEqual(deep.path.utf16.count, 262)
        let bin = WorkspaceRecycleBin(root: bench.data)
        try await bench.refused("discardReviewed", ["topic": topic], code: "unknownCall")
        try await bench.refused("discardReviewed", ["topic": topic, "confirmation": UUID().uuidString, "erase": true],
                                code: "unknownCall")
        try await bench.refused("discard", ["topic": UUID().uuidString], code: "comparisonChanged")
        XCTAssertTrue(try bin.contents().isEmpty)
        XCTAssertEqual(try Data(contentsOf: note), before)
        XCTAssertEqual(bench.object("changes")["canUndo"] as? Bool, true)

        // The most recent files, including ignored build output, must still be recoverable.
        let newer = Data("Edited during the question".utf8)
        try newer.write(to: note)
        let answer = try await bench.desk("discard", ["topic": topic])
        XCTAssertNil(answer["question"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        let items = try bin.contents()
        let saved = try XCTUnwrap(items.first { $0.original.path == copy.path })
        let snapshot = WorkspacePaths.folder(bench.data.appendingPathComponent("desk/rounds"), SampleTestCase.id(1))
        XCTAssertTrue(items.contains { $0.original.path == snapshot.path && $0.canRestore })
        XCTAssertTrue(saved.canRestore)
        XCTAssertEqual(try Data(contentsOf: saved.location.appendingPathComponent("work/index.html")), newer)
        try await bench.refused("discardReviewed", ["topic": topic, "confirmation": saved.id.uuidString, "erase": true],
                                code: "unknownCall")
        try bin.restore(saved.id)
        XCTAssertEqual(try Data(contentsOf: note), newer)
        XCTAssertEqual(try TransactionFiles().entry(at: deep)?.kind, .directory)
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("index.html")), Data("<h1>茶</h1>\n".utf8))
    }

    func testBusyFileWinsOverLongPathAndDiscardCanRetryAfterRelease() async throws {
        var state = Self.state(Self.exchange)
        state.settings.language = .english
        bench = try await DeskBench(state)
        let source = try original()
        try await round(in: source)
        let copy = copyDirectory
        let work = copy.appendingPathComponent("work", isDirectory: true)
        let note = work.appendingPathComponent("index.html")
        let expected = "“\(copy.path.replacingOccurrences(of: "/", with: "\\"))”"
        let before = try Data(contentsOf: note)
        let remove = try WindowsRecyclePageTests.addOversizedOutput(in: work)
        defer { remove() }
        let topic = try XCTUnwrap(bench.object("topic")["id"] as? String)
        let bin = WorkspaceRecycleBin(root: bench.data)
        do {
            let close = try WindowsRecyclePageTests.hold(note)
            defer { close() }
            for _ in 0..<2 {
                do {
                    _ = try await bench.desk("discard", ["topic": topic])
                    XCTFail("Must report a refusal, not acknowledge a discard")
                } catch let error as HostError {
                    XCTAssertEqual(error.code, "failed")
                    XCTAssertTrue(error.message.contains(expected), error.message)
                    XCTAssertTrue(error.message.contains("in use") && error.message.contains("try again"), error.message)
                    XCTAssertFalse(error.message.contains("too long"), error.message)
                    XCTAssertFalse(error.message.contains("permanently"), error.message)
                }
                XCTAssertTrue(try bin.contents().isEmpty)
                XCTAssertEqual(try Data(contentsOf: note), before)
                XCTAssertEqual(bench.object("changes")["count"] as? Int, 3)
                XCTAssertEqual(bench.object("changes")["canUndo"] as? Bool, true)
                XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("index.html")), Data("<h1>茶</h1>\n".utf8))
            }
        }
        try await bench.desk("discard", ["topic": topic])
        let saved = try XCTUnwrap(bin.contents().first { $0.original.path == copy.path })
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertEqual(try Data(contentsOf: saved.location.appendingPathComponent("work/index.html")), before)
        try bin.restore(saved.id)
        XCTAssertEqual(try Data(contentsOf: note), before)
    }

    private func skipOnlyDeletion(language: InterfaceLanguage, session: String?) async throws -> String {
        var initial = Self.state(Self.exchange)
        initial.settings.language = language
        try await open(initial)
        let folder = try original()
        try await bench.desk("setFolder", ["path": folder.path])
        let name = "old/menu-2019.html"
        bench.runner.edits = { try FileManager.default.removeItem(at: $0.appendingPathComponent(name)) }
        try await type("刪除舊檔")
        try await bench.desk("submit")
        try await bench.wait("deletion") { bench.runner.calls.count == 1 }
        bench.runner.answer(.success(CLIRunResult(text: "已經刪除", sessionID: session)))
        try await bench.wait("proposal") { bench.value("isBusy") as? Bool == false && bench.object("changes")["count"] as? Int == 1 }
        bench.runner.edits = { _ in }
        let old = folder.appendingPathComponent(name)
        let link = try protectWithHardLink(old)
        let topic = try XCTUnwrap(bench.object("topic")["id"] as? String)
        let result = try await bench.desk("applyReviewed", ["topic": topic])
        let question = try XCTUnwrap(result["question"] as? [String: Any])
        XCTAssertTrue(try XCTUnwrap(question["remaining"] as? [Any]).isEmpty)
        XCTAssertTrue(bench.host.archive.conversations[0].sessionNotes.isEmpty)
        let ticket = try XCTUnwrap(question["number"] as? String)
        let done = try await bench.desk("applyReviewed", ["topic": topic, "confirmation": ticket])
        XCTAssertEqual(done["applied"] as? Bool, true)
        XCTAssertEqual(done["notice"] as? String, language == .english
                       ? "Kept 1 file. No other changes." : "已保留 1 個檔案，沒有其他變更。")
        for file in [old, link] { XCTAssertEqual(try Data(contentsOf: file), Data("舊菜單\n".utf8)) }
        let notes = bench.host.archive.conversations[0].sessionNotes
        XCTAssertEqual(notes.count, 1)
        XCTAssertFalse(notes.joined().contains(folder.path))
        return name
    }

    func testOnlyKeptFilesInFreshDeskPromptAndRetryAfterFailure() async throws {
        let name = try await skipOnlyDeletion(language: .zhTW, session: nil)
        for count in 2...3 {
            try await type("核對結果", edit: count)
            try await bench.desk("submit")
            try await bench.wait("new request") { bench.runner.calls.count == count }
            let call = bench.runner.calls[count - 1]
            XCTAssertNil(call.options.session?.resumeID)
            XCTAssertTrue(call.prompt.contains(name))
            XCTAssertTrue(call.prompt.contains("硬連結"))
            XCTAssertTrue(call.prompt.contains("保留"))
            if count == 2 { bench.runner.answer(.failure(NativeCLIError.cancelled)) }
            else { bench.runner.answer(.success(CLIRunResult(text: "已確認"))) }
            try await bench.wait("finished") { !bench.host.isBusy(.claude) }
            XCTAssertEqual(bench.host.archive.conversations[0].sessionNotes.isEmpty, count == 3)
        }
    }

    func testOnlyKeptFilesInResumedDeskAndItsFallback() async throws {
        let name = try await skipOnlyDeletion(language: .english, session: "continuation")
        try await type("Check the actual files", edit: 2)
        try await bench.desk("submit")
        try await bench.wait("resumed") { bench.runner.calls.count == 2 }
        let call = bench.runner.calls[1]
        XCTAssertEqual(call.options.session?.resumeID, "continuation")
        for prompt in [call.prompt, try XCTUnwrap(call.options.session?.fallbackPrompt)] {
            XCTAssertEqual(prompt.components(separatedBy: name).count, 2)
            XCTAssertTrue(prompt.contains("hard links"))
        }
        bench.runner.answer(.success(CLIRunResult(text: "Checked")))
        try await bench.wait("finished") { !bench.host.isBusy(.claude) }
        XCTAssertTrue(bench.host.archive.conversations[0].sessionNotes.isEmpty)
    }

    func testChangingFoldersClearsTheRealRetainedListOnlyAfterSuccess() async throws {
        let name = try await skipOnlyDeletion(language: .english, session: "continuation")
        let original = try XCTUnwrap(bench.host.archive.conversations.first?.workFolder)
        try await bench.refused("setFolder", ["path": original], code: "sameFolder")
        try await bench.refused("setFolder", ["path": bench.root.appendingPathComponent("missing").path], code: "noSuchFolder")
        XCTAssertTrue(bench.host.archive.conversations[0].sessionNotes.joined().contains(name))
        let other = bench.root.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        try await bench.desk("setFolder", ["path": other.path])
        XCTAssertTrue(bench.host.archive.conversations[0].sessionNotes.isEmpty)
        try await type("Check this folder", edit: 2)
        try await bench.desk("submit")
        try await bench.wait("new folder") { bench.runner.calls.count == 2 }
        let call = bench.runner.calls[1]
        bench.runner.answer(.success(CLIRunResult(text: "Checked")))
        try await bench.wait("finished") { !bench.host.isBusy(.claude) }
        XCTAssertNil(call.options.session?.resumeID)
        XCTAssertFalse(call.prompt.contains(name))
        XCTAssertFalse(try XCTUnwrap(call.options.session?.fallbackPrompt).contains(name))
    }

    func testDeskRequiresCurrentTopicAndARealTicketToSkipProtectedDeletion() async throws {
        try await open(Self.state(Self.exchange))
        let folder = try original()
        try await round(in: folder)
        let old = folder.appendingPathComponent("old/menu-2019.html")
        let link = try protectWithHardLink(old)
        let added = folder.appendingPathComponent("cover.txt")
        let topic = try XCTUnwrap(bench.object("topic")["id"] as? String)
        try await bench.refused("apply", code: "failed")
        try await bench.refused("applyReviewed", ["topic": UUID().uuidString], code: "comparisonChanged")
        let first = try await bench.desk("applyReviewed", ["topic": topic])
        XCTAssertEqual(first["applied"] as? Bool, false)
        let ask = try XCTUnwrap(first["question"] as? [String: Any])
        let kept = try XCTUnwrap((ask["kept"] as? [[String: String]])?.first)
        XCTAssertEqual(kept["path"], old.path)
        XCTAssertFalse(try XCTUnwrap(kept["reason"]).isEmpty)
        let firstTicket = try XCTUnwrap(ask["number"] as? String)
        let next = try await bench.desk("applyReviewed", ["topic": topic])
        let nextTicket = try XCTUnwrap((next["question"] as? [String: Any])?["number"] as? String)
        XCTAssertNotEqual(nextTicket, firstTicket)
        try await bench.refused("applyReviewed", ["topic": topic, "confirmation": firstTicket], code: "filesChanged")
        XCTAssertTrue(bench.host.archive.conversations[0].sessionNotes.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: added.path))
        let fresh = try await bench.desk("applyReviewed", ["topic": topic])
        let ticket = try XCTUnwrap((fresh["question"] as? [String: Any])?["number"] as? String)
        let done = try await bench.desk("applyReviewed", ["topic": topic, "confirmation": ticket])
        XCTAssertEqual(done["applied"] as? Bool, true)
        XCTAssertTrue((done["notice"] as? String ?? "").contains("2"))
        let note = try XCTUnwrap(bench.host.archive.conversations[0].sessionNotes.first)
        XCTAssertTrue(note.contains("old/menu-2019.html"))
        XCTAssertFalse(note.contains("cover.txt"))
        XCTAssertEqual(try Data(contentsOf: added), Data("素材\n".utf8))
        for file in [old, link] { XCTAssertEqual(try Data(contentsOf: file), Data("舊菜單\n".utf8)) }
    }
    #endif

    func testChangesAreReadAppliedAndUndone() async throws {
        try await open(Self.state(Self.exchange))
        let folder = try original()
        try await bench.refused("apply", code: "nothingChanged")
        try await bench.refused("undo", code: "nothingToUndo")
        try await round(in: folder)
        let files = try XCTUnwrap(bench.object("changes")["files"] as? [[String: String]])
        XCTAssertEqual(Set(files.map { "\($0["kind"]!) \($0["path"]!)" }), ["modified index.html", "added cover.txt", "deleted old/menu-2019.html"])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("index.html"), encoding: .utf8), "<h1>茶</h1>\n")
        let sides = try await bench.desk("preview", ["path": "index.html"])
        XCTAssertEqual(sides["before"] as? String, "<h1>茶</h1>\n")
        XCTAssertEqual(sides["after"] as? String, "<h1>新茶上市</h1>\n")
        try await bench.refused("preview", ["path": "../elsewhere"], code: "failed")
        try await bench.refused("setFolder", code: "failed")
        let applied = try await bench.desk("apply")
        XCTAssertTrue((applied["notice"] as? String ?? "").contains("3"))
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("index.html"), encoding: .utf8), "<h1>新茶上市</h1>\n")
        try await bench.wait("in step") { bench.object("changes")["count"] as? Int == 0 }
        let undone = try await bench.desk("undo")
        XCTAssertNotNil(undone["notice"] as? String)
        XCTAssertNil(undone["review"] as? [Any])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("index.html"), encoding: .utf8), "<h1>茶</h1>\n")
    }

    func testAConflictIsReportedAndADiscardedCopyLeavesTheOriginalAlone() async throws {
        try await open(Self.state(Self.exchange))
        let folder = try original()
        try await round(in: folder)
        try Data("別人改過\n".utf8).write(to: folder.appendingPathComponent("index.html"))
        try await bench.refused("apply", code: "failed")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("index.html"), encoding: .utf8), "別人改過\n")
        try await bench.desk("discard")
        try await bench.wait("discarded") { bench.object("changes")["count"] as? Int == 0 }
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("index.html"), encoding: .utf8), "別人改過\n")
        try await bench.refused("discard", code: "nothingChanged")
    }

    func testARoundThatWasCutOffIsUndoneFileByFile() async throws {
        try await open(Self.state(Self.exchange))
        let topic = SampleTestCase.id(1)
        // What a quit in the middle of a round in the personal folder leaves behind.
        let before = try DeskWorkspace(root: bench.data.appendingPathComponent("desk"), trashSnapshot: { $0 })
        let home = try before.personalFolder(.claude)
        try Data("原本\n".utf8).write(to: home.appendingPathComponent("a.txt"))
        try before.beginRound(topic: topic, agent: .claude, original: "")
        try Data("改過\n".utf8).write(to: home.appendingPathComponent("a.txt"))
        try Data("新的\n".utf8).write(to: home.appendingPathComponent("b.txt"))
        bench.host.desk.engine.recoverInterruptedRounds()
        try await bench.desk("look")
        try await bench.wait("undo") { bench.object("changes")["canUndo"] as? Bool == true }
        let asked = try await bench.desk("undo")
        XCTAssertEqual((asked["review"] as? [[String: String]])?.map { $0["path"] }, ["a.txt", "b.txt"])
        XCTAssertNil(asked["notice"] as? String)
        try await bench.refused("undoFiles", ["topic": topic.uuidString, "paths": [String]()], code: "nothingToUndo")
        try await bench.refused("undoFiles", ["topic": topic.uuidString, "paths": ["c.txt"]], code: "failed")
        try await bench.desk("undoFiles", ["topic": topic.uuidString, "paths": ["a.txt"]])
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("a.txt"), encoding: .utf8), "原本\n")
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("b.txt"), encoding: .utf8), "新的\n")
    }

    // MARK: Recovery

    private func leaveRecord(_ text: String) throws -> URL {
        let rounds = bench.data.appendingPathComponent("desk/rounds", isDirectory: true)
        #if os(Windows)
        let round = try WorkspacePaths.resolve(rounds, SampleTestCase.id(1), reserve: true)
        #else
        let round = WorkspacePaths.folder(rounds, SampleTestCase.id(1))
        #endif
        try FileManager.default.createDirectory(at: round, withIntermediateDirectories: true)
        let record = round.appendingPathComponent("undo.json")
        try Data(text.utf8).write(to: record)
        return record
    }

    /// The record of an undo that was rolled back but not cleared away.
    static func record(for folder: URL) throws -> String {
        let path = String(decoding: try JSONEncoder().encode(folder.standardizedFileURL.path), as: UTF8.self)
        return "{\"id\":\"\(SampleTestCase.id(9).uuidString)\",\"destination\":\(path),\"edits\":[],\"snapshots\":[],\"rolledBack\":true}"
    }

    func testRecoveryHidesAnEarlierChangeListAndRejectsStaleActions() async throws {
        try await open(Self.state(Self.exchange))
        let folder = try original()
        try await round(in: folder)
        XCTAssertEqual(bench.object("changes")["count"] as? Int, 3)
        let record = try leaveRecord("not a journal")
        try await bench.desk("look")
        try await bench.wait("no changes while recovering") { bench.value("recovery") != nil && bench.value("changes") == nil }
        for action in ["apply", "discard", "undo"] { try await bench.refused(action, code: "needsRecovery") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("cover.txt").path))
    }

    private func comparisonFailure(english: Bool = false) async throws -> (URL, URL, [String: Any]) {
        var saved = Self.state(Self.exchange)
        if english { saved.settings.language = .english }
        try await open(saved)
        let folder = try original()
        try await round(in: folder)
        let copy = copyDirectory.appendingPathComponent("work")
        let extra = copy.appendingPathComponent(".env")
        // Stabilize the synthetic message IDs and dates before the host produces the samples.
        var topic = bench.host.archive.conversations[0]
        for index in topic.messages.indices {
            topic.messages[index].id = SampleTestCase.id(index + 100)
            topic.messages[index].createdAt = SampleTestCase.now.addingTimeInterval(Double(index) * 60)
        }
        topic.updatedAt = SampleTestCase.now.addingTimeInterval(240)
        bench.host.state.archive.conversations[0] = topic
        try Data("fixture-only".utf8).write(to: extra)
        try await bench.desk("look")
        try await bench.wait("failed comparison") { bench.value("comparisonProblem") != nil && bench.value("changes") == nil }
        let reason = try XCTUnwrap(bench.value("comparisonProblem") as? String)
        XCTAssertTrue(reason.contains(".env"), reason)
        XCTAssertTrue(reason.contains(english ? "Changes are unknown" : "尚未確認變更"), reason)
        if english { XCTAssertNil(reason.range(of: #"\p{Han}"#, options: .regularExpression), reason) }
        let offer = bench.object("comparisonActions")
        let revealed = try XCTUnwrap(offer["copy"] as? String)
        XCTAssertEqual(try HostBench.canonicalTestPath(revealed), try HostBench.canonicalTestPath(copy.path))
        XCTAssertEqual(offer["canUndo"] as? Bool, true)
        let number = try XCTUnwrap(offer["number"] as? Int)
        return (folder, extra, ["topic": SampleTestCase.id(1).uuidString, "comparison": number])
    }

    func testAnEnglishComparisonFailureCanBeRetriedWithoutApprovingOldChanges() async throws {
        let (folder, extra, shown) = try await comparisonFailure(english: true)
        try await bench.sample("desk-compare-english")
        for action in ["apply", "discard", "undo"] { try await bench.refused(action, code: "comparisonFailed") }
        try await bench.refused("apply", shown, code: "comparisonFailed")
        try await bench.refused("preview", ["path": "index.html"], code: "comparisonFailed")
        try FileManager.default.removeItem(at: extra)
        try await bench.refused("discard", shown, code: "comparisonChanged")
        try await bench.desk("look")
        try await bench.wait("live changes") { bench.object("changes")["count"] as? Int == 3 && bench.value("comparisonProblem") == nil }
        XCTAssertNil(bench.value("comparisonActions"))
        try await bench.refused("undo", shown, code: "comparisonChanged")
        try await bench.desk("apply")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("index.html"), encoding: .utf8), "<h1>新茶上市</h1>\n")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(".env"), encoding: .utf8), "KEY=1\n")
    }

    func testConfirmedDiscardDuringFailedComparisonIsScopedToTheShownTopic() async throws {
        let (folder, extra, shown) = try await comparisonFailure()
        try await bench.sample("desk-compare-blocked")
        var wrong = shown
        wrong["topic"] = UUID().uuidString
        try await bench.refused("discard", wrong, code: "comparisonChanged")
        wrong = shown
        wrong["comparison"] = -1
        try await bench.refused("discard", wrong, code: "comparisonChanged")
        XCTAssertTrue(FileManager.default.fileExists(atPath: extra.path))
        try await bench.desk("discard", shown)
        XCTAssertFalse(FileManager.default.fileExists(atPath: extra.path))
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("index.html"), encoding: .utf8), "<h1>茶</h1>\n")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(".env"), encoding: .utf8), "KEY=1\n")
    }

    func testConfirmedUndoDuringFailedComparisonUsesTheSnapshot() async throws {
        let (folder, extra, shown) = try await comparisonFailure()
        try await bench.desk("undo", shown)
        XCTAssertFalse(FileManager.default.fileExists(atPath: extra.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: extra.deletingLastPathComponent().appendingPathComponent("old/menu-2019.html").path))
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("index.html"), encoding: .utf8), "<h1>茶</h1>\n")
    }

    #if os(Windows)
    /// Unlike the legacy Windows writer, the new workspace checks all parent
    /// directories before its first write. A rejected edit remains in the copy.
    func testReplacingAFileByAFolderDoesNotPartiallyWriteOtherEdits() async throws {
        try await open(Self.state(Self.exchange))
        let folder = try original()
        let file = folder.appendingPathComponent("data")
        let sibling = folder.appendingPathComponent("a.txt")
        try Data("old".utf8).write(to: file)
        try Data("before".utf8).write(to: sibling)
        try await bench.desk("setFolder", ["path": folder.path])
        bench.runner.edits = { work in
            let target = work.appendingPathComponent("data")
            try FileManager.default.removeItem(at: target)
            let sub = target.appendingPathComponent("sub")
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            try Data("new".utf8).write(to: sub.appendingPathComponent("note.txt"))
            try Data("after".utf8).write(to: work.appendingPathComponent("a.txt"))
        }
        try await type("把單一資料檔整理到目錄")
        try await bench.desk("submit")
        try await bench.wait("asked") { bench.runner.calls.count == 1 }
        bench.runner.answer(.success(CLIRunResult(text: "改好了")))
        try await bench.wait("changed") { bench.object("changes")["count"] as? Int == 3 && bench.value("isBusy") as? Bool == false }
        let work = try XCTUnwrap(bench.host.desk.engine.folderURL(for: .claude))
        let nested = work.appendingPathComponent("data/sub/note.txt")
        for _ in 0..<2 {
            do {
                try await bench.desk("apply")
                XCTFail("An existing file cannot be used as a parent folder")
            } catch let error as HostError {
                XCTAssertEqual(error.code, "failed")
                XCTAssertTrue(error.message.contains("data"), error.message)
            }
            XCTAssertEqual(try Data(contentsOf: file), Data("old".utf8))
            XCTAssertEqual(try Data(contentsOf: sibling), Data("before".utf8))
            XCTAssertEqual(try Data(contentsOf: nested), Data("new".utf8))
            XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("a.txt")), Data("after".utf8))
            XCTAssertNil(bench.value("recovery"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: work.deletingLastPathComponent().appendingPathComponent("write-back.json").path))
        }
        try await bench.desk("undo")
        XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("data")), Data("old".utf8))
        XCTAssertEqual(try Data(contentsOf: file), Data("old".utf8))
        XCTAssertEqual(try Data(contentsOf: sibling), Data("before".utf8))
    }

    func testNonDirectoryInsteadOfTheCopyHasNoApprovalNumber() async throws {
        let (_, extra, shown) = try await comparisonFailure()
        let work = extra.deletingLastPathComponent()
        try FileManager.default.moveItem(at: work, to: bench.root.appendingPathComponent("parked-work"))
        try Data("owner".utf8).write(to: work)
        try await bench.refused("discard", shown, code: "comparisonChanged")
        try await bench.desk("look")
        try await bench.wait("unavailable copy") {
            bench.value("comparisonProblem") != nil && bench.object("comparisonActions")["number"] == nil
        }
        XCTAssertNotNil(bench.object("comparisonActions")["copy"])
        XCTAssertEqual(bench.object("comparisonActions")["canUndo"] as? Bool, false)
        try await bench.sample("desk-compare-unavailable")
        for action in ["apply", "discard", "undo"] { try await bench.refused(action, code: "comparisonFailed") }
        XCTAssertEqual(try Data(contentsOf: work), Data("owner".utf8))
    }

    func testReplacingTheCopyAtTheSamePathRevokesDiscardAndUndo() async throws {
        let (folder, extra, shown) = try await comparisonFailure()
        let work = extra.deletingLastPathComponent()
        let parked = bench.root.appendingPathComponent("parked-work")
        try FileManager.default.moveItem(at: work, to: parked)
        try FileManager.default.copyItem(at: parked, to: work)
        let note = work.appendingPathComponent("owner.txt")
        try Data("owner".utf8).write(to: note)
        for action in ["discard", "undo"] { try await bench.refused(action, shown, code: "comparisonChanged") }
        XCTAssertEqual(try Data(contentsOf: note), Data("owner".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: parked.appendingPathComponent(".env").path))
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("index.html"), encoding: .utf8), "<h1>茶</h1>\n")
        try await bench.desk("look")
        try await bench.wait("replacement receipt") { bench.object("comparisonActions")["number"] as? Int != shown["comparison"] as? Int }
        XCTAssertNotNil(bench.object("comparisonActions")["number"])
    }
    #endif

    func testChangingTheFailureRevokesThePreviousConfirmation() async throws {
        let (_, extra, shown) = try await comparisonFailure()
        let baseline = extra.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("baseline")
        try FileManager.default.moveItem(at: baseline, to: bench.root.appendingPathComponent("saved-baseline"))
        for action in ["undo", "discard"] { try await bench.refused(action, shown, code: "comparisonChanged") }
        try await bench.desk("look")
        try await bench.wait("snapshot unavailable") { bench.object("comparisonActions")["canUndo"] as? Bool == false }
        XCTAssertTrue(FileManager.default.fileExists(atPath: extra.path))
        XCTAssertNotEqual(bench.object("comparisonActions")["number"] as? Int, shown["comparison"] as? Int)
    }

    func testMissingBaselineIsExplainedAndCannotBeDiscarded() async throws {
        try await open(Self.state(Self.exchange))
        let folder = try original()
        try await round(in: folder)
        let copy = copyDirectory
        let baseline = copy.appendingPathComponent("baseline"), saved = bench.root.appendingPathComponent("saved")
        try FileManager.default.moveItem(at: baseline, to: saved)
        try await bench.desk("look")
        try await bench.wait("cannot compare") { bench.value("comparisonProblem") != nil && bench.value("changes") == nil }
        XCTAssertTrue((bench.value("comparisonProblem") as? String)?.contains("baseline") == true)
        for action in ["apply", "discard", "undo"] { try await bench.refused(action, code: "comparisonFailed") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.appendingPathComponent("work/cover.txt").path))
        try await bench.call("settings.setLanguage", ["value": "en"])
        try await bench.desk("look")
        try await bench.wait("English message") { (bench.value("comparisonProblem") as? String)?.contains("Changes are unknown") == true }
        let reason = try XCTUnwrap(bench.value("comparisonProblem") as? String)
        XCTAssertTrue(reason.contains("baseline"), reason)
        XCTAssertNil(reason.range(of: #"\p{Han}"#, options: .regularExpression), reason)
        try FileManager.default.moveItem(at: saved, to: baseline)
        try await bench.desk("look")
        try await bench.wait("compared again") { bench.object("changes")["count"] as? Int == 3 && bench.value("comparisonProblem") == nil }
    }

    func testAnOperationThatWasCutOffBlocksSendingUntilItIsRecovered() async throws {
        try await open(Self.state(Self.exchange))
        try await bench.refused("recover", code: "nothingToRecover")
        let home = try XCTUnwrap(bench.host.desk.engine.folderURL(for: .claude))
        _ = try leaveRecord(Self.record(for: home))
        try await bench.desk("look")
        try await bench.wait("notice") { bench.object("recovery")["action"] as? String == "recover" }
        try await type("還在嗎")
        try await bench.refused("submit", code: "needsRecovery")
        try await bench.refused("finishRecovery", ["recovery": try XCTUnwrap(bench.object("recovery")["number"] as? Int)], code: "nothingToRecover")
        let answer = try await bench.desk("recover")
        XCTAssertNotNil(answer["notice"] as? String)
        try await bench.wait("cleared") { bench.value("recovery") == nil }
    }

    func testARecordThatCannotBeReadIsClearedOnlyWhenItIsTheOneTheOwnerSaw() async throws {
        try await open(Self.state(Self.exchange))
        let record = try leaveRecord("not a record")
        try await bench.desk("look")
        try await bench.wait("notice") { bench.object("recovery")["action"] as? String == "inspectUnavailable" }
        XCTAssertEqual(bench.object("recovery")["canFinishManually"] as? Bool, true)
        let number = try XCTUnwrap(bench.object("recovery")["number"] as? Int)
        try await bench.refused("finishRecovery", ["recovery": number + 1], code: "recoveryChanged")
        try Data("changed meanwhile".utf8).write(to: record)
        try await bench.refused("finishRecovery", ["recovery": number], code: "failed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.path))
        try await bench.wait("new notice") { bench.object("recovery")["number"] as? Int != number }
        try await bench.desk("finishRecovery", ["recovery": try XCTUnwrap(bench.object("recovery")["number"] as? Int)])
        try await bench.wait("cleared") { bench.value("recovery") == nil }
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.path))
    }

    // MARK: The way out, and members that cannot work

    func testTheHandOverCarriesNoConversation() async throws {
        try await open(Self.state(Self.exchange))
        let app = try await bench.desk("app")
        XCTAssertEqual(app["link"] as? String, "claude://code/new")
        bench.host.preferences.setWorkspacePath(bench.root.appendingPathComponent("gone").path)
        try await bench.refused("app", code: "failed")
        var state = SampleTestCase.empty()
        state.members[0].executor = .antigravity
        bench.close()
        try await open(state)
        let other = try await bench.desk("app")
        XCTAssertNil(other["link"] as? String)
        XCTAssertEqual(other["name"] as? String, "Antigravity")
    }

    func testAMemberWithoutAProgramSaysWhyAndTakesNothing() async throws {
        var state = Self.state(Self.exchange)
        // A program only a later version knows.
        var card = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state.members[0])) as? [String: Any])
        card["executor"] = "Future CLI"
        state.members[0] = try JSONDecoder().decode(MemberCard.self, from: JSONSerialization.data(withJSONObject: card))
        try await open(state)
        XCTAssertEqual(bench.object("member")["isAvailable"] as? Bool, false)
        XCTAssertFalse((bench.object("member")["notice"] as? String ?? "").isEmpty)
        try await type("在嗎")
        try await bench.refused("submit", code: "unavailable")
        try await bench.refused("app", code: "unavailable")
        try await bench.refused("proposeMemories", ["topic": SampleTestCase.id(1).uuidString], code: "nothingToRemember")
        try await bench.refused("submit", ["agent": "nobody"], code: "noSuchMember")
    }
}
