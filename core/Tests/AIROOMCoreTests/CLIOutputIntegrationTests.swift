import XCTest
@testable import AIROOMCore

/// Drive the production runner with local programs. No accounts or network.
final class CLIOutputIntegrationTests: XCTestCase {
    private final class Trace: @unchecked Sendable {
        private let lock = NSLock()
        private var log = [String]()
        func record(_ value: String) { lock.withLock { log.append(value) } }
        var events: [String] { lock.withLock { log } }
    }

    /// The lists for the model menus come from the programs themselves, without a prompt.
    func testModelListsAreReadFromTheProgramsOwnAnswers() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cli-models-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let claude = try TestProgram.install(#"""
        #!/bin/sh
        IFS= read -r line
        id=$(printf '%s' "$line" | sed 's/.*"request_id":"\([^"]*\)".*/\1/')
        printf '{"type":"system","subtype":"init"}\n'
        printf '{"type":"control_response","response":{"subtype":"success","request_id":"%s","response":{"models":[{"value":"opus","displayName":"Opus 龍"}]}}}\n' "$id"
        exec sleep 20
        """#, at: root.appendingPathComponent("claude"))
        let agy = try TestProgram.install("#!/bin/sh\n[ \"$*\" = models ] || exit 4\necho Loading\nprintf 'gemini-x\\tGemini X\\n'\n", at: root.appendingPathComponent("agy"))
        var settings = NativeSettings(workspacePath: root.path)
        settings.setPath(claude.path, for: .claude)
        settings.setPath(agy.path, for: .antigravity)
        let runner = CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer()), started = Date()
        let models = try await runner.claudeModels(settings: settings, timeout: 10)
        XCTAssertEqual(models.map(\.id), ["opus"])
        let others = try await runner.antigravityModels(settings: settings, timeout: 10)
        XCTAssertEqual(others.map(\.id), ["gemini-x"])
        XCTAssertLessThan(Date().timeIntervalSince(started), 8, "The answer is taken as soon as it is there.")
    }

    private func runFixture(_ executor: Executor, program: String, resume: String? = "old",
                            model: String = "", trace: Trace, cancelBeforeRetry: Bool = false) async throws -> CLIRunResult {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cli-replay-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        var binary = root.appendingPathComponent(executor.executableName)
        try ("#!/bin/sh\n" + program + "\n").write(to: binary, atomically: true, encoding: .utf8)
        binary = try TestProgram.startable(binary)
        var settings = NativeSettings(workspacePath: root.path)
        settings.setPath(binary.path, for: executor)
        settings.language = .english
        let runner = CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer())
        let id = UUID()
        runner.setDefaults(.claude, executor: executor, model: model, effort: "")
        runner.observer = { [weak runner] _, event in
            trace.record(String(describing: event))
            if cancelBeforeRetry, case .notReached = event { runner?.cancel(id: id) }
        }
        let plan = SessionPlan(resumeID: resume, fallbackPrompt: "FULL HISTORY")
        return try await runner.runDetailed(id: id, agent: .claude, prompt: "DELTA", settings: settings,
            fallbackWorkspace: root, options: CLIRunOptions(session: plan), onUpdate: { trace.record("update:\($0)") })
    }

    func testCancelAfterRejectionPreventsFallbackDelivery() async throws {
        let trace = Trace()
        let program = #"""
        cat >/dev/null
        printf '%s' '{"type":"result","is_error":true,"num_turns":0,"duration_api_ms":0}'
        """#
        do {
            _ = try await runFixture(.claude, program: program, trace: trace, cancelBeforeRetry: true)
            XCTFail("A cancelled fallback must not run")
        } catch NativeCLIError.cancelled {}
        XCTAssertEqual(trace.events, ["attempt", "delivered", "notReached"])
    }

    func testClaudeUsesReportedModelAndFlushesLastLineWithoutNewline() async throws {
        let trace = Trace()
        let program = #"""
        cat >/dev/null
        echo '{"type":"system","subtype":"init","model":"actual","session_id":"old"}'
        printf '%s' '{"type":"result","result":"ok"}'
        """#
        let result = try await runFixture(.claude, program: program, model: "requested", trace: trace)
        XCTAssertEqual(result.text, "ok")
        XCTAssertEqual(result.model, "actual")
        XCTAssertEqual(result.sessionID, "old")
        XCTAssertTrue(result.resumed)
        XCTAssertEqual(trace.events, ["attempt", "delivered", "update:ok", "completed"])
    }

    func testClaudeEmptyReplyAndRedactionWithoutAReportedModel() async throws {
        let empty = Trace()
        do {
            _ = try await runFixture(.claude, program: "cat >/dev/null", trace: empty)
            XCTFail("An empty reply must not start over")
        } catch NativeCLIError.noResponse(let executor) {
            XCTAssertEqual(executor, Executor.claude.rawValue)
        }
        XCTAssertEqual(empty.events, ["attempt", "delivered", "unknown"])
        let trace = Trace()
        let program = #"""
        cat >/dev/null
        echo '{"type":"result","result":"hello sk-ant-abcdefghijklmnopqrstuvwxyz0123456789"}'
        """#
        let result = try await runFixture(.claude, program: program, resume: nil, model: "requested", trace: trace)
        XCTAssertNil(result.model)
        XCTAssertNil(result.sessionID)
        XCTAssertEqual(result.text, "hello [REDACTED]")
        XCTAssertEqual(trace.events, ["attempt", "delivered", "update:hello [REDACTED]", "completed"])
    }

    func testDeepSeekDefaultModelAndNoRetryAfterSessionWasReported() async throws {
        let success = #"""
        cat >/dev/null
        echo '{"type":"session","sessionId":"old"}'
        echo '{"type":"final","text":"ok"}'
        """#
        let result = try await runFixture(.deepseek, program: success, trace: Trace())
        XCTAssertEqual(result.model, DeepSeekHarness.defaultModel)
        XCTAssertEqual(result.sessionID, "old")
        let trace = Trace()
        let failure = #"""
        cat >/dev/null
        echo '{"type":"session","sessionId":"old"}'
        echo 'unknown session' >&2
        exit 1
        """#
        do {
            _ = try await runFixture(.deepseek, program: failure, trace: trace)
            XCTFail("A known session must not be retried on this diagnostic")
        } catch NativeCLIError.processFailed(let reason) {
            XCTAssertTrue(reason.contains("unknown session"))
        }
        XCTAssertEqual(trace.events, ["attempt", "delivered", "unknown"])
    }

    func testAgyEmptySuccessPrecedesLostConversationAndDoesNotRetry() async throws {
        let trace = Trace()
        let program = #"""
        cat >/dev/null
        echo '{"event":"result","result":{"status":"SUCCESS","response":" "}}'
        """#
        do {
            _ = try await runFixture(.antigravity, program: program, trace: trace)
            XCTFail("Empty output must fail")
        } catch NativeCLIError.geminiNoResponse(let language) {
            XCTAssertEqual(language, .english)
        }
        XCTAssertEqual(trace.events, ["attempt", "delivered", "update: ", "unknown"])
    }

    func testAgySilentlyChangedConversationReplaysExactlyOnce() async throws {
        let trace = Trace()
        let program = #"""
        input=$(cat)
        case "$input" in
          *DELTA*) echo '{"event":"result","result":{"status":"SUCCESS","conversation_id":"changed","response":"partial"}}' ;;
          *"FULL HISTORY"*) echo '{"event":"result","result":{"status":"SUCCESS","conversation_id":"fresh","response":"done"}}' ;;
          *) exit 2 ;;
        esac
        """#
        #if os(Windows)
        // Keep the historical test ID. On Windows a changed ID after delivery is
        // not a refusal: the CLI may already have applied the owner's request.
        let answered = Trace()
        do {
            _ = try await runFixture(.antigravity, program: program, model: "gemini-test", trace: answered)
            XCTFail("A reply from another conversation cannot authorize a retry.")
        } catch NativeCLIError.processFailed(let reason) {
            XCTAssertTrue(reason.contains("did not resend"))
        }
        XCTAssertEqual(answered.events, ["attempt", "delivered", "update:partial", "unknown"])

        // Still require exactly one replay when the original session really
        // was rejected, with no model turns, tokens, tools or partial text.
        let refusal = #"""
        input=$(cat)
        case "$input" in
          *DELTA*)
            printf '%s\n' '{"event":"result","result":{"status":"ERROR","conversation_id":"old","num_turns":0,"usage":{"total_tokens":0},"error":"conversation \"old\" not found"}}'
            exit 1 ;;
          *"FULL HISTORY"*) echo '{"event":"result","result":{"status":"SUCCESS","conversation_id":"fresh","response":"done"}}' ;;
          *) exit 2 ;;
        esac
        """#
        let result = try await runFixture(.antigravity, program: refusal, model: "gemini-test", trace: trace)
        #else
        let result = try await runFixture(.antigravity, program: program, model: "gemini-test", trace: trace)
        #endif
        XCTAssertEqual(result.text, "done")
        XCTAssertEqual(result.model, "gemini-test")
        XCTAssertEqual(result.sessionID, "fresh")
        XCTAssertFalse(result.resumed)
        #if os(Windows)
        XCTAssertEqual(trace.events, ["attempt", "delivered", "notReached",
                                      "attempt", "delivered", "update:done", "completed"])
        #else
        XCTAssertEqual(trace.events, ["attempt", "delivered", "update:partial", "notReached",
                                      "attempt", "delivered", "update:done", "completed"])
        #endif
    }

    #if os(Windows)
    func testCodexNeverRestartsAfterTheTurnOrDuringTemporaryFailures() async throws {
        let script = #"""
        while IFS= read -r line; do
          case "$line" in
            *'"initialize"'*) echo '{"id":1,"result":{}}' ;;
            *'"initialized"'*) ;;
            *'"thread/resume"'*) echo 'RESUME' ;;
            *'"turn/start"'*)
              echo '{"id":3,"result":{}}'
              echo '{"method":"item/agentMessage/delta","params":{"delta":"partial"}}'
              echo '{"id":2,"error":{"message":"not found"}}'
              ;;
            *) exit 2 ;;
          esac
        done
        """#
        let started = #"{"id":2,"result":{"thread":{"id":"old"},"sandbox":{"type":"readOnly"}}}"#
        for response in [started, #"{"id":2,"error":{"message":"overloaded"}}"#,
                         #"{"id":2,"error":{"message":"no rollout found for thread id other"}}"#] {
            let trace = Trace()
            do {
                _ = try await runFixture(.codex, program: script.replacingOccurrences(of: "RESUME", with: response), trace: trace)
                XCTFail("The failed call must not be reported as success.")
            } catch NativeCLIError.processFailed {}
            XCTAssertEqual(trace.events, response == started
                           ? ["attempt", "delivered", "update:partial", "unknown"]
                           : ["attempt", "notSent"], response)
        }
    }
    #endif

    func testCodexAppServerRefusalRestartsBeforeTurnDelivery() async throws {
        let trace = Trace()
        let program = #"""
        [ "$1" = app-server ] || exit 1
        while IFS= read -r line; do
          case "$line" in
            *'"initialize"'*) echo '{"id":1,"result":{}}' ;;
            *'"initialized"'*) ;;
            *'"thread/resume"'*'"threadId":"old"'*) echo '{"id":2,"error":{"message":"not found"}}' ;;
            *'"thread/start"'*) echo '{"id":2,"result":{"thread":{"id":"fresh"},"model":"actual","sandbox":{"type":"readOnly"}}}' ;;
            *'"turn/start"'*'FULL HISTORY'*)
              echo '{"id":3,"result":{}}'
              echo '{"method":"item/agentMessage/delta","params":{"delta":"a"}}'
              echo '{"method":"item/completed","params":{"item":{"type":"agentMessage","text":"ab"}}}'
              echo '{"method":"turn/completed","params":{"turn":{"status":"completed"}}}'
              ;;
            *) exit 2 ;;
          esac
        done
        """#
        let result = try await runFixture(.codex, program: program, trace: trace)
        XCTAssertEqual(result.text, "ab")
        XCTAssertEqual(result.sessionID, "fresh")
        XCTAssertEqual(result.model, "actual")
        XCTAssertFalse(result.resumed)
        XCTAssertEqual(trace.events, ["attempt", "notSent", "attempt", "delivered", "update:a", "update:ab", "completed"])
    }
}
