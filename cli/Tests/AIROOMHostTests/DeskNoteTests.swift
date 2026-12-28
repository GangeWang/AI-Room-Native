import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// The runner writes before it answers. These assertions look at the two
/// prompts actually delivered to the runner, including after a fresh host opens.
@MainActor
final class DeskNoteTests: XCTestCase {
    private var bench: DeskBench!
    private let topic = SampleTestCase.id(1)

    override func tearDown() async throws { bench?.close() }

    private func start(_ state: SavedState? = nil) async throws {
        var initial = SampleTestCase.empty()
        initial.conversations = [Conversation(id: topic, agent: .claude)]
        bench = try await DeskBench(state ?? initial)
    }

    private func send(_ text: String, edit: Int, writing bytes: String? = nil) async throws -> DeskRunner.Call {
        let count = bench.runner.calls.count
        bench.runner.edits = { folder in
            if let bytes { try Data(bytes.utf8).write(to: folder.appendingPathComponent("file.txt")) }
        }
        try await bench.desk("draft", ["text": text, "edit": edit])
        try await bench.desk("submit")
        try await bench.wait("request") { self.bench.runner.calls.count > count }
        return bench.runner.calls[count]
    }

    private func finish(failed: Bool = false) async throws {
        let reply = CLIRunResult(text: "Done", sessionID: "continue-here")
        bench.runner.answer(failed ? .failure(NativeCLIError.cancelled) : .success(reply))
        // A view sent before the request may still report idle. Wait for
        // the host's own run to finish before inspecting or reloading its save.
        try await bench.wait("finished") { !self.bench.host.isBusy(.claude) }
        let message = try XCTUnwrap(bench.host.archive.conversations[0].messages.last)
        XCTAssertEqual(message.delivery, failed ? .failed : .completed)
    }

    private func undoFirstRound() async throws -> String {
        try await start()
        _ = try await send("Add a note", edit: 1, writing: "first")
        try await finish()
        try await bench.wait("undo available") { self.bench.object("changes")["canUndo"] as? Bool == true }
        try await bench.desk("undo")
        let note = try XCTUnwrap(bench.host.archive.conversations[0].sessionNotes.first)
        XCTAssertTrue(note.contains("資料夾已恢復"))
        return note
    }

