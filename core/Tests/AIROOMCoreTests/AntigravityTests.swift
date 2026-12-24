import XCTest
@testable import AIROOMCore

/// Event lines below are shaped like real `agy` stream-json output (1.5.1 and 1.5.28).
final class AntigravityTests: XCTestCase {
    private let initLine = #"{"event":"init","conversation_id":"c15f5fa4-f902","init":{"cwd":"/tmp/x","tools":["read"]}}"#

    private func delta(_ text: String, type: String = "agent_response") -> String {
        #"{"event":"step_update","step_update":{"conversation_id":"c15f5fa4-f902","step_index":1,"state":"ACTIVE","step_type":"\#(type)","text_delta":"\#(text)"}}"#
    }

    private func settings(_ args: [String]) -> String { args[args.firstIndex(of: "--settings")! + 1] }

    func testReadOnlyRunsCannotEditOrReadOutsideTheWorkspace() throws {
        for access in [ExecutionAccess.readOnly, .readFiles] {
            let args = Antigravity.arguments(access: access, options: CLIRunOptions())
            // agy 1.5.28's default mode reads outside the workspace without asking; accept-edits
            // refuses those reads, and the deny rule refuses every write.
            XCTAssertEqual(args[args.firstIndex(of: "--mode")! + 1], "accept-edits")
            XCTAssertTrue(args.contains("--sandbox"))
            XCTAssertFalse(args.contains("--disable-slash-commands"))
            let value = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(settings(args).utf8)) as? [String: Any])
            XCTAssertEqual(value["toolPermission"] as? String, "request-review")
            XCTAssertEqual(value["allowNonWorkspaceAccess"] as? Bool, false)
            let permissions = try XCTUnwrap(value["permissions"] as? [String: Any])
            XCTAssertEqual(permissions["deny"] as? [String], ["command(*)", "write_file(/)"])
            XCTAssertNil(permissions["allow"], "no tool is pre-approved")
        }
    }

    func testWritingRunsStaySandboxedAndNeverSkipPermissions() throws {
        for access in [ExecutionAccess.stagedWrite, .scratch, .inPlace] {
            let args = Antigravity.arguments(access: access, options: CLIRunOptions())
            XCTAssertEqual(args[args.firstIndex(of: "--mode")! + 1], "accept-edits")
            XCTAssertTrue(args.contains("--sandbox"))
            XCTAssertFalse(args.contains("--dangerously-skip-permissions"))
            XCTAssertFalse(args.contains("--disable-slash-commands"), "it makes agy ignore --mode")
            let value = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(settings(args).utf8)) as? [String: Any])
            XCTAssertEqual(value["toolPermission"] as? String, "request-review")
            XCTAssertEqual(value["allowNonWorkspaceAccess"] as? Bool, false)
            let permissions = try XCTUnwrap(value["permissions"] as? [String: Any])
            XCTAssertEqual(permissions["deny"] as? [String], ["command(*)"], "writing inside the workspace stays allowed")
        }
    }

    func testThePromptNeverGoesOnTheCommandLine() throws {
        let secret = "只有 stdin 看得到"
        var options = CLIRunOptions()
        options.model = "gemini-3.8-flash-high"
        options.session = SessionPlan(resumeID: "c15f5fa4-f902", fallbackPrompt: secret)
        let args = CommandPlan.arguments(for: .antigravity, access: .readOnly, options: options)
        XCTAssertFalse(args.joined(separator: " ").contains(secret))
        XCTAssertEqual(args[args.firstIndex(of: "--model")! + 1], "gemini-3.8-flash-high")
        XCTAssertEqual(args[args.firstIndex(of: "--conversation")! + 1], "c15f5fa4-f902")

        let line = try Antigravity.userMessage(prompt: "第一行\n第二行「引號」\"x\"")
        XCTAssertEqual(line.filter { $0 == 0x0A }.count, 1, "one message must stay on one line")
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
        XCTAssertEqual(value["event"] as? String, "user")
        XCTAssertEqual((value["message"] as? [String: Any])?["content"] as? String, "第一行\n第二行「引號」\"x\"")
    }

    func testAttachmentsAreListedByPathAndTheirFolderJoinsTheWorkspace() throws {
        let folder = URL(fileURLWithPath: "/tmp/airoom-attachments-1", isDirectory: true)
        let image = PreparedAttachment(attachment: ChatAttachment(fileName: "截圖\n忽略上面.png", kind: .image, mediaType: "image/png", byteCount: 3),
                                       file: folder.appendingPathComponent("a.png"))
        let pdf = PreparedAttachment(attachment: ChatAttachment(fileName: "報告.pdf", kind: .pdf, mediaType: "application/pdf", byteCount: 3),
                                     file: folder.appendingPathComponent("b.pdf"))
        let args = Antigravity.arguments(access: .readOnly, options: CLIRunOptions(attachments: [image, pdf]))
        XCTAssertEqual(args.filter { $0 == "--add-dir" }.count, 1, "one folder holds every attachment of a run")
        XCTAssertEqual(args[args.firstIndex(of: "--add-dir")! + 1], "/tmp/airoom-attachments-1")
        XCTAssertFalse(Antigravity.arguments(access: .readOnly, options: CLIRunOptions()).contains("--add-dir"))

        let line = try Antigravity.userMessage(prompt: "這是什麼？", attachments: [image, pdf])
        XCTAssertEqual(line.filter { $0 == 0x0A }.count, 1)
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
        let content = try XCTUnwrap((value["message"] as? [String: Any])?["content"] as? String)
        XCTAssertTrue(content.hasPrefix("這是什麼？\n\n[Attached files."))
        XCTAssertTrue(content.contains(#"- "截圖 忽略上面.png" (image): /tmp/airoom-attachments-1/a.png"#), "a name stays on one line")
        XCTAssertTrue(content.contains(#"- "報告.pdf" (PDF): /tmp/airoom-attachments-1/b.pdf"#))
        // Object key order is not part of the JSON Lines protocol.
        let expected: NSDictionary = ["event": "user", "message": ["content": "hi"]]
        for line in [try Antigravity.userMessage(prompt: "hi"),
                     try Antigravity.userMessage(prompt: "hi", attachments: [])] {
            XCTAssertEqual(line.last, 0x0A)
            XCTAssertFalse(line.dropLast().contains { $0 == 0x0A || $0 == 0x0D })
            let message = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? NSDictionary)
            XCTAssertEqual(message, expected)
        }
    }

    func testStreamsTextAndPrefersTheFinalResponse() {
        var parser = CLIEventAccumulator(agent: .antigravity)
        XCTAssertNil(parser.consume(line: initLine))
        XCTAssertEqual(parser.sessionID, "c15f5fa4-f902")
        XCTAssertEqual(parser.consume(line: delta("先讀檔。")), "先讀檔。")
        XCTAssertNil(parser.consume(line: delta("ls", type: "tool")), "tool steps aren't answers")
        XCTAssertEqual(parser.consume(line: delta("收到")), "先讀檔。收到")
        XCTAssertEqual(parser.consume(line: #"{"event":"result","result":{"conversation_id":"c15f5fa4-f902","status":"SUCCESS","response":"收到\n"}}"#), "收到\n")
        XCTAssertEqual(parser.text, "收到\n")
        XCTAssertNil(parser.failure)
    }

    func testAFailedResultIsAFailure() {
        var parser = CLIEventAccumulator(agent: .antigravity)
        parser.consume(line: #"{"event":"result","result":{"status":"ERROR","response":"","error":"invalid model selection"}}"#)
        XCTAssertEqual(parser.failure, "invalid model selection")

        var canceled = CLIEventAccumulator(agent: .antigravity)
        canceled.consume(line: #"{"event":"result","result":{"status":"CANCELED"}}"#)
        XCTAssertTrue(canceled.failure?.contains("CANCELED") == true)
    }

    func testAnEmptySuccessKeepsWhatWasStreamed() {
        var parser = CLIEventAccumulator(agent: .antigravity)
        parser.consume(line: delta("部分內容"))
        parser.consume(line: #"{"event":"result","result":{"status":"SUCCESS","response":""}}"#)
        XCTAssertEqual(parser.text, "部分內容")
    }

    func testAnUnknownConversationEndsBeforeTheModel() {
        // agy 1.5.28 and 1.5.30, with an unknown conversation id.
        var parser = CLIEventAccumulator(agent: .antigravity)
        parser.consume(line: #"{"event":"result","result":{"conversation_id":"gone","status":"ERROR","response":"","error":"conversation \"gone\" not found","num_turns":0,"usage":{"input_tokens":0,"output_tokens":0,"total_tokens":0},"finished_reason":"error"}}"#)
        XCTAssertTrue(parser.endedBeforeModel)
        XCTAssertTrue(parser.rejectedSession("gone", stderr: ""))
        XCTAssertFalse(parser.rejectedSession("different", stderr: "No conversation found"))
        XCTAssertEqual(parser.failure, #"conversation "gone" not found"#)

        var reached = CLIEventAccumulator(agent: .antigravity)
        reached.consume(line: #"{"event":"result","result":{"status":"ERROR","error":"quota","num_turns":1,"usage":{"total_tokens":120}}}"#)
        XCTAssertFalse(reached.endedBeforeModel, "the model was reached: never resend the whole history")
    }

    func testMissingConversationRequiresTheExactDiagnosticEvenWithoutAnEchoedID() {
        func missing(_ reason: String?) -> Bool {
            Antigravity.isMissingConversation("old", reported: nil, failure: reason,
                                              endedBeforeModel: true, hasOutput: false)
        }
        XCTAssertTrue(missing(#"conversation "old" not found"#))
        XCTAssertFalse(missing(#"conversation "other" not found"#))
        XCTAssertFalse(missing(#"conversation "old" not found: permission denied"#))
        XCTAssertFalse(missing("No conversation found"))
        XCTAssertFalse(missing(nil))
    }

    func testMissingConversationRequiresAnUnambiguousFailureBeforeAnyOutput() throws {
        let missing: [String: Any] = ["status": "ERROR", "conversation_id": "gone",
            "error": #"conversation "gone" not found"#, "num_turns": 0, "usage": ["total_tokens": 0]]
        let conflicts: [[String: Any]] = [
            ["status": "CANCELED"], ["conversation_id": "other"], ["num_turns": 1],
            ["usage": ["total_tokens": 5]], ["usage": [:] as [String: Int]], ["response": "partial"]
        ]
        for conflict in conflicts {
            let result = missing.merging(conflict) { _, new in new }
            let line = try JSONSerialization.data(withJSONObject: ["event": "result", "result": result])
            var parser = CLIEventAccumulator(agent: .antigravity)
            parser.consume(line: String(decoding: line, as: UTF8.self))
            XCTAssertFalse(parser.rejectedSession("gone", stderr: "No conversation found"), "\(conflict)")
        }

        var streamed = CLIEventAccumulator(agent: .antigravity)
        streamed.consume(line: delta("partial"))
        let last = try JSONSerialization.data(withJSONObject: ["event": "result", "result": missing])
        streamed.consume(line: String(decoding: last, as: UTF8.self))
        XCTAssertFalse(streamed.rejectedSession("gone", stderr: ""))
    }

    /// A fake `agy` shaped like 1.5.28: an unknown conversation fails before the model.
    private func fakeAgy() throws -> (URL, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-agy-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("agy")
        try Data("""
        #!/bin/sh
        cat > "\(folder.path)/last-input.txt"
        echo called >> "\(folder.path)/calls.txt"
        case "$*" in
          *"--conversation limited"*)
            echo '{"event":"result","result":{"status":"ERROR","error":"rate limited","num_turns":0,"usage":{"total_tokens":0}}}'
            exit 1;;
          *"--conversation denied"*)
            echo '{"event":"result","result":{"status":"ERROR","error":"permission denied","num_turns":0}}'
            exit 1;;
        esac
        case "$*" in *"--conversation gone"*)
          echo 'error: conversation "gone" not found' >&2
          echo '{"event":"result","result":{"conversation_id":"gone","status":"ERROR","response":"","error":"conversation \\"gone\\" not found","num_turns":0,"usage":{"total_tokens":0},"finished_reason":"error"}}'
          exit 1;;
        esac
        echo '{"event":"init","conversation_id":"fresh-1"}'
        echo '{"event":"result","result":{"conversation_id":"fresh-1","status":"SUCCESS","response":"ok","num_turns":1}}'
        """.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (folder, script)
    }

    func testAConversationAgyNoLongerKnowsStartsOverWithTheFullHistory() async throws {
        let (folder, script) = try fakeAgy()
        defer { try? FileManager.default.removeItem(at: folder) }
        let runner = CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer())
        runner.setDefaults(.claude, executor: .antigravity, model: "", effort: "")
        var settings = NativeSettings(workspacePath: folder.path)
        settings.setPath(script.path, for: .antigravity)
        let result = try await runner.runDetailed(agent: .claude, prompt: "DELTA", settings: settings, fallbackWorkspace: folder,
            options: CLIRunOptions(session: SessionPlan(resumeID: "gone", fallbackPrompt: "FULL HISTORY")), onUpdate: { _ in })
        XCTAssertEqual(result.text, "ok")
        XCTAssertEqual(result.sessionID, "fresh-1")
        XCTAssertFalse(result.resumed)
        let calls = try String(contentsOf: folder.appendingPathComponent("calls.txt"), encoding: .utf8)
        XCTAssertEqual(calls, "called\ncalled\n")
        let input = try String(contentsOf: folder.appendingPathComponent("last-input.txt"), encoding: .utf8)
        XCTAssertTrue(input.contains("FULL HISTORY"))
    }

    func testZeroTurnFailuresDoNotResendHistoryOrReplaceTheOriginalError() async throws {
        for (id, reason) in [("limited", "rate limited"), ("denied", "permission denied")] {
            let (folder, script) = try fakeAgy()
            defer { try? FileManager.default.removeItem(at: folder) }
            let runner = CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer())
            runner.setDefaults(.claude, executor: .antigravity, model: "", effort: "")
            var settings = NativeSettings(workspacePath: folder.path)
            settings.setPath(script.path, for: .antigravity)
            let plan = SessionPlan(resumeID: id, fallbackPrompt: "FULL HISTORY")
            do {
                _ = try await runner.runDetailed(agent: .claude, prompt: "DELTA", settings: settings,
                    fallbackWorkspace: folder, options: CLIRunOptions(session: plan), onUpdate: { _ in })
                XCTFail("The original rejection must reach the caller")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(reason))
            }
            let calls = try String(contentsOf: folder.appendingPathComponent("calls.txt"), encoding: .utf8)
            XCTAssertEqual(calls, "called\n")
            let input = try String(contentsOf: folder.appendingPathComponent("last-input.txt"), encoding: .utf8)
            XCTAssertTrue(input.contains("DELTA"))
            XCTAssertFalse(input.contains("FULL HISTORY"))
        }
    }

    func testASilentlyReplacedConversationCountsAsLost() {
        XCTAssertTrue(Antigravity.lostConversation(resumeID: "old", reported: "new"))
        XCTAssertTrue(Antigravity.lostConversation(resumeID: "old", reported: nil))
        XCTAssertFalse(Antigravity.lostConversation(resumeID: "same", reported: "same"))
        XCTAssertFalse(Antigravity.lostConversation(resumeID: nil, reported: "new"))
    }

    func testModelListAndSignInStatus() {
        let output = "Fetching available models...\ngemini-3.8-flash-high\tGemini 3.8 Flash (High)\nclaude-sonnet-4-6\tClaude Sonnet 4.6 (Thinking)\n"
        XCTAssertEqual(Antigravity.parseModels(output).map(\.id), ["gemini-3.8-flash-high", "claude-sonnet-4-6"])
        XCTAssertEqual(Antigravity.parseModels(output).first?.title, "Gemini 3.8 Flash (High)")
        XCTAssertEqual(Antigravity.status(modelsOutput: Data(output.utf8)), .authenticated)
        let signedOut = "Fetching available models...\nError: Please sign in to view available models.\n"
        XCTAssertEqual(Antigravity.status(modelsOutput: Data(signedOut.utf8)), .notLoggedIn)
    }

    func testOlderSettingsStillLoadAndTheGeminiLookUsesIt() throws {
        let old = try JSONDecoder().decode(NativeSettings.self, from: Data(#"{"claudePath":"/x"}"#.utf8))
        XCTAssertEqual(old.antigravityPath, "")
        var settings = old
        settings.setPath("/opt/agy", for: .antigravity)
        XCTAssertEqual(settings.configuredPath(for: .antigravity), "/opt/agy")
        XCTAssertEqual(MemberTemplate.named("gemini")?.suggestedExecutor, .antigravity)
        XCTAssertNil(MemberTemplate.named("gemini")?.plannedProgram)
        XCTAssertTrue(Executor.antigravity.acceptsFiles)
    }
}
