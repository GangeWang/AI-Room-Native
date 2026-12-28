#if os(Windows)
import XCTest
@testable import AIROOMCore

/// A fallback sends the full conversation again. If a previous invocation
/// could have run a tool or generated a reply, this is not a safe retry.
@MainActor
final class WindowsResendTests: XCTestCase {
    private func doNotReplay(_ program: Executor, events: String, stderr: String = "",
                             status: Int = 0, language: InterfaceLanguage = .zhTW) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("resume-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let calls = folder.appendingPathComponent("calls.txt")
        let input = folder.appendingPathComponent("input.txt")
        let source = """
        #!/bin/sh
        echo called >> "\(calls.path)"
        cat >> "\(input.path)"
        cat <<'JSON'
        \(events)
        JSON
        echo '\(stderr)' >&2
        exit \(status)
        """
        let script = folder.appendingPathComponent(program == .antigravity ? "agy" : "dsh")
        try Data(source.utf8).write(to: script)
        let runner = CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer())
        runner.setDefaults(.claude, executor: program, model: "", effort: "")
        var settings = NativeSettings(workspacePath: folder.path)
        settings.language = language
        settings.setPath(try TestProgram.startable(script).path, for: program)
        let plan = SessionPlan(resumeID: "desk-1", fallbackPrompt: "SECOND REQUEST WITH HISTORY")
        var rejected = false
        do {
            _ = try await runner.runDetailed(agent: .claude, prompt: "NEW QUESTION", settings: settings,
                fallbackWorkspace: folder, options: CLIRunOptions(session: plan), onUpdate: { _ in })
        } catch NativeCLIError.processFailed(let reason) {
            rejected = true
            XCTAssertFalse(reason.isEmpty)
            XCTAssertFalse(reason.contains("SECOND REQUEST"))
        }
        XCTAssertTrue(rejected, "An unconfirmed conversation must not be accepted as resumed")
        XCTAssertEqual(try String(contentsOf: calls, encoding: .utf8), "called\n")
        let sent = try String(contentsOf: input, encoding: .utf8)
        XCTAssertTrue(sent.contains("NEW QUESTION"))
        XCTAssertFalse(sent.contains("SECOND REQUEST"))
    }

    func testAntigravityAnswerInAnotherConversationIsNotReplayed() async throws {
        try await doNotReplay(.antigravity, events:
            #"{"event":"result","result":{"conversation_id":"other","status":"SUCCESS","response":"already ran"}}"#,
            language: .english)
    }

    func testAntigravityReplyWithoutIDIsNotReplayed() async throws {
        try await doNotReplay(.antigravity, events:
            #"{"event":"step_update","step_update":{"step_type":"agent_response","text_delta":"already ran"}}"#)
    }

    func testAntigravityToolStepContradictsALateZeroTurnError() async throws {
        try await doNotReplay(.antigravity, events: #"""
        {"event":"step_update","step_update":{"step_type":"tool_call","text_delta":""}}
        {"event":"result","result":{"conversation_id":"desk-1","status":"ERROR","num_turns":0,"usage":{"total_tokens":0},"error":"conversation \"desk-1\" not found"}}
        """#, status: 1)
    }

    func testDeepSeekDoesNotReplayAReplyWithLateSessionError() async throws {
        try await doNotReplay(.deepseek, events: #"{"type":"text","text":"already ran"}"#,
                              stderr: "unknown session", status: 1)
    }

    func testDeepSeekToolOutputPreventsReplayingTheRequest() async throws {
        try await doNotReplay(.deepseek, events: #"{"type":"tool_result","text":"saved file"}"#,
                              stderr: "No conversation found", status: 1)
    }

    func testConfirmedQuestionsAndGenuinePreTurnRefusalsStillWork() throws {
        var answer = CLIEventAccumulator(agent: .antigravity)
        answer.consume(line: #"{"event":"result","result":{"conversation_id":"desk-1","status":"SUCCESS","response":"ok"}}"#)
        XCTAssertEqual(try answer.result(resumeID: "desk-1", requestedModel: "", language: .english).text, "ok")
        var start = CLIEventAccumulator(agent: .antigravity)
        start.consume(line: #"{"event":"result","result":{"status":"SUCCESS","response":"new"}}"#)
        XCTAssertEqual(try start.result(resumeID: nil, requestedModel: "", language: .zhTW).text, "new")
        XCTAssertThrowsError(try start.result(resumeID: "desk-1", requestedModel: "", language: .zhTW)) {
            XCTAssertTrue($0.localizedDescription.contains("沒有自動重送"))
        }
        let dsh = CLIEventAccumulator(agent: .deepseek)
        XCTAssertTrue(dsh.rejectedSession("desk-1", stderr: "No conversation found with session ID: desk-1"))
        XCTAssertTrue(dsh.rejectedSession("desk-1", stderr: "dsh: unknown session\n"))
    }

    func testDeepSeekRejectsUnrelatedSessionDiagnostics() {
        for message in ["authentication session not found", "unknown model for this session",
                        "No conversation found with session ID: another", "no such session: desk-2",
                        #"dsh: session "other" was recorded in "/a", not "/b""#] {
            let parser = CLIEventAccumulator(agent: .deepseek)
            XCTAssertFalse(parser.rejectedSession("desk-1", stderr: message), message)
        }
        var error = CLIEventAccumulator(agent: .deepseek)
        error.consume(line: #"{"type":"error","message":"rate limited"}"#)
        XCTAssertFalse(error.rejectedSession("desk-1", stderr: "unknown session"))
        var started = CLIEventAccumulator(agent: .deepseek)
        started.consume(line: #"{"type":"session","sessionId":"another"}"#)
        XCTAssertFalse(started.rejectedSession("desk-1", stderr: "No conversation found"))
    }
}
#endif
