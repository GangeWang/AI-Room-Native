import Foundation
import XCTest
@testable import AIROOMCore
import AIROOMProcesses

/// Real workspace copies and leases, with an in-memory child instead of a logged-in CLI.
final class CLIExecutorRoutingTests: XCTestCase {
    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("route-\(UUID())", isDirectory: true)
    #if os(Windows)
    private var binary: URL { root.appendingPathComponent("fixture.exe") }
    #else
    private var binary: URL { root.appendingPathComponent("fixture") }
    #endif
    private let marker = "AIROOM_FIXTURE_WORKER"
    private let prompt = "brief 🫖"

    private final class Records: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String] = []
        func add(_ value: String) { lock.withLock { entries.append(value) } }
        var all: [String] { lock.withLock { entries } }
    }

    override func setUpWithError() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        try Data("desk".utf8).write(to: root.appendingPathComponent("sample.txt"))
    }

    override func tearDownWithError() throws {
        if fm.fileExists(atPath: root.path) { try fm.removeItem(at: root) }
    }

    private func runner(_ stream: CLIStream, zcode: ZCodeCLI = ZCodeCLI(inspector: UnexpectedInspector())) -> CLIProcessRunner {
        CLIProcessRunner(executors: CLIExecutors(codex: CodexAppServerRunner(renderer: UnexpectedPDFRenderer()),
                                                stream: stream, zcode: zcode))
    }

    private func request(_ runner: CLIProcessRunner, _ executor: Executor, access: ExecutionAccess = .readOnly,
                         attachments: [PreparedAttachment] = [], id: UUID = UUID()) async throws -> CLIRunResult {
        var settings = NativeSettings(workspacePath: root.path)
        settings.setPath(binary.path, for: executor)
        let launch = MCPServerLaunch(command: "fixture", arguments: [], environment: [marker: "synthetic"])
        var options = CLIRunOptions(model: "deepseek-flash", attachments: attachments,
                                    worker: CommandWorkerRun(tools: launch, shielded: []))
        // The member is Claude. The worker selection, including the supplied
        // executable and its input format, must win over that member's default.
        options.workerSelection = (executor, "deepseek-flash", "")
        return try await runner.runDetailed(id: id, agent: .claude, prompt: prompt, settings: settings,
                                            fallbackWorkspace: root, access: access, options: options, onUpdate: { _ in })
    }

    func testUnavailableMemberCannotUseAWorkerOverride() async throws {
        let cli = CLIProcessRunner(executors: CLIExecutors(
            codex: CodexAppServerRunner(renderer: UnexpectedPDFRenderer()),
            zcode: ZCodeCLI(inspector: UnexpectedInspector()), resolve: { _, _ in
                XCTFail("No program lookup for a paused member")
                throw NativeCLIError.invalidPrompt
            }))
        cli.setDefaults(.claude, executor: .unavailable, model: "", effort: "")
        do {
            _ = try await request(cli, .codex)
            XCTFail("The saved program must remain unavailable")
        } catch let error as UnavailableProgramError {
            XCTAssertFalse(error.localizedDescription.contains("codex-cli"))
        }
    }

    private func installFixture() throws {
        XCTAssertEqual(try TestProgram.install("#!/bin/sh\nexit 91\n", at: root.appendingPathComponent("fixture")), binary)
    }

    func testClaudeOnlyPassesWorkerEnvironmentInPlace() async throws {
        try installFixture()
        let secrets = Records(), events = Records()
        let host = runner(CLIStream { [self] command, _, delivered, receive in
            secrets.add(command.environment[marker] ?? "-")
            XCTAssertEqual(command.input, Data(prompt.utf8))
            XCTAssertFalse(command.arguments.contains("synthetic"))
            delivered()
            delivered()
            try receive(Data(#"{"type":"result","result":"ok"}"#.utf8))
            try receive(Data())
            return .init(status: 0, errors: Data())
        })
        host.observer = { _, event in events.add(String(describing: event)) }
        for mode in [ExecutionAccess.inPlace, .readOnly, .readFiles, .stagedWrite, .scratch] {
            let result = try await request(host, .claude, access: mode)
            XCTAssertEqual(result.text, "ok")
        }
        XCTAssertEqual(secrets.all, ["synthetic", "-", "-", "-", "-"])
        XCTAssertEqual(events.all, Array(repeating: ["attempt", "delivered", "completed"], count: 5).flatMap { $0 })
    }

    #if !os(Windows)
    func testNonWindowsCopiesKeepTheirPreviousNamesAndAcceptLongWorkingDirectories() throws {
        let source = root.appendingPathComponent("source", isDirectory: true)
        let temp = root.appendingPathComponent(String(repeating: "x", count: 110), isDirectory: true)
            .appendingPathComponent(String(repeating: "y", count: 110), isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: source.appendingPathComponent("note.txt"))
        let key = DeepSeekHarness.copyKey(member: .claude, folder: source)
        for stable in [true, false] {
            let copy = CLICopy(temporary: temp, deepSeekKey: stable ? key : nil)
            let work = try copy.prepare(source: source, cancellation: CLIRunCancellation())
            defer { copy.remove() }
            XCTAssertGreaterThan(work.path.utf16.count, 259)
            if stable {
                XCTAssertEqual(work.path, temp.appendingPathComponent("airoom-readonly-dsh-\(key)/\(DeepSeekHarness.stableCopyID)/work").path)
            } else {
                XCTAssertTrue(work.path.hasPrefix(temp.path + "/airoom-readonly-"))
                XCTAssertNotNil(UUID(uuidString: work.deletingLastPathComponent().lastPathComponent))
            }
            XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("note.txt")), Data("fixture".utf8))
        }
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: temp.path).isEmpty)
    }
    #endif

    func testBusyDeepSeekCopyFallsBackThenReusesTheOriginalLease() async throws {
        try installFixture()
        let first = expectation(description: "first copy held")
        let release = DispatchSemaphore(value: 0)
        let copies = Records(), patches = Records()
        let host = runner(CLIStream { [self] command, _, delivered, receive in
            copies.add(command.directory.path)
            let index = try XCTUnwrap(command.arguments.firstIndex(of: "--patch"))
            let patch = try XCTUnwrap(command.arguments.dropFirst(index + 1).first)
            patches.add(patch)
            XCTAssertEqual(try String(contentsOfFile: patch, encoding: .utf8), DeepSeekHarness.patch(model: "deepseek-flash"))
            XCTAssertEqual(command.environment["DSH_PERMISSION_MODE"], "read-only")
            XCTAssertEqual(command.environment["DSH_TELEMETRY_DISABLED"], "1")
            XCTAssertNil(command.environment[marker])
            XCTAssertEqual(command.input, Data(prompt.utf8))
            XCTAssertEqual(try Data(contentsOf: command.directory.appendingPathComponent("sample.txt")), Data("desk".utf8))
            if copies.all.count == 1 {
                first.fulfill()
                XCTAssertEqual(release.wait(timeout: .now() + 10), .success)
            }
            delivered()
            try receive(Data("{\"type\":\"final\",\"text\":\"ok\"}\n".utf8))
            return .init(status: 0, errors: Data())
        })
        let active = Task { try await request(host, .deepseek) }
        defer { release.signal() }
        await fulfillment(of: [first], timeout: 5)
        _ = try await request(host, .deepseek)
        if let held = copies.all.first { XCTAssertTrue(fm.fileExists(atPath: held)) }
        release.signal()
        _ = try await active.value
        _ = try await request(host, .deepseek)
        let paths = copies.all
        XCTAssertEqual(paths.count, 3)
        guard paths.count == 3 else { return }
        XCTAssertTrue(paths[0].contains("airoom-readonly-dsh-"))
        XCTAssertNotEqual(paths[0], paths[1])
        XCTAssertEqual(paths[0], paths[2])
        XCTAssertEqual(Set(patches.all).count, 3)
        for path in paths + patches.all { XCTAssertFalse(fm.fileExists(atPath: path)) }
    }

    func testStreamFailureAndCancellationReleasePatchesAndCopies() async throws {
        try installFixture()
        for executor in [Executor.deepseek, .antigravity] {
            let paths = Records(), events = Records()
            let host = runner(CLIStream { [self] command, token, _, _ in
                paths.add(command.directory.path)
                XCTAssertNil(command.environment[marker])
                if executor == .deepseek {
                    let index = try XCTUnwrap(command.arguments.firstIndex(of: "--patch"))
                    paths.add(try XCTUnwrap(command.arguments.dropFirst(index + 1).first))
                } else {
                    paths.add(try XCTUnwrap(command.environment["TMPDIR"]))
                }
                if paths.all.count == 4 { token.cancel() }
                throw CocoaError(.fileReadUnknown)
            })
            host.observer = { _, event in events.add(String(describing: event)) }
            for cancel in [false, true] {
                do {
                    _ = try await request(host, executor)
                    XCTFail("expected error")
                } catch NativeCLIError.cancelled { XCTAssertTrue(cancel) }
                catch { XCTAssertFalse(cancel); XCTAssertEqual((error as? CocoaError)?.code, .fileReadUnknown) }
                for path in paths.all { XCTAssertFalse(fm.fileExists(atPath: path)) }
            }
            let all = paths.all
            XCTAssertEqual(all.count, 4)
            if executor == .deepseek, all.count == 4 { XCTAssertEqual(all[0], all[2]) }
            XCTAssertEqual(events.all, ["attempt", "notSent", "attempt", "notSent"])
        }
    }

    func testAntigravityReceivesAttachmentsAndAnIsolatedTemporaryDirectory() async throws {
        try installFixture()
        let paths = Records()
        let image = PreparedAttachment(attachment: ChatAttachment(fileName: "測試.png", kind: .image,
                                                                  mediaType: "image/png", byteCount: 4),
                                       file: root.appendingPathComponent("sample.txt"))
        let host = runner(CLIStream { [self] command, _, delivered, receive in
            let folder = try XCTUnwrap(command.environment["TMPDIR"])
            paths.add(folder)
            XCTAssertEqual(command.environment["TMP"], folder)
            XCTAssertEqual(command.environment["TEMP"], folder)
            XCTAssertTrue(folder.contains("airoom-agy-"))
            XCTAssertNil(command.environment[marker])
            #if !os(Windows) // There the account's own temporary folder is already closed to others.
            XCTAssertEqual(try fm.attributesOfItem(atPath: folder)[.posixPermissions] as? Int, 0o700)
            #endif
            let value = try XCTUnwrap(JSONSerialization.jsonObject(with: command.input) as? [String: Any])
            let content = try XCTUnwrap((value["message"] as? [String: Any])?["content"] as? String)
            XCTAssertTrue(content.hasPrefix(prompt))
            XCTAssertTrue(content.contains(image.file.path))
            XCTAssertTrue(command.arguments.contains("--add-dir"))
            delivered()
            try receive(Data("{\"event\":\"result\",\"result\":{\"status\":\"SUCCESS\",\"response\":\"ok\"}}\n".utf8))
            return .init(status: 0, errors: Data())
        })
        for _ in 0..<2 { _ = try await request(host, .antigravity, access: .inPlace, attachments: [image]) }
        XCTAssertEqual(Set(paths.all).count, 2)
        for path in paths.all { XCTAssertFalse(fm.fileExists(atPath: path)) }
    }

    func testZCodeMissingAndUnreadableLoginStayOffTheSharedPipe() async throws {
        try installFixture()
        for unreadable in [false, true] {
            let calls = Records()
            let zcode = ZCodeCLI(turn: { _, _, _ in XCTFail("Not signed in"); throw CancellationError() }, loadAuth: { url in calls.add(url.lastPathComponent); return nil }, unreadable: { unreadable })
            let host = runner(CLIStream { _, _, _, _ in
                XCTFail("ZCode must use its own transport")
                throw CancellationError()
            }, zcode: zcode)
            do {
                _ = try await request(host, .zcode)
                XCTFail("missing credentials")
            } catch NativeCLIError.processFailed(let detail) {
                XCTAssertTrue(detail.contains(unreadable ? "加密格式" : "尚未登入"))
            }
            XCTAssertEqual(calls.all, [binary.lastPathComponent])
        }
    }

    func testOfflineZCodeUsesItsOwnTransportOnceAndReleasesCopy() async throws {
        try installFixture()
        let copies = Records(), events = Records()
        let zcode = ZCodeCLI(turn: { attempt, folder, _ in
            copies.add(folder.path)
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("sample.txt").path))
            XCTAssertNil(attempt.environment["AIROOM_FIXTURE_WORKER"])
            attempt.delivered()
            return CLIRunResult(text: "offline")
        }, loadAuth: { binary in
            ZCode.Auth(token: "synthetic", deviceMid: "", builtinFile: binary,
                       basedOnRevision: "test", modelIDs: [], appVersion: "offline")
        })
        let host = runner(CLIStream { _, _, _, _ in
            XCTFail("unexpected shared pipe")
            throw CancellationError()
        }, zcode: zcode)
        host.observer = { _, event in events.add(String(describing: event)) }
        let result = try await request(host, .zcode)
        XCTAssertEqual(result.text, "offline")
        XCTAssertEqual(events.all, ["attempt", "delivered", "completed"])
        XCTAssertEqual(copies.all.count, 1)
        let folder = try XCTUnwrap(copies.all.first)
        XCTAssertNotEqual(folder, root.path)
        XCTAssertFalse(fm.fileExists(atPath: folder))
        XCTAssertTrue(fm.fileExists(atPath: root.path))
    }

    func testRemovedWorkingDirectoryStopsAfterOneLookupAndBeforeLaunch() async throws {
        let calls = Records()
        let executors = CLIExecutors(codex: CodexAppServerRunner(renderer: UnexpectedPDFRenderer()),
                                     stream: CLIStream { _, _, _, _ in
            XCTFail("workspace missing")
            throw CancellationError()
        }, zcode: ZCodeCLI(inspector: UnexpectedInspector()), resolve: { [self] executor, _ in
            calls.add(executor.rawValue)
            try fm.removeItem(at: root)
            return root.appendingPathComponent("fixture")
        })
        let host = CLIProcessRunner(executors: executors)
        host.observer = { _, event in calls.add(String(describing: event)) }
        do {
            _ = try await request(host, .antigravity)
            XCTFail("invalid working directory")
        } catch NativeCLIError.invalidWorkspace(let path) {
            XCTAssertEqual(path, root.path)
        }
        XCTAssertEqual(calls.all, ["attempt", Executor.antigravity.rawValue, "notSent"])
    }

    func testCompanionMustBeExecutableAndNextToTheHost() throws {
        let host = root.appendingPathComponent("host")
        let helper = binary
        XCTAssertNil(ExecutableDiscovery.companion(named: "fixture", beside: nil))
        XCTAssertNil(ExecutableDiscovery.companion(named: "fixture", beside: host))
        try installFixture()
        XCTAssertEqual(ExecutableDiscovery.companion(named: "fixture", beside: host), helper)
        #if os(Windows)
        try fm.moveItem(at: helper, to: helper.deletingPathExtension().appendingPathExtension("txt")) // the name decides there
        #else
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: helper.path)
        #endif
        XCTAssertFalse(ExecutableDiscovery.isExecutable(helper))
        XCTAssertNil(ExecutableDiscovery.companion(named: "fixture", beside: host))
    }

    func testGitHubHelperReceivesOnlyThePlannedCommandAndBodyOnStdin() throws {
        var tool = root.appendingPathComponent("fixture")
        let fixture = #"""
        #!/bin/sh
        test "$GH_PROMPT_DISABLED:$GH_NO_UPDATE_NOTIFIER:$NO_COLOR:$GIT_TERMINAL_PROMPT" = 1:1:1:0 || exit 5
        test "$#" -eq 10 || exit 6
        test "$*" = "pr create --repo github.com/fixture/sample --head work --title two words --body-file -" || exit 7
        test "$(cat)" = "body via stdin" || exit 8
        printf 'created\nhttps://example.invalid/pull/1\n'
        """#
        try Data(fixture.utf8).write(to: tool)
        tool = try TestProgram.startable(tool)
        let cli = GitHubCLI(executable: tool)
        XCTAssertTrue(cli.isAvailable)
        XCTAssertFalse(GitHubCLI(executable: nil).isAvailable)
        XCTAssertThrowsError(try cli.open(branch: "work", title: "two words", body: "body via stdin",
                                           repository: nil, in: root)) {
            XCTAssertEqual($0 as? CommandDeliveryError, .planChanged)
        }
        XCTAssertEqual(try cli.open(branch: "work", title: "two words", body: "body via stdin",
                                    repository: "fixture/sample", in: root), "https://example.invalid/pull/1")
    }
}
