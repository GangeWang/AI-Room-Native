import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// Exercise the same wire requests the Windows desk makes. The runner records files locally.
@MainActor
final class DeskFileDeliveryTests: XCTestCase {
    private func open(_ program: Executor) async throws -> DeskBench {
        var state = SampleTestCase.empty()
        state.members[0].executor = program
        state.conversations = [Conversation(id: SampleTestCase.id(1), agent: .claude, title: "原話題", messages: [
            ChatMessage(role: .user, body: "開始"), ChatMessage(role: .assistant, body: "好", delivery: .completed)
        ])]
        return try await DeskBench(state)
    }

    private func file(_ bench: DeskBench, _ name: String, _ data: Data) throws -> String {
        let file = bench.root.appendingPathComponent(name)
        try data.write(to: file)
        return file.path
    }

    func testAnOldSelectionNeverAttachesToAnotherTopic() async throws {
        let bench = try await open(.claude)
        defer { bench.close() }
        let original = try XCTUnwrap(bench.host.activeTopic(for: .claude)?.id.uuidString)
        let path = try file(bench, "原話題的私有筆記.txt", Data("舊筆記".utf8))
        try await bench.desk("newTopic")
        let current = try XCTUnwrap(bench.host.activeTopic(for: .claude)?.id.uuidString)
        XCTAssertNotEqual(current, original)
        try await bench.desk("draft", ["text": "保留這段", "edit": 1])
        let keep = try file(bench, "保留.txt", Data("新筆記".utf8))
        try await bench.desk("attach", ["topic": current, "files": [keep]])
        let saved = bench.host.attachments(for: .claude)
        XCTAssertEqual(saved.map(\.fileName), ["保留.txt"])

        try await bench.refused("attach", ["topic": original, "files": [path]], code: "topicChanged")
        XCTAssertEqual(bench.host.draft(for: .claude), "保留這段")
        XCTAssertEqual(bench.host.attachments(for: .claude), saved)
        XCTAssertEqual(try HostBench.store(bench.data).load().conversations.first { $0.id.uuidString == current }?.draftAttachments, saved)
        XCTAssertTrue(bench.runner.calls.isEmpty)
    }

    private func verifyMixedFiles(_ program: Executor) async throws {
        let bench = try await open(program)
        defer { bench.close() }
        bench.runner.rendersCodexPDF = true
        XCTAssertEqual(bench.host.executor(of: .claude), program)
        XCTAssertEqual(bench.object("member")["acceptsFiles"] as? Bool, true)
        let topic = try XCTUnwrap(bench.host.activeTopic(for: .claude)?.id.uuidString)
        // A two-pixel PNG. The runner receives PDF bytes here; WindowsCodexPDFTests
        // independently covers rendering and the app-server protocol.
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAAXNSR0IArs4c6QAAAARnQU1BAACxjwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAARSURBVBhXY/jPwPCfgeH/fwAP+QP9M0IZBwAAAABJRU5ErkJggg=="))
        let pdf = Data("%PDF-1.4\n% test\n%%EOF".utf8)
        let paths = try [file(bench, "圖 片.png", png), file(bench, "筆記.md", Data("在筆記之中".utf8)), file(bench, "簡報.pdf", pdf)]
        let answer = try await bench.desk("attach", ["topic": topic, "files": paths])
        XCTAssertEqual(answer["added"] as? Int, 3)
        XCTAssertNil(answer["problem"])
        for path in paths { try FileManager.default.removeItem(atPath: path) }
        try await bench.desk("submit")
        try await bench.wait("one handoff") { bench.runner.calls.count == 1 }
        let call = try XCTUnwrap(bench.runner.calls.first)
        XCTAssertTrue(call.prompt.contains("在筆記之中"))
        XCTAssertEqual(call.options.attachments.map { $0.attachment.fileName }, ["圖 片.png", "簡報.pdf"])
        XCTAssertEqual(try call.options.attachments.map { try Data(contentsOf: $0.file) }, [png, pdf])
        bench.runner.answer(.success(CLIRunResult(text: "收到")))
        try await bench.wait("this reply and attachment cleanup") {
            !bench.host.isBusy(.claude) && bench.host.activeTopic(for: .claude)?.messages.last?.body == "收到" &&
                call.options.attachments.allSatisfy { !FileManager.default.fileExists(atPath: $0.file.path) }
        }
        XCTAssertTrue(bench.host.attachments(for: .claude).isEmpty)
        XCTAssertTrue(call.options.attachments.allSatisfy { !FileManager.default.fileExists(atPath: $0.file.path) })
    }

    func testCodexGetsTheSelectedImagePDFAndInlineText() async throws {
        try await verifyMixedFiles(.codex)
    }

    func testAntigravityGetsTheSelectedImagePDFAndInlineText() async throws {
        try await verifyMixedFiles(.antigravity)
    }

    func testTextOnlyProgramGetsTheTextAndReportsBothRejectedFiles() async throws {
        let bench = try await open(.deepseek)
        defer { bench.close() }
        XCTAssertEqual(bench.host.executor(of: .claude), .deepseek)
        XCTAssertEqual(bench.object("member")["acceptsFiles"] as? Bool, false)
        let picture = try file(bench, "圖片.png", Data([0, 1]))
        let pdf = try file(bench, "內容.pdf", Data("%PDF-1.4".utf8))
        let text = try file(bench, "可接收 1.txt", Data("只在文字檔裡面".utf8))
        try await bench.desk("draft", ["text": "整理", "edit": 1])
        let answer = try await bench.desk("attach", ["files": [picture, text, pdf]])
        let notice = try XCTUnwrap(answer["problem"] as? String)
        XCTAssertEqual(answer["added"] as? Int, 1)
        XCTAssertTrue(notice.contains("圖片.png") && notice.contains("內容.pdf"), notice)
        XCTAssertEqual(bench.host.attachments(for: .claude).map(\.fileName), ["可接收 1.txt"])
        try await bench.refused("attach", ["files": [pdf]], code: "failed")
        XCTAssertEqual(bench.host.draft(for: .claude), "整理")
        XCTAssertEqual(bench.host.attachments(for: .claude).map(\.fileName), ["可接收 1.txt"])
        try await bench.desk("submit")
        try await bench.wait("text handed off") { bench.runner.calls.count == 1 }
        let call = try XCTUnwrap(bench.runner.calls.first)
        XCTAssertTrue(call.prompt.contains("只在文字檔裡面"))
        XCTAssertTrue(call.options.attachments.isEmpty)
        bench.runner.answer(.success(CLIRunResult(text: "好")))
        try await bench.wait("text reply") {
            !bench.host.isBusy(.claude) && bench.host.activeTopic(for: .claude)?.messages.last?.body == "好"
        }
    }
}
