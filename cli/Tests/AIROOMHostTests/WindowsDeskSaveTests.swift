#if os(Windows)
import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// Make the real store unwritable after launch. The runner only records calls
/// and edits a file under the test folder, never a user's desk or a real CLI.
@MainActor
final class WindowsDeskSaveTests: XCTestCase {
    private let note = "  請核對本次附件  "

    private func open() async throws -> DeskBench {
        var sample = SampleTestCase.empty()
        sample.conversations = [Conversation(id: SampleTestCase.id(1), agent: .claude, title: "還沒送出", messages: [])]
        return try await DeskBench(sample)
    }

    private func draft(_ b: DeskBench) async throws {
        try await b.desk("draft", ["text": note, "edit": 1])
        let file = b.root.appendingPathComponent("合成需求.md")
        try Data("只改試用版".utf8).write(to: file)
        try await b.desk("attach", ["files": [file.path]])
        try await b.wait("draft and attachment") {
            b.object("draft")["text"] as? String == self.note && (b.value("attachments") as? [Any])?.count == 1
        }
        try b.host.state.saveArchive()
    }

    private func rejectWhileBlocked(_ b: DeskBench) async throws {
        let current = try XCTUnwrap(b.host.activeTopic(for: .claude))
        let files = b.host.attachments(for: .claude)
        let calls = b.runner.calls.count
        let reserved = b.runner.reservations
        let file = b.data.appendingPathComponent("state.aesgcm")
        let held = b.root.appendingPathComponent("saved")
        let fm = FileManager.default
        try fm.moveItem(at: file, to: held)
        let saved = try Data(contentsOf: held)
        try fm.createDirectory(at: file, withIntermediateDirectories: false)
        XCTAssertTrue(b.host.state.storageAvailable)
        var refusal: HostError?
        do { try await b.desk("submit") }
        catch let error as HostError { refusal = error }
        try await b.wait("dispatch or refusal") { b.runner.calls.count > calls || !b.host.isBusy(.claude) }
        let evidence = "refusal=\(refusal?.code ?? "none") reserved=\(b.runner.reservations - reserved) calls=\(b.runner.calls.count - calls)"
        // Settle an unexpected fake call on the old build before removing the obstacle.
        if b.runner.calls.count != calls {
            b.runner.answer(.success(CLIRunResult(text: "不應送出的測試回覆")))
            try await b.wait("settle old host") { !b.host.isBusy(.claude) }
        }
        XCTAssertTrue(b.host.state.lastSaveFailed, evidence)
        XCTAssertEqual(refusal?.code, "notSent", evidence)
        XCTAssertFalse(refusal?.message.isEmpty ?? true)
        XCTAssertEqual(b.runner.reservations, reserved, evidence)
        XCTAssertEqual(b.runner.calls.count, calls, evidence)
        XCTAssertFalse(b.host.isBusy(.claude))
        XCTAssertEqual(b.host.activeTopic(for: .claude), current)
        XCTAssertEqual(b.host.draft(for: .claude), note)
        XCTAssertEqual(b.host.attachments(for: .claude), files)
        XCTAssertEqual(try Data(contentsOf: held), saved)
        try fm.moveItem(at: file, to: b.root.appendingPathComponent("removed-obstacle"))
        try fm.moveItem(at: held, to: file)
    }

    func testRefusedSubmissionDoesNotSpendAnUndoNoticeBeforeTheRetry() async throws {
        var sample = SampleTestCase.empty()
        let reply = ChatMessage(role: .assistant, body: "Done", delivery: .completed)
        var topic = Conversation(id: SampleTestCase.id(1), agent: .claude, messages: [reply])
        topic.sessionID = "session"
        topic.sessionThrough = reply.id
        let undo = "使用者已撤銷選取檔案的變更，請先核對工作資料夾。"
        topic.sessionNotes = [undo]
        sample.conversations = [topic]
        let b = try await DeskBench(sample)
        defer { b.close() }
        try await draft(b)
        try await rejectWhileBlocked(b)
        XCTAssertEqual(try HostBench.store(b.data).load().conversations[0].sessionNotes, [undo])
        try await b.desk("submit")
        try await b.wait("first real request") { b.runner.calls.count == 1 }
        let call = b.runner.calls[0]
        b.runner.answer(.success(CLIRunResult(text: "完成")))
        try await b.wait("finished") { !b.host.isBusy(.claude) }
        XCTAssertTrue(call.prompt.contains(undo))
        XCTAssertFalse(try XCTUnwrap(call.options.session?.fallbackPrompt).contains(undo))
        XCTAssertTrue(try HostBench.store(b.data).load().conversations[0].sessionNotes.isEmpty)
    }

