import XCTest
@testable import AIROOMCore

final class DeepSeekHarnessTests: XCTestCase {
    /// Recorded from `dsh --profile headless --json` 0.2.1-rc.5.
    let completed = [
        #"{"type":"session","sessionId":"session-ea01f5da","cwd":"/tmp/x"}"#,
        #"{"type":"status","phase":"turn_start","turn":1}"#,
        #"{"type":"thinking","text":""}"#,
        #"{"type":"text","text":"好"}"#,
        #"{"type":"status","phase":"step_end","turn":1,"step":1,"usage":{"inputTokens":5721,"outputTokens":2}}"#,
        #"{"type":"status","phase":"turn_end","turn":1,"reason":{"kind":"completed"}}"#,
        #"{"type":"final","text":"好"}"#,
    ]

    func testParsesHeadlessEvents() {
        var parser = CLIEventAccumulator(agent: .deepseek)
        for line in completed { parser.consume(line: line) }
        XCTAssertEqual(parser.text, "好")
        XCTAssertEqual(parser.sessionID, "session-ea01f5da")
        XCTAssertNil(parser.failure)
    }

    func testToolStepsStreamButTheFinalTextWins() {
        var parser = CLIEventAccumulator(agent: .deepseek)
        parser.consume(line: #"{"type":"text","text":"我先看看檔案。"}"#)
        parser.consume(line: #"{"type":"tool_call","callId":"c1","tool":"read","input":{"file_path":"a.txt"}}"#)
        parser.consume(line: #"{"type":"tool_result","callId":"c1","status":"completed","result":"x"}"#)
        XCTAssertEqual(parser.text, "我先看看檔案。")
        parser.consume(line: #"{"type":"final","text":"改好了"}"#)
        XCTAssertEqual(parser.text, "改好了", "tool calls are never shown as the answer")
    }

    func testAFailedTurnIsAFailure() {
        var parser = CLIEventAccumulator(agent: .deepseek)
        parser.consume(line: #"{"type":"status","phase":"turn_end","turn":1,"reason":{"kind":"error","error":{"message":"no API key","code":"MISSING_CREDENTIAL"}}}"#)
        parser.consume(line: #"{"type":"final","text":""}"#)
        XCTAssertEqual(parser.failure, "no API key")
        XCTAssertEqual(parser.text, "")
    }

    func testArgumentsUseTheHeadlessProfileAndStdin() {
        var options = CLIRunOptions()
        options.session = SessionPlan(resumeID: "session-1", fallbackPrompt: "x")
        XCTAssertEqual(CommandPlan.arguments(for: .deepseek, access: .stagedWrite, options: options, patch: "/tmp/p.yml"),
                       ["--profile", "headless", "--patch", "/tmp/p.yml", "--json", "--session-id", "session-1", "-"])
        XCTAssertEqual(CommandPlan.arguments(for: .deepseek), ["--profile", "headless", "--json", "-"])
    }

    func testPatchTurnsOnSavedCredentialsAndPicksAModel() {
        let flash = DeepSeekHarness.patch(model: "")
        XCTAssertTrue(flash.contains("- id: credentials\n  disabled: false"))
        XCTAssertTrue(flash.contains("provider: deepseek-official"))
        XCTAssertTrue(flash.contains(#"model: "deepseek-flash""#))
        XCTAssertTrue(DeepSeekHarness.patch(model: "deepseek-v4-pro").contains(#"model: "deepseek-v4-pro""#))
        // Anything that isn't a plain model id falls back to the default rather than reaching YAML.
        XCTAssertTrue(DeepSeekHarness.patch(model: "x\"\n- id: evil").contains(#"model: "deepseek-flash""#))
        XCTAssertFalse(flash.lowercased().contains("api_key"))
    }

    func testSandboxFollowsAccess() {
        let base = ["HOME": "/Users/me", "PATH": "/usr/bin"]
        XCTAssertEqual(DeepSeekHarness.environment(base: base, access: .readOnly)["DSH_PERMISSION_MODE"], "read-only")
        XCTAssertEqual(DeepSeekHarness.environment(base: base, access: .readFiles)["DSH_PERMISSION_MODE"], "read-only")
        XCTAssertEqual(DeepSeekHarness.environment(base: base, access: .stagedWrite)["DSH_PERMISSION_MODE"], "workspace-write")
        XCTAssertEqual(DeepSeekHarness.environment(base: base, access: .readOnly)["DSH_TELEMETRY_DISABLED"], "1")
        XCTAssertNil(DeepSeekHarness.environment(base: base, access: .readOnly)["DEEPSEEK_API_KEY"])
    }

    func testSettingsKeepADeepSeekPathAndOldSettingsStillRead() throws {
        var settings = NativeSettings()
        settings.setPath("/opt/dsh", for: .deepseek)
        XCTAssertEqual(settings.configuredPath(for: .deepseek), "/opt/dsh")
        XCTAssertEqual(settings.configuredPath(for: .claude), "")
        let old = try JSONDecoder().decode(NativeSettings.self, from: Data(#"{"claudePath":"/c","codexPath":"/x"}"#.utf8))
        XCTAssertEqual(old.deepseekPath, "")
        XCTAssertEqual(old.codexPath, "/x")
        XCTAssertTrue(MacExecutableLayout.bundledDeepSeekPaths(home: "/Users/me").contains(
            "/Applications/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh"))
    }

    /// A stand-in dsh that records its arguments and sandbox mode, reads stdin and answers.
    func testRunnerDrivesDshForADeepSeekMember() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let record = dir.appendingPathComponent("record.txt")
        let patchPath = dir.appendingPathComponent("patch-path.txt")
        var script = dir.appendingPathComponent("dsh")
        let source = """
        #!/bin/sh
        input=$(cat)
        printf '%s\\n' "$*" > '\(record.path)'
        printf 'mode=%s\\n' "$DSH_PERMISSION_MODE" >> '\(record.path)'
        printf '%s' "$4" > '\(patchPath.path)'
        printf 'patch=' >> '\(record.path)'; cat "$4" >> '\(record.path)'
        echo '{"type":"session","sessionId":"session-42","cwd":"/tmp"}'
        echo '{"type":"status","phase":"turn_start","turn":1}'
        echo '{"type":"text","text":"收到："}'
        echo "{\\"type\\":\\"final\\",\\"text\\":\\"收到：$input\\"}"
        """
        try Data(source.utf8).write(to: script)
        script = try TestProgram.startable(script)

        let ds = MemberID(rawValue: "m-d5d5d5")
        let runner = CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer())
        runner.setDefaults(ds, executor: .deepseek, model: "deepseek-v4-pro", effort: "")
        let result = try await runner.runDetailed(agent: ds, prompt: "宵夜", settings: NativeSettings(deepseekPath: script.path, workspacePath: dir.path),
                                                  fallbackWorkspace: dir, access: .stagedWrite) { _ in }
        XCTAssertEqual(result.text, "收到：宵夜")
        XCTAssertEqual(result.sessionID, "session-42")
        XCTAssertEqual(result.model, "deepseek-v4-pro")
        let recorded = try String(contentsOf: record, encoding: .utf8)
        XCTAssertTrue(recorded.hasPrefix("--profile headless --patch "))
        XCTAssertTrue(recorded.contains("--json -"))
        XCTAssertTrue(recorded.contains("mode=workspace-write"))
        XCTAssertTrue(recorded.contains(#"model: "deepseek-v4-pro""#))
        // Only this invocation's overlay belongs to the test. Other sessions
        // and legacy airoom-dsh-slot-* hints can share the same temp folder.
        let path = try String(contentsOf: patchPath, encoding: .utf8)
        let overlay = URL(fileURLWithPath: path)
        XCTAssertTrue(overlay.lastPathComponent.hasPrefix("airoom-dsh-"))
        XCTAssertEqual(overlay.pathExtension, "yml")
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testImagesArePreventedForDeepSeek() async throws {
        let ds = MemberID(rawValue: "m-d5d5d5")
        let runner = CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer())
        runner.setDefaults(ds, executor: .deepseek, model: "", effort: "")
        let image = ChatAttachment(fileName: "a.png", kind: .image, mediaType: "image/png", byteCount: 4)
        var options = CLIRunOptions()
        options.attachments = [PreparedAttachment(attachment: image, file: URL(fileURLWithPath: "/tmp/a.png"))]
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var script = dir.appendingPathComponent("dsh")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: script)
        script = try TestProgram.startable(script)
        do {
            _ = try await runner.runDetailed(agent: ds, prompt: "看圖", settings: NativeSettings(deepseekPath: script.path, workspacePath: dir.path),
                                             fallbackWorkspace: dir, options: options) { _ in }
            XCTFail("an image must not reach dsh")
        } catch let error as AttachmentError {
            XCTAssertEqual(error, .filesNotSupported("a.png"))
        }
    }

    func testAReadOnlyCopyStaysAtOnePathSoSessionsCanResume() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("project"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("x".utf8).write(to: dir.appendingPathComponent("project/a.txt"))
        var script = dir.appendingPathComponent("dsh")
        #if os(Windows)
        // Git Bash may print the same directory as /tmp or /c/…/Temp.
        // Ask the child for its actual Windows path, including for the cleanup check.
        let source = """
        #!/usr/bin/python3 -I
        import json, os, sys
        sys.stdin.read()
        print(json.dumps({"type":"session","sessionId":"s","cwd":os.getcwd()}))
        print(json.dumps({"type":"final","text":os.getcwd()}))
        """
        #else
        let source = """
        #!/bin/sh
        cat > /dev/null
        echo '{"type":"session","sessionId":"s","cwd":"/tmp"}'
        echo "{\\"type\\":\\"final\\",\\"text\\":\\"$(pwd -P)\\"}"
        """
        #endif
        try Data(source.utf8).write(to: script)
        script = try TestProgram.startable(script)
        let runner = CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer())
        let ds = MemberID(rawValue: "m-aaaaaa"), other = MemberID(rawValue: "m-bbbbbb")
        runner.setDefaults(ds, executor: .deepseek, model: "", effort: "")
        runner.setDefaults(other, executor: .deepseek, model: "", effort: "")
        let settings = NativeSettings(deepseekPath: script.path, workspacePath: dir.appendingPathComponent("project").path)
        func cwd(_ member: MemberID) async throws -> String {
            try await runner.run(agent: member, prompt: "看", settings: settings, fallbackWorkspace: dir, access: .readFiles) { _ in }
        }
        let first = try await cwd(ds), second = try await cwd(ds), theirs = try await cwd(other)
        XCTAssertEqual(first, second, "same member, same folder: same copy path")
        XCTAssertNotEqual(first, theirs, "each member gets their own copy")
        XCTAssertTrue(first.contains("airoom-readonly-dsh-"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: first), "the copy is removed after each run")
        XCTAssertEqual(DeepSeekHarness.copyKey(member: ds, folder: dir), DeepSeekHarness.copyKey(member: ds, folder: dir))
    }

    func testASessionFromAnotherFolderRestartsWithTheFullPrompt() async throws {
        try await checkFolderRefusal(.clean)
    }

    #if os(Windows)
    func testAnotherDiagnosticPreventsReplayingTheFullPrompt() async throws {
        try await checkFolderRefusal(.extraDiagnostic)
    }

    func testFolderRefusalAfterTurnStartDoesNotReplayTheFullPrompt() async throws {
        try await checkFolderRefusal(.turnStarted)
    }
    #endif

    private enum Refusal: String, Sendable { case clean, extraDiagnostic, turnStarted }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [CallEvent] = []
        func add(_ event: CallEvent) { lock.withLock { entries.append(event) } }
        var events: [CallEvent] { lock.withLock { entries } }
    }

    private func checkFolderRefusal(_ refusal: Refusal) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("source"), temp = root.appendingPathComponent("temp")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        // Keep shell startup diagnostics out of the child's protocol. Write
        // UTF-8 bytes directly so even a second line on stderr is observable.
        let script = try TestProgram.install(#"""
        #!/usr/bin/python3 -I
        import json, sys
        def emit(event):
            data = json.dumps(event, ensure_ascii=False, separators=(',', ':'))
            sys.stdout.buffer.write(data.encode('utf-8') + b'\n')
            sys.stdout.buffer.flush()
        prompt = sys.stdin.buffer.read().decode('utf-8')
        if '--session-id' in sys.argv:
            if sys.argv[sys.argv.index('--session-id') + 1] != 's-old':
                sys.exit(2)
            if '\#(refusal.rawValue)' == 'turnStarted':
                emit(dict(type='status', phase='turn_start', turn=1))
            message = 'session "s-old" was recorded in "/a", not "/b"'
            emit(dict(type='error', message=message))
            if '\#(refusal.rawValue)' == 'extraDiagnostic':
                sys.stderr.buffer.write(b'X' * 54 + b'\n')
            sys.stderr.buffer.write(('dsh: ' + message + '\n').encode('utf-8'))
            sys.exit(1)
        emit(dict(type='session', sessionId='s-new', cwd='/b'))
        emit(dict(type='final', text=prompt))
        """#, at: root.appendingPathComponent("dsh"))

        // Observe the real transport before the event parser chooses the
        // user-facing error, which intentionally hides the rest of stderr.
        let stream = CLIStream { command, cancellation, delivered, receive in
            var stdout = Data()
            let exit = try CLIStream.system.run(command, cancellation, delivered) { chunk in
                stdout.append(chunk)
                try receive(chunk)
            }
            if command.arguments.contains("--session-id") {
                XCTAssertEqual(command.input, Data("只有新的一句".utf8))
                let start = refusal == .turnStarted ? #"{"type":"status","phase":"turn_start","turn":1}"# + "\n" : ""
                let error = #"{"type":"error","message":"session \"s-old\" was recorded in \"/a\", not \"/b\""}"# + "\n"
                let prefix = refusal == .extraDiagnostic ? String(repeating: "X", count: 54) + "\n" : ""
                let reason = #"dsh: session "s-old" was recorded in "/a", not "/b""# + "\n"
                XCTAssertEqual(stdout, Data((start + error).utf8))
                XCTAssertEqual(exit.errors, Data((prefix + reason).utf8))
                XCTAssertEqual(exit.status, 1)
            } else {
                XCTAssertEqual(refusal, .clean)
                XCTAssertEqual(command.input, Data("完整前情".utf8))
                let session = #"{"type":"session","sessionId":"s-new","cwd":"/b"}"# + "\n"
                let final = #"{"type":"final","text":"完整前情"}"# + "\n"
                XCTAssertEqual(stdout, Data((session + final).utf8))
                XCTAssertTrue(exit.errors.isEmpty)
                XCTAssertEqual(exit.status, 0)
            }
            return exit
        }
        let runner = CLIProcessRunner(executors: CLIExecutors(
            codex: CodexAppServerRunner(renderer: UnexpectedPDFRenderer()), stream: stream,
            zcode: ZCodeCLI(inspector: UnexpectedInspector()), deepSeekTemporary: temp))
        let calls = Calls()
        runner.observer = { _, event in calls.add(event) }
        let ds = MemberID(rawValue: "m-cccccc")
        runner.setDefaults(ds, executor: .deepseek, model: "", effort: "")
        var options = CLIRunOptions()
        options.session = SessionPlan(resumeID: "s-old", fallbackPrompt: "完整前情")
        do {
            let settings = NativeSettings(deepseekPath: script.path, workspacePath: dir.path)
            let result = try await runner.runDetailed(agent: ds, prompt: "只有新的一句", settings: settings,
                                                      fallbackWorkspace: dir, options: options) { _ in }
            XCTAssertEqual(refusal, .clean)
            XCTAssertEqual(result.text, "完整前情")
            XCTAssertEqual(result.sessionID, "s-new")
            XCTAssertFalse(result.resumed)
            XCTAssertEqual(calls.events, [.attempt, .delivered, .notReached, .attempt, .delivered, .completed])
        } catch NativeCLIError.processFailed(let message) {
            XCTAssertNotEqual(refusal, .clean, message)
            XCTAssertTrue(message.contains("s-old"))
            XCTAssertEqual(calls.events, [.attempt, .delivered, .unknown])
        }
    }

    func testAnErrorEventIsAFailure() {
        var parser = CLIEventAccumulator(agent: .deepseek)
        parser.consume(line: #"{"type":"error","message":"session \"s\" was recorded in \"/a\", not \"/b\""}"#)
        XCTAssertNotNil(parser.failure)
        XCTAssertTrue(DeepSeekHarness.isUnknownSession(#"dsh: session "s" was recorded in "/a", not "/b""#))
    }
}