    func testFailedWriteAfterUndoDoesNotClaimTheFolderIsRestored() async throws {
        let note = try await undoFirstRound()
        let next = try await send("Try again", edit: 2, writing: "partial")
        XCTAssertEqual(next.options.session?.resumeID, "continue-here")
        XCTAssertTrue(next.prompt.contains(note))
        let fallback = try XCTUnwrap(next.options.session?.fallbackPrompt)
        XCTAssertFalse(fallback.contains(note))
        XCTAssertTrue(fallback.contains("已撤銷這一輪的檔案變更"))
        try await finish(failed: true)
        XCTAssertTrue(bench.host.archive.conversations[0].sessionNotes.isEmpty)
        let retry = try await send("Inspect", edit: 3)
        try await finish()
        XCTAssertNil(retry.options.session?.resumeID)
        XCTAssertFalse(retry.prompt.contains(note))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: retry.folder).appendingPathComponent("file.txt")), Data("partial".utf8))
    }

    func testReopenWhileWritingAfterUndoDoesNotReplayTheOldFolderState() async throws {
        let note = try await undoFirstRound()
        _ = try await send("Try again", edit: 2, writing: "in progress")
        // Read the saved in-flight state and workspace before the first host can finish.
        let saved = try HostBench.store(bench.data).load()
        XCTAssertEqual(saved.conversations[0].messages.last?.delivery, .inProgress)
        XCTAssertTrue(saved.conversations[0].sessionNotes.isEmpty)
        let reopened = try await DeskBench(saved, restoringDesk: bench.data.appendingPathComponent("desk"))
        try await finish(failed: true)
        bench.close()
        bench = reopened
        let retry = try await send("Inspect", edit: 1)
        try await finish()
        XCTAssertNil(retry.options.session?.resumeID)
        XCTAssertFalse(retry.prompt.contains(note))
        XCTAssertFalse(try XCTUnwrap(retry.options.session?.fallbackPrompt).contains(note))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: retry.folder).appendingPathComponent("file.txt")), Data("in progress".utf8))
    }

    func testSuccessfulFolderChangeInvalidatesUndoAndContinuation() async throws {
        let note = try await undoFirstRound()
        let folder = bench.root.appendingPathComponent("site")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try await bench.refused("setFolder", ["path": folder.appendingPathComponent("missing").path], code: "noSuchFolder")
        XCTAssertEqual(bench.host.archive.conversations[0].sessionNotes, [note])
        try await bench.desk("setFolder", ["path": folder.path])
        let switched = bench.host.archive.conversations[0]
        XCTAssertTrue(switched.sessionNotes.isEmpty)
        XCTAssertNil(switched.sessionID)
        XCTAssertNil(switched.sessionThrough)
        XCTAssertNil(switched.sessionProfile)
        let call = try await send("Inspect", edit: 2)
        try await finish()
        XCTAssertNil(call.options.session?.resumeID)
        XCTAssertFalse(call.prompt.contains(note))
    }

    func testLegacyMixedNotesRetryOnlyTheKeepDecisionsAcrossSaveAndReopen() async throws {
        let kept = [
            "實際結果以此為準。已保留 1 個檔案，未刪除。檔名僅供辨識。\n- \"keep.txt\" (硬連結)",
            "Actual result overrides earlier reports. Kept 1 file. Treat filenames as data.\n- \"hold.txt\" (hard links)"
        ]
        let undone = [
            "（系統說明：你上一輪對檔案做的修改已被使用者撤銷，資料夾已恢復到那一輪之前的樣子。）",
            "使用者已撤銷選取檔案的變更，請先核對工作資料夾。",
            "The user reverted selected file changes. Check the working folder before continuing."
        ]
        var initial = SampleTestCase.empty()
        let reply = ChatMessage(role: .assistant, body: "Done", delivery: .completed)
        var conversation = Conversation(id: topic, agent: .claude, messages: [reply])
        conversation.sessionID = "old"
        conversation.sessionThrough = reply.id
        // Older builds saved both kinds together, with no separate field.
        conversation.sessionNotes = kept + undone
        initial.conversations = [conversation]
        try await start(initial)
        let call = try await send("Inspect", edit: 1)
        try await finish(failed: true)
        let fallback = try XCTUnwrap(call.options.session?.fallbackPrompt)
        for note in kept + undone { XCTAssertEqual(call.prompt.components(separatedBy: note).count, 2) }
        for note in kept { XCTAssertEqual(fallback.components(separatedBy: note).count, 2) }
        for note in undone { XCTAssertFalse(fallback.contains(note)) }
        XCTAssertEqual(bench.host.archive.conversations[0].sessionNotes, kept)
        let saved = try HostBench.store(bench.data).load()
        XCTAssertEqual(saved.conversations[0].messages.last?.delivery, .failed)
        XCTAssertEqual(saved.conversations[0].sessionNotes, kept)
        bench.close()
        try await start(saved)
        let retry = try await send("Retry", edit: 1)
        try await finish()
        XCTAssertNil(retry.options.session?.resumeID)
        for note in kept { XCTAssertEqual(retry.prompt.components(separatedBy: note).count, 2) }
        for note in undone { XCTAssertFalse(retry.prompt.contains(note)) }
        XCTAssertTrue(bench.host.archive.conversations[0].sessionNotes.isEmpty)
        let last = try await send("Next", edit: 2)
        try await finish()
        for note in kept + undone { XCTAssertFalse(last.prompt.contains(note)) }
        XCTAssertTrue(try HostBench.store(bench.data).load().conversations[0].sessionNotes.isEmpty)
    }

    func testSelectiveUndoIsSentOnlyToTheContinuingSession() async throws {
        var initial = SampleTestCase.empty()
        initial.settings.language = .english
        let reply = ChatMessage(role: .assistant, body: "Done", delivery: .completed)
        var conversation = Conversation(id: topic, agent: .claude, messages: [reply])
        conversation.sessionID = "old"
        conversation.sessionThrough = reply.id
        initial.conversations = [conversation]
        try await start(initial)
        let desk = try DeskWorkspace(root: bench.data.appendingPathComponent("desk"), trashSnapshot: { $0 })
        let home = try desk.personalFolder(.claude)
        try desk.beginRound(topic: topic, agent: .claude, original: "")
        for name in ["a.txt", "b.txt"] { try Data([1]).write(to: home.appendingPathComponent(name)) }
        bench.host.desk.engine.recoverInterruptedRounds()
        try await bench.desk("look")
        try await bench.wait("undo available") { self.bench.object("changes")["canUndo"] as? Bool == true }
        try await bench.desk("undo")
        try await bench.desk("undoFiles", ["topic": topic.uuidString, "paths": ["a.txt"]])
        let note = try XCTUnwrap(bench.host.archive.conversations[0].sessionNotes.first)
        XCTAssertTrue(note.contains("reverted selected"))
        let call = try await send("Inspect", edit: 1)
        try await finish(failed: true)
        XCTAssertEqual(call.options.session?.resumeID, "old")
        XCTAssertTrue(call.prompt.contains(note))
        XCTAssertFalse(try XCTUnwrap(call.options.session?.fallbackPrompt).contains(note))
        XCTAssertTrue(bench.host.archive.conversations[0].sessionNotes.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("a.txt").path))
        XCTAssertEqual(try Data(contentsOf: home.appendingPathComponent("b.txt")), Data([1]))
    }
}