    func testRefusedDeskSubmitKeepsDraftAndAttachmentsUntilOneExplicitRetry() async throws {
        let b = try await open()
        defer { b.close() }
        try await draft(b)
        let attachment = try XCTUnwrap(b.host.attachments(for: .claude).first)
        try await rejectWhileBlocked(b)
        let stored = try HostBench.store(b.data).load()
        XCTAssertEqual(stored.conversations.first?.draft, note)
        XCTAssertEqual(stored.conversations.first?.draftAttachments, [attachment])
        guard b.runner.reservations == 0 else { return }
        try await b.desk("submit")
        try await b.wait("retry") { !b.runner.calls.isEmpty }
        XCTAssertEqual(b.runner.reservations, 1)
        XCTAssertEqual(b.runner.calls.count, 1)
        XCTAssertTrue(b.runner.calls[0].prompt.contains("只改試用版"))
        let running = try XCTUnwrap(HostBench.store(b.data).load().conversations.first)
        XCTAssertEqual(running.messages.count, 2)
        XCTAssertEqual(running.messages.first?.attachments, [attachment])
        XCTAssertEqual(running.messages.last?.delivery, .inProgress)
        XCTAssertEqual(running.draft, "")
        XCTAssertTrue(running.draftAttachments.isEmpty)
        b.runner.answer(.success(CLIRunResult(text: "完成")))
        try await b.wait("finished") { !b.host.isBusy(.claude) }
        XCTAssertFalse(b.host.state.lastSaveFailed)
        XCTAssertEqual(try HostBench.store(b.data).load().conversations.first?.messages.last?.body, "完成")
    }

    func testFailureKeepsThePreviousPersonalUndo() async throws { try await keepUndo(personal: true) }
    func testFailureKeepsThePreviousTaskCopyUndo() async throws { try await keepUndo(personal: false) }

    private func keepUndo(personal: Bool) async throws {
        let b = try await open()
        defer { b.close() }
        let desk = try DeskWorkspace(root: b.data.appendingPathComponent("desk"), trashSnapshot: { $0 })
        let folder = try personal ? desk.personalFolder(.claude) : b.root.appendingPathComponent("site")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("a.txt")
        try Data("原文".utf8).write(to: file)
        if !personal { try await b.desk("setFolder", ["path": folder.path]) }
        b.runner.edits = { root in try Data("第一輪".utf8).write(to: root.appendingPathComponent("a.txt")) }
        try await b.desk("draft", ["text": "第一輪", "edit": 0])
        try await b.desk("submit")
        try await b.wait("first turn") { b.runner.calls.count == 1 }
        b.runner.answer(.success(CLIRunResult(text: "已修改")))
        try await b.wait("can undo") { b.object("changes")["canUndo"] as? Bool == true }
        b.runner.edits = { _ in }
        try await draft(b)
        try await rejectWhileBlocked(b)
        let active = try XCTUnwrap(b.host.activeTopic(for: .claude))
        let work = try desk.workingFolder(topic: active.id, agent: .claude, original: active.workFolder)
        let working = work.appendingPathComponent("a.txt")
        XCTAssertEqual(try Data(contentsOf: working), Data("第一輪".utf8))
        XCTAssertTrue(desk.canUndo(topic: active.id))
        try await b.desk("undo")
        XCTAssertEqual(try Data(contentsOf: working), Data("原文".utf8))
        XCTAssertEqual(try Data(contentsOf: file), Data("原文".utf8))
        XCTAssertEqual(b.host.draft(for: .claude), note)
    }
}
#endif
