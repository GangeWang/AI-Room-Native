import Foundation
import XCTest
@testable import AIROOMCore

/// Collects what a bridge writes to stdout and sends to AI Room.
private final class BridgeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var outputs: [[String: Any]] = []
    private var sentMessages: [CommandLinkMessage] = []
    var linkUp = true
    var beforeSend: ((CommandLinkMessage) -> Void)?

    func output(_ data: Data) {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        lock.lock(); outputs.append(object); lock.unlock()
    }

    func send(_ message: CommandLinkMessage) -> Bool {
        beforeSend?(message)
        lock.lock(); defer { lock.unlock() }
        guard linkUp else { return false }
        sentMessages.append(message)
        return true
    }

    var written: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return outputs }
    var sent: [CommandLinkMessage] { lock.lock(); defer { lock.unlock() }; return sentMessages }
}

final class CommandLinkTests: XCTestCase {
    private func bridge(_ server: CommandTools.Server, linked: Bool = true) -> (CommandMCPBridge, BridgeRecorder) {
        let recorder = BridgeRecorder()
        recorder.linkUp = linked
        let bridge = CommandMCPBridge(server: server, english: false,
                                      send: { recorder.send($0) }, output: { recorder.output($0) })
        return (bridge, recorder)
    }

    private func toolResult(_ object: [String: Any]) -> (text: String, isError: Bool)? {
        guard let result = object["result"] as? [String: Any],
              let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String else { return nil }
        return (text, result["isError"] as? Bool ?? false)
    }

    func testMessagesRoundTripAndArgumentsDecodeAsAnObject() {
        let message = CommandLinkMessage(kind: .call, id: "1", tool: "dispatch", arguments: #"{"member":"Gemini","files":["a b.txt"]}"#)
        XCTAssertEqual(CommandLinkMessage.parse(message.encoded()), message)
        XCTAssertEqual(message.argumentObject["member"] as? String, "Gemini")
        XCTAssertEqual(message.argumentObject["files"] as? [String], ["a b.txt"])
        XCTAssertTrue(CommandLinkMessage(kind: .call, arguments: "[1]").argumentObject.isEmpty)
        XCTAssertNil(CommandLinkMessage.parse(Data("not json".utf8)))
        XCTAssertEqual(CommandCaller.commander(room: UUID()).server, .command)
        XCTAssertEqual(CommandCaller.worker(room: UUID(), task: UUID()).server, .worktree)
    }

    func testTheBridgeAnswersTheHandshakeAndListsOnlyItsOwnTools() {
        let (bridge, recorder) = bridge(.worktree)
        bridge.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]])
        bridge.handle(["jsonrpc": "2.0", "method": "notifications/initialized"])
        bridge.handle(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        bridge.handle(["jsonrpc": "2.0", "id": 3, "method": "resources/list"])
        let out = recorder.written
        XCTAssertEqual(out.count, 3, "A notification gets no answer.")
        let info = (out[0]["result"] as? [String: Any])?["serverInfo"] as? [String: Any]
        XCTAssertEqual(info?["name"] as? String, "airoom-worktree")
        let tools = ((out[1]["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
        XCTAssertEqual(tools, ["claim_files", "commit"])
        XCTAssertEqual((out[2]["error"] as? [String: Any])?["code"] as? Int, -32601)
        XCTAssertTrue(recorder.sent.isEmpty, "Nothing goes to AI Room until a tool is called.")
    }

    func testACallIsRelayedAndAnsweredWithAIRoomsReplyEvenOutOfOrder() throws {
        let (bridge, recorder) = bridge(.command)
        bridge.handle(["jsonrpc": "2.0", "id": 7, "method": "tools/call",
                       "params": ["name": "wait", "arguments": ["timeout_seconds": 30]]])
        bridge.handle(["jsonrpc": "2.0", "id": "b", "method": "tools/call", "params": ["name": "list_members"]])
        let sent = recorder.sent
        XCTAssertEqual(sent.map(\.tool), ["wait", "list_members"])
        XCTAssertEqual(sent[0].argumentObject["timeout_seconds"] as? Int, 30)
        XCTAssertNotEqual(sent[0].id, sent[1].id)
        XCTAssertTrue(recorder.written.isEmpty, "No answer before AI Room replies.")

        bridge.received(CommandLinkMessage(kind: .reply, id: sent[1].id, text: "Gemini: free"))
        bridge.received(CommandLinkMessage(kind: .reply, id: "unknown", text: "stray"))
        bridge.received(CommandLinkMessage(kind: .reply, id: sent[0].id, text: "nothing finished", isError: true))
        bridge.received(CommandLinkMessage(kind: .reply, id: sent[0].id, text: "twice"))
        let out = recorder.written
        XCTAssertEqual(out.count, 2, "Each call is answered once; stray and repeated replies are dropped.")
        XCTAssertEqual(out[0]["id"] as? String, "b")
        XCTAssertEqual(toolResult(out[0])?.text, "Gemini: free")
        XCTAssertEqual(out[1]["id"] as? Int, 7)
        XCTAssertEqual(toolResult(out[1])?.isError, true)
    }

    func testDisconnectAndFailedWriteCompleteTheRequestOnlyOnce() {
        let (bridge, recorder) = bridge(.command)
        recorder.linkUp = false
        recorder.beforeSend = { [weak bridge] message in bridge?.linkLost([message.id ?? ""]) }
        bridge.handle(["jsonrpc": "2.0", "id": 18, "method": "tools/call", "params": ["name": "list_members"]])
        XCTAssertEqual(recorder.written.map { $0["id"] as? Int }, [18])
        XCTAssertEqual(recorder.written.first.flatMap(toolResult)?.isError, true)
    }

    func testWithoutAIRoomEveryCallFailsAtOnce() {
        let (offline, offlineRecorder) = bridge(.command, linked: false)
        offline.handle(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "list_members"]])
        XCTAssertEqual(offlineRecorder.written.map { $0["id"] as? Int }, [1])
        XCTAssertEqual(toolResult(offlineRecorder.written[0])?.isError, true)
    }

    /// A lost link fails only the calls it carried; the next call goes out again
    /// (the link client reconnects) and gets AI Room's real answer.
    func testALostLinkFailsItsWaitingCallsAndLaterCallsAreSentAgain() {
        let (bridge, recorder) = bridge(.command)
        bridge.handle(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "wait"]])
        bridge.handle(["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "task_status"]])
        let carried = recorder.sent
        XCTAssertEqual(carried.count, 2)
        bridge.linkLost([carried[0].id ?? ""])
        bridge.linkLost([carried[0].id ?? ""])
        bridge.handle(["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "list_members"]])
        XCTAssertEqual(recorder.sent.count, 3, "The call after the loss was sent, not refused.")
        bridge.received(CommandLinkMessage(kind: .reply, id: recorder.sent[2].id, text: "Gemini: free"))
        bridge.received(CommandLinkMessage(kind: .reply, id: carried[1].id, text: "T1 running"))
        let out = recorder.written
        XCTAssertEqual(out.map { $0["id"] as? Int }, [1, 3, 2], "Each call is answered exactly once.")
        XCTAssertEqual(toolResult(out[0])?.isError, true)
        XCTAssertEqual(toolResult(out[1])?.text, "Gemini: free")
        XCTAssertEqual(toolResult(out[2])?.text, "T1 running")
    }
}

final class CommandAgentPlanTests: XCTestCase {
    private let launch = CommandAgentPlan.launch(executable: URL(fileURLWithPath: "/App/airoom-command"), server: .command,
                                                 socket: "/tmp/s.sock", secret: "s3cret", english: true)

    func testTheSecretTravelsInTheEnvironmentNotTheArguments() {
        XCTAssertEqual(launch.command, "/App/airoom-command")
        XCTAssertEqual(launch.arguments, ["--server", "command", "--socket", "/tmp/s.sock", "--english"])
        XCTAssertEqual(launch.environment, [CommandHub.secretVariable: "s3cret"])
    }

    func testTheClaudeCommanderReadsButCannotWriteOrRunCommands() throws {
        let plan = CommandAgentPlan.commander(launch: launch, model: "opus", effort: "high")
        let args = plan.claudeArguments
        XCTAssertEqual(plan.claudeEnvironment, launch.environment)
        XCTAssertFalse(args.contains { $0.contains("s3cret") })
        XCTAssertEqual(args[args.firstIndex(of: "--tools")! + 1], "Read,Glob,Grep")
        XCTAssertEqual(args[args.firstIndex(of: "--allowedTools")! + 1], "mcp__command",
                       "Only the command tools are pre-approved; reading outside the folder needs a permission no one gives.")
        XCTAssertTrue(args.contains("--strict-mcp-config"))
        for forbidden in ["Bash", "Edit", "Write", "--dangerously-skip-permissions", "bypassPermissions", "acceptEdits"] {
            XCTAssertFalse(args.contains { $0.contains(forbidden) && !$0.hasPrefix("{") }, forbidden)
        }
        let config = try XCTUnwrap(args[args.firstIndex(of: "--mcp-config")! + 1].data(using: .utf8))
        let servers = try XCTUnwrap((JSONSerialization.jsonObject(with: config) as? [String: Any])?["mcpServers"] as? [String: Any])
        XCTAssertEqual(Array(servers.keys), ["command"])
        let server = try XCTUnwrap(servers["command"] as? [String: Any])
        XCTAssertEqual(server["env"] as? [String: String], [CommandHub.secretVariable: "${AIROOM_COMMAND_SECRET}"])
        XCTAssertEqual(args.suffix(4), ["--model", "opus", "--effort", "high"])
    }

    func testTheCodexCommanderUsesAppFileToolsWithShellDisabled() {
        let plan = CommandAgentPlan.commander(launch: launch, model: "", effort: "")
        let config = plan.codexThreadConfig(["github", "command"])
        XCTAssertTrue(plan.codexWorktreeTools)
        XCTAssertEqual(config["features.shell_tool"] as? Bool, false)
        XCTAssertEqual(config["features.unified_exec"] as? Bool, false)
        for feature in ["plugins", "apps", "computer_use", "multi_agent", "hooks", "web_search_request"] {
            XCTAssertEqual(config["features.\(feature)"] as? Bool, false, feature)
        }
        XCTAssertEqual(config["mcp_servers.github.enabled"] as? Bool, false)
        XCTAssertNil(config["mcp_servers.command.enabled"])
        XCTAssertEqual(config["mcp_servers.command.command"] as? String, "/App/airoom-command")
        XCTAssertEqual(config["mcp_servers.command.env"] as? [String: String], [CommandHub.secretVariable: "s3cret"])
        XCTAssertEqual(config["web_search"] as? String, "disabled")
    }

    func testTheLivePlanIsUnchanged() {
        let body = MCPServerLaunch(command: "/b", arguments: ["--member", "claude"], environment: ["K": "V"])
        let plan = LiveAgentPlan.session(body: body, model: "sonnet", effort: "")
        XCTAssertEqual(plan.server, "body")
        XCTAssertEqual(plan.claudeArguments, LiveAgentPlan.claudeArguments(body: body, model: "sonnet", effort: ""))
        XCTAssertEqual(plan.claudeArguments[plan.claudeArguments.firstIndex(of: "--tools")! + 1], "")
        XCTAssertEqual(plan.codexThreadConfig(["x"])["features.shell_tool"] as? Bool, false)
        XCTAssertEqual(plan.codexThreadConfig(["x"])["mcp_servers.body.default_tools_approval_mode"] as? String, "approve")
        XCTAssertNil(plan.codexThreadConfig(["x"])["mcp_servers.x.default_tools_approval_mode"], "Only AI Room's own server.")
    }

    func testTheBriefNamesTheGoalTeamBudgetAndOwnerLabel() {
        let zh = CommandPrompt.brief(goal: "整理 notes.md", branch: "command-room/20261204-notes", members: ["Gemini（Gemini CLI）"],
                                     budget: CommandBudget(limit: 0), commander: .claude, english: false)
        XCTAssertTrue(zh.contains("整理 notes.md") && zh.contains("command-room/20261204-notes") && zh.contains("Gemini（Gemini CLI）"))
        XCTAssertTrue(zh.contains("無上限"))
        XCTAssertTrue(zh.contains("[擁有者]"))
        for tool in CommandTools.names(.command) { XCTAssertTrue(zh.contains(tool), tool) }
        let en = CommandPrompt.brief(goal: "x", branch: "b", members: [], budget: CommandBudget(limit: 20, used: 3),
                                     commander: .claude, english: true)
        XCTAssertTrue(en.contains("3 of 20 calls used"))
    }

    /// Codex has no Read, Glob or Grep; telling it to use them left a live Codex
    /// commander unable to read anything (2026-12-05).
    func testTheBriefTellsEachCommanderHowItCanReadFiles() {
        for english in [false, true] {
            let claude = CommandPrompt.brief(goal: "x", branch: "b", members: [], budget: CommandBudget(limit: 0),
                                             commander: .claude, english: english)
            let codex = CommandPrompt.brief(goal: "x", branch: "b", members: [], budget: CommandBudget(limit: 0),
                                            commander: .codex, english: english)
            XCTAssertTrue(claude.contains("Read") && claude.contains("Grep"))
            XCTAssertFalse(codex.contains("Read") || codex.contains("Glob") || codex.contains("Grep"), codex)
            XCTAssertTrue(codex.contains("list_worktree_directory") && codex.contains("read_worktree_file"), codex)
        }
        XCTAssertEqual(CommandPrompt.owner("先停一下", english: false), "[擁有者] 先停一下")
    }
}

final class AgentSessionReplyTests: XCTestCase {
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        func add(_ text: String) { lock.lock(); list.append(text); lock.unlock() }
        var texts: [String] { lock.lock(); defer { lock.unlock() }; return list }
    }

    /// Waits for something the stand-in program does. How soon it gets there is up to the computer, not to the session.
    private func wait(for what: String, line: UInt = #line, until done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !done() {
            guard ContinuousClock.now < deadline else { XCTFail("never: \(what)", line: line); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// A stand-in "claude" that answers every message with a closing text.
    func testOnlySuccessfulClosingTextIsHandedOver() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-fake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var script = folder.appendingPathComponent("claude")
        try """
        #!/bin/sh
        n=0
        while IFS= read -r line; do
          n=$((n+1))
          printf '{"type":"assistant","message":{"content":[{"type":"text","text":"thinking"}]}}\\n'
          if [ "$n" = 2 ] || [ "$n" = 4 ]; then
            printf '{"type":"result","subtype":"error_during_execution","is_error":true,"result":"Interrupted"}\\n'
          else
            printf '{"type":"result","subtype":"success","result":"Turn %s done"}\\n' "$n"
          fi
        done
        """.write(to: script, atomically: true, encoding: .utf8)
        script = try TestProgram.startable(script)
        let launch = MCPServerLaunch(command: "/bin/true", arguments: [], environment: [:])
        let session = AgentSession(kind: .claude, binary: script, cwd: folder,
                                       plan: CommandAgentPlan.commander(launch: launch, model: "", effort: ""))
        let box = Box()
        session.onReply = { box.add($0) }
        try await session.start()
        defer { session.stop() }
        let first = await session.sendAndAwaitTurn("goal", timeout: 10)
        let second = await session.sendAndAwaitTurn("[擁有者] 繼續", timeout: 10)
        let third = await session.sendAndAwaitTurn("[擁有者] 再試一次", timeout: 10)
        XCTAssertEqual([first, second, third], [.completed, .failed("Interrupted"), .completed])
        let failure = await session.sendAndAwaitTurn("Return a typed error", timeout: 10)
        XCTAssertEqual(failure, .failed("Interrupted"))
        XCTAssertEqual(box.texts, ["Turn 1 done", "Turn 3 done"])
    }

    func testCodexReportsTurnRejectionAndFailedTurnReasons() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var script = folder.appendingPathComponent("codex")
        try #"""
        #!/bin/sh
        if [ "$1" != app-server ]; then printf '[]\n'; exit 0; fi
        n=0
        while IFS= read -r line; do
          case "$line" in
            *'"initialize"'*) printf '{"id":1,"result":{}}\n' ;;
            *'"thread/start"'*) printf '{"id":2,"result":{"thread":{"id":"fixture"}}}\n' ;;
            *'"turn/start"'*)
              n=$((n+1))
              if [ "$n" = 1 ]; then
                printf '{"id":10,"error":{"code":-1,"message":"Usage limit reached"}}\n'
              else
                printf '{"method":"turn/completed","params":{"turn":{"status":"failed","error":{"message":"Fixture failed"}}}}\n'
              fi ;;
          esac
        done
        """#.write(to: script, atomically: true, encoding: .utf8)
        script = try TestProgram.startable(script)
        let launch = MCPServerLaunch(command: "/bin/true", arguments: [], environment: [:])
        let session = AgentSession(kind: .codex, binary: script, cwd: folder,
                                   plan: LiveAgentPlan.session(body: launch, model: "", effort: ""))
        try await session.start()
        defer { session.stop() }
        let rejected = await session.sendAndAwaitTurn("First", timeout: 5)
        let failed = await session.sendAndAwaitTurn("Second", timeout: 5)
        let third = await session.sendAndAwaitTurn("Third", timeout: 5)
        XCTAssertEqual(rejected, .failed("Usage limit reached"))
        XCTAssertEqual(failed, .failed("Fixture failed"))
        XCTAssertEqual(third, .failed("Fixture failed"))
    }

    func testTimedOutQueuedTextIsWithdrawnButSentTextMayHaveUsedACall() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-turn-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var script = folder.appendingPathComponent("claude")
        try #"""
        #!/bin/sh
        while IFS= read -r line; do
          printf '%s\n' "$line" >> messages.log
          if [ ! -e first-turn ]; then
            touch first-turn
            while [ ! -e release ]; do sleep 0.05; done
          fi
          printf '{"type":"result","subtype":"success","result":"Turn finished"}\n'
        done
        """#.write(to: script, atomically: true, encoding: .utf8)
        script = try TestProgram.startable(script)
        let launch = MCPServerLaunch(command: "/bin/true", arguments: [], environment: [:])
        let session = AgentSession(kind: .claude, binary: script, cwd: folder,
                                   plan: CommandAgentPlan.commander(launch: launch, model: "", effort: ""))
        try await session.start()
        defer { session.stop() }
        let sent = await session.sendAndAwaitTurn("sent request", timeout: 1)
        XCTAssertEqual(sent, .completionUnconfirmed)
        // The request is in the pipe. A program that is still starting reads it later.
        try await wait(for: "first turn") { FileManager.default.fileExists(atPath: folder.appendingPathComponent("first-turn").path) }
        let queued = await session.sendAndAwaitTurn("expired request", timeout: 1)
        XCTAssertEqual(queued, .notSent)
        try Data().write(to: folder.appendingPathComponent("release"))
        let completed = await session.sendAndAwaitTurn("fresh request", timeout: 5)
        XCTAssertEqual(completed, .completed)
        let messages = try String(contentsOf: folder.appendingPathComponent("messages.log"), encoding: .utf8)
        XCTAssertTrue(messages.contains("sent request"))
        XCTAssertTrue(messages.contains("fresh request"))
        XCTAssertFalse(messages.contains("expired request"))
    }

    /// `codex mcp list` that never answers must not hang the start (the live
    /// show starts its sessions on the main thread).
    func testACodexThatNeverListsItsServersFailsToStartInsteadOfHanging() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-fake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var script = folder.appendingPathComponent("codex")
        try """
        #!/bin/sh
        if [ "$1" != app-server ]; then exec 1>&-; exec sleep 30; fi
        exit 0
        """.write(to: script, atomically: true, encoding: .utf8)
        script = try TestProgram.startable(script)
        let launch = MCPServerLaunch(command: "/bin/true", arguments: [], environment: [:])
        let session = AgentSession(kind: .codex, binary: script, cwd: folder,
                                   plan: CommandAgentPlan.commander(launch: launch, model: "", effort: ""),
                                   serverListTimeout: 0.5)
        let started = Date()
        do {
            try await session.start()
            XCTFail("A stalled inventory must stop startup.")
            session.stop()
        } catch {
            XCTAssertEqual(error as? AgentSessionError, .serverListTimedOut(1))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testStoppingTheSessionCancelsAnInventoryInProgress() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("airoom-inventory-stop-\(UUID())")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        var script = folder.appendingPathComponent("codex")
        try """
        #!/bin/sh
        if [ "$1" = app-server ]; then
          touch agent-started
          exit 0
        fi
        touch inventory-started
        exec sleep 30
        """.write(to: script, atomically: true, encoding: .utf8)
        script = try TestProgram.startable(script)
        let launch = MCPServerLaunch(command: "/bin/true", arguments: [], environment: [:])
        let session = AgentSession(kind: .codex, binary: script, cwd: folder,
                                   plan: CommandAgentPlan.commander(launch: launch, model: "", effort: ""),
                                   serverListTimeout: 8)
        let starting = Task { try await session.start() }
        defer { starting.cancel(); session.stop() }
        let marker = folder.appendingPathComponent("inventory-started")
        let deadline = ContinuousClock.now + .seconds(4)
        while !files.fileExists(atPath: marker.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(files.fileExists(atPath: marker.path))
        let stopped = ContinuousClock.now
        session.stop()
        do {
            try await starting.value
            XCTFail("The stopped session must not finish starting.")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertLessThan(stopped.duration(to: .now), .seconds(3))
        XCTAssertFalse(files.fileExists(atPath: folder.appendingPathComponent("agent-started").path))
    }

    /// A Codex that cannot list its servers no longer starts at all, so the
    /// message has to tell the owner where to look.
    func testInventoryErrorsTellTheOwnerWhatToRun() {
        for error in [AgentSessionError.serverListTimedOut(20), .serverListFailed, .serverListInvalid] {
            XCTAssertTrue(error.localizedDescription.contains("codex mcp list"), error.localizedDescription)
        }
    }

    func testAnUnsuccessfulCodexInventoryStopsStartup() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-inventory-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var script = folder.appendingPathComponent("codex")
        let launch = MCPServerLaunch(command: "/bin/true", arguments: [], environment: [:])
        for (inventory, expected) in [
            ("printf '[]'; exit 1", AgentSessionError.serverListFailed),
            ("printf 'invalid'; exit 0", AgentSessionError.serverListInvalid),
        ] {
            try "#!/bin/sh\n\(inventory)\n".write(to: script, atomically: true, encoding: .utf8)
            script = try TestProgram.startable(script)
            let session = AgentSession(kind: .codex, binary: script, cwd: folder,
                                       plan: CommandAgentPlan.commander(launch: launch, model: "", effort: ""))
            defer { session.stop() }
            do {
                try await session.start()
                XCTFail("A failed MCP inventory must prevent startup.")
            } catch {
                XCTAssertEqual(error as? AgentSessionError, expected)
            }
        }
    }

    func testCodexCommanderReadsAProjectFileThroughTheApp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-reader-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("local fixture only".utf8).write(to: folder.appendingPathComponent("goal.txt"))
        var script = folder.appendingPathComponent("codex")
        try #"""
        #!/bin/sh
        if [ "$1" != app-server ]; then printf '[]\n'; exit 0; fi
        while IFS= read -r line; do
          case "$line" in
            *'"initialize"'*) printf '{"id":1,"result":{}}\n' ;;
            *'"thread/start"'*)
              case "$line" in
                *'"dynamicTools"'*) ;;
                *) exit 5 ;;
              esac
              case "$line" in
                *'"environments":[]'*) ;;
                *) exit 6 ;;
              esac
              printf '{"id":2,"result":{"thread":{"id":"fixture"}}}\n' ;;
            *'"turn/start"'*)
              printf '{"id":"read","method":"item/tool/call","params":{"tool":"read_worktree_file","threadId":"fixture","arguments":{"path":"goal.txt"}}}\n' ;;
            *'local fixture only'*)
              printf '{"method":"turn/completed","params":{"turn":{"status":"completed"}}}\n' ;;
          esac
        done
        """#.write(to: script, atomically: true, encoding: .utf8)
        script = try TestProgram.startable(script)
        let launch = MCPServerLaunch(command: "/bin/true", arguments: [], environment: [:])
        let session = AgentSession(kind: .codex, binary: script, cwd: folder,
                                   plan: CommandAgentPlan.commander(launch: launch, model: "", effort: ""))
        try await session.start()
        defer { session.stop() }
        let finished = await session.sendAndAwaitTurn("Fixture request", timeout: 5)
        XCTAssertEqual(finished, .completed)
    }

    /// Codex can start sub-agents, whose events share the stream. A
    /// sub-agent's turn end must not end the session's turn, and its text is
    /// not the session's reply (found live 2026-12-05).
    func testEventsFromAnotherCodexThreadAreIgnored() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-fake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var script = folder.appendingPathComponent("codex")
        try #"""
        #!/bin/sh
        if [ "$1" != app-server ]; then printf '[]\n'; exit 0; fi
        while IFS= read -r line; do
          case "$line" in
            *'"initialize"'*) printf '{"id":1,"result":{}}\n' ;;
            *'"thread/start"'*) printf '{"id":2,"result":{"thread":{"id":"commander"}}}\n' ;;
            *'"turn/start"'*)
              printf '{"method":"turn/started","params":{"threadId":"helper","turn":{"id":"helper-turn"}}}\n'
              IFS= read -r interrupt
              printf '%s\n' "$interrupt" > interrupt.json
              id=$(printf '%s' "$interrupt" | sed -E 's/.*"id":([0-9]+).*/\1/')
              printf '{"id":%s,"error":{"message":"already finished"}}\n' "$id"
              printf '{"method":"item/completed","params":{"threadId":"helper","item":{"type":"agentMessage","text":"Helper text"}}}\n'
              printf '{"method":"turn/completed","params":{"threadId":"helper","turn":{"status":"completed"}}}\n'
              sleep 0.5
              printf '{"method":"item/completed","params":{"threadId":"commander","item":{"type":"agentMessage","text":"Commander reply"}}}\n'
              printf '{"method":"turn/completed","params":{"threadId":"commander","turn":{"status":"completed"}}}\n' ;;
          esac
        done
        """#.write(to: script, atomically: true, encoding: .utf8)
        script = try TestProgram.startable(script)
        let launch = MCPServerLaunch(command: "/bin/true", arguments: [], environment: [:])
        let session = AgentSession(kind: .codex, binary: script, cwd: folder,
                                   plan: CommandAgentPlan.commander(launch: launch, model: "", effort: ""))
        let box = Box(), notes = Box()
        session.onReply = { box.add($0) }
        session.onNote = { notes.add($0) }
        try await session.start()
        defer { session.stop() }
        let ended = await session.sendAndAwaitTurn("Go", timeout: 5)
        XCTAssertEqual(ended, .completed)
        XCTAssertEqual(box.texts, ["Commander reply"], "The turn ended on the commander's own completion, with its own text.")
        XCTAssertTrue(notes.texts.contains { $0.contains("無法中斷") }, "A refused interrupt is reported: \(notes.texts)")
        XCTAssertFalse(notes.texts.contains { $0.contains("已中斷") }, "Nothing claims the sub-agent was stopped.")
        let interrupt = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("interrupt.json"))) as? [String: Any]
        XCTAssertEqual(interrupt?["method"] as? String, "turn/interrupt", "The sub-agent's turn was interrupted.")
        XCTAssertEqual(interrupt?["params"] as? [String: String], ["threadId": "helper", "turnId": "helper-turn"])
    }

    /// Messages to Codex come from the caller's thread (a new turn) and the
    /// reader thread (tool replies, sub-agent interrupts). Each must reach
    /// Codex as one whole line, even when Codex reads slowly and the pipe fills.
    /// A fake Codex whose sub-agent starts a turn on every turn/start; how it
    /// answers AI Room's interrupt is `onInterrupt` (shell lines, `$id` set).
    private func subAgentCodex(in folder: URL, onInterrupt: String) throws -> URL {
        var script = folder.appendingPathComponent("codex")
        try """
        #!/bin/sh
        if [ "$1" != app-server ]; then printf '[]\\n'; exit 0; fi
        while IFS= read -r line; do
          case "$line" in
            *'"initialize"'*) printf '{"id":1,"result":{}}\\n' ;;
            *'"thread/start"'*) printf '{"id":2,"result":{"thread":{"id":"commander"}}}\\n' ;;
            *'"turn/interrupt"'*)
              id=$(printf '%s' "$line" | sed -E 's/.*"id":([0-9]+).*/\\1/')
              \(onInterrupt) ;;
            *'"turn/start"'*)
              printf '{"method":"turn/started","params":{"threadId":"helper","turn":{"id":"helper-turn"}}}\\n'
              printf '{"method":"turn/completed","params":{"threadId":"commander","turn":{"id":"own","status":"completed"}}}\\n' ;;
          esac
        done
        """.write(to: script, atomically: true, encoding: .utf8)
        script = try TestProgram.startable(script)
        return script
    }

    /// Returns the notes once those in `expected` have come, in that order, and `settle` has passed for any that should not.
    /// `noted-1` tells the program that the first of them is there.
    /// The warning names the session's own limit, and cannot be there before the limit has passed. A session that
    /// went by the standard 15 seconds gives it later than that, however fast or slow the computer is.
    private func subAgentNotes(onInterrupt: String, stopTimeout: TimeInterval = 15, settle: UInt64 = 500_000_000,
                               expected: String...) async throws -> [String] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-fake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let launch = MCPServerLaunch(command: "/bin/true", arguments: [], environment: [:])
        let session = AgentSession(kind: .codex, binary: try subAgentCodex(in: folder, onInterrupt: onInterrupt), cwd: folder,
                                   plan: CommandAgentPlan.commander(launch: launch, model: "", effort: ""),
                                   subAgentStopTimeout: stopTimeout)
        let notes = Box()
        session.onNote = { notes.add($0) }
        try await session.start()
        defer { session.stop() }
        let asked = ContinuousClock.now
        _ = await session.sendAndAwaitTurn("Go", timeout: 5)
        for (index, note) in expected.enumerated() {
            try await wait(for: "\(note) after \(notes.texts)") { notes.texts.contains { $0.contains(note) } }
            if note == "沒等到" { XCTAssertLessThan(asked.duration(to: .now), .seconds(15), "after the standard limit") }
            try Data().write(to: folder.appendingPathComponent("noted-\(index + 1)"))
        }
        try await Task.sleep(nanoseconds: settle)
        return notes.texts
    }

    func testASubAgentIsReportedStoppedOnlyWhenCodexSaysSo() async throws {
        let notes = try await subAgentNotes(onInterrupt: """
              printf '{"id":%s,"result":{}}\\n' "$id"
              printf '{"method":"turn/completed","params":{"threadId":"helper","turn":{"id":"helper-turn","status":"interrupted"}}}\\n'
        """, expected: "已中斷")
        XCTAssertTrue(notes.contains { $0.contains("已中斷") }, "\(notes)")
        XCTAssertFalse(notes.contains { $0.contains("無法中斷") || $0.contains("沒等到") }, "\(notes)")
    }

    func testASubAgentThatNeverStopsIsReportedAfterTheTimeout() async throws {
        let notes = try await subAgentNotes(onInterrupt: #"printf '{"id":%s,"result":{}}\n' "$id""#,
                                            stopTimeout: 1, settle: 900_000_000, expected: "沒等到")
        XCTAssertTrue(notes.contains(AgentNote.subAgentSilent.text("1")), "Silence is reported: \(notes)")
        XCTAssertFalse(notes.contains { $0.contains("已中斷") }, "\(notes)")
    }

    func testLateSubAgentCompletionUpdatesItsTimeoutWarning() async throws {
        let notes = try await subAgentNotes(onInterrupt: """
              printf '{"id":%s,"result":{}}\\n' "$id"
              while [ ! -e noted-1 ]; do sleep 0.05; done
              printf '{"method":"turn/completed","params":{"threadId":"helper","turn":{"id":"helper-turn","status":"interrupted"}}}\\n'
        """, stopTimeout: 0.2, expected: "沒等到", "已中斷")
        let warning = try XCTUnwrap(notes.firstIndex(of: AgentNote.subAgentSilent.text("0")), "\(notes)")
        let stopped = try XCTUnwrap(notes.firstIndex { $0.contains("已中斷") }, "\(notes)")
        XCTAssertLessThan(warning, stopped)
    }

    func testSubAgentDeadlineWaitsForInterruptToLeaveThePipe() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("airoom-input-delay-\(UUID())")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        var script = folder.appendingPathComponent("codex")
        let resume = folder.appendingPathComponent("resume-reading")
        try Data(String(repeating: "\\", count: 65_500).utf8).write(to: folder.appendingPathComponent("large.txt"))
        try #"""
        #!/usr/bin/python3 -I
        import json, os, sys, time
        if len(sys.argv) < 2 or sys.argv[1] != "app-server":
            print("[]"); sys.exit(0)
        def emit(obj):
            print(json.dumps(obj), flush=True)
        for line in sys.stdin:
            msg = json.loads(line)
            method = msg.get("method")
            if method == "initialize":
                emit({"id": 1, "result": {}})
            elif method == "thread/start":
                emit({"id": 2, "result": {"thread": {"id": "main"}}})
            elif method == "turn/start":
                emit({"id": "worktree", "method": "item/tool/call", "params": {
                    "tool": "read_worktree_file", "threadId": "main", "arguments": {"path": "large.txt"}}})
                emit({"method": "turn/started", "params": {"threadId": "helper", "turn": {"id": "child"}}})
                deadline = time.monotonic() + 6
                while not os.path.exists("resume-reading"):
                    if time.monotonic() >= deadline:
                        sys.exit(3)
                    time.sleep(0.01)
            elif method == "turn/interrupt":
                emit({"id": msg["id"], "result": {}})
                emit({"method": "turn/completed", "params": {
                    "threadId": "helper", "turn": {"id": "child", "status": "interrupted"}}})
                emit({"method": "turn/completed", "params": {
                    "threadId": "main", "turn": {"id": "parent", "status": "completed"}}})
        """#.write(to: script, atomically: true, encoding: .utf8)
        script = try TestProgram.startable(script)
        let launch = MCPServerLaunch(command: "/bin/true", arguments: [], environment: [:])
        let session = AgentSession(kind: .codex, binary: script, cwd: folder,
                                   plan: CommandAgentPlan.commander(launch: launch, model: "", effort: ""),
                                   subAgentStopTimeout: 0.25)
        let notes = Box()
        session.onNote = { notes.add($0) }
        try await session.start()
        defer { session.stop() }
        let parent = Task { await session.sendAndAwaitTurn("Go", timeout: 8) }
        let deadline = ContinuousClock.now + .seconds(3)
        while !notes.texts.contains(where: { $0.contains("正在中斷") }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(notes.texts.contains { $0.contains("正在中斷") })
        try await Task.sleep(for: .milliseconds(550))
        XCTAssertFalse(notes.texts.contains { $0.contains("沒等到") })
        try Data().write(to: resume)
        let completed = await parent.value
        XCTAssertEqual(completed, .completed)
        let ended = ContinuousClock.now + .seconds(2)
        while !notes.texts.contains(where: { $0.contains("已中斷") }), ContinuousClock.now < ended {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(notes.texts.contains { $0.contains("已中斷") }, "\(notes.texts)")
        XCTAssertFalse(notes.texts.contains { $0.contains("沒等到") })
    }

    func testConcurrentMessagesToCodexNeverInterleave() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-fake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var script = folder.appendingPathComponent("codex")
        try #"""
        #!/usr/bin/python3 -I
        import json, sys, time
        if len(sys.argv) < 2 or sys.argv[1] != "app-server":
            print("[]"); sys.exit(0)
        out = sys.stdout
        def emit(obj):
            out.write(json.dumps(obj) + "\n"); out.flush()
        turns = 0
        for line in sys.stdin:
            try:
                msg = json.loads(line)
            except Exception:
                open("bad.log", "a").write(line[:200] + "\n")
                continue
            method = msg.get("method")
            if method == "initialize":
                emit({"id": 1, "result": {}})
            elif method == "thread/start":
                emit({"id": 2, "result": {"thread": {"id": "main"}}})
            elif method == "turn/start":
                turns += 1
                open("turns.log", "a").write("turn\n")
                emit({"method": "turn/completed", "params": {"threadId": "main", "turn": {"status": "completed"}}})
                for n in range(40):
                    emit({"method": "turn/started", "params": {"threadId": "helper", "turn": {"id": "t%d-%d" % (turns, n)}}})
                time.sleep(0.2)  # read slowly, so the pipe fills while both sides write
            elif method == "turn/interrupt":
                emit({"id": msg["id"], "result": {}})
        """#.write(to: script, atomically: true, encoding: .utf8)
        script = try TestProgram.startable(script)
        let launch = MCPServerLaunch(command: "/bin/true", arguments: [], environment: [:])
        let session = AgentSession(kind: .codex, binary: script, cwd: folder,
                                   plan: CommandAgentPlan.commander(launch: launch, model: "", effort: ""))
        try await session.start()
        defer { session.stop() }
        let big = String(repeating: "x", count: 300_000)
        for round in 0..<12 {
            _ = await session.sendAndAwaitTurn("\(round) " + big, timeout: 10)
        }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let bad = folder.appendingPathComponent("bad.log")
        XCTAssertFalse(FileManager.default.fileExists(atPath: bad.path),
                       "Codex got a broken line: \((try? String(contentsOf: bad, encoding: .utf8)) ?? "")")
        let turns = (try? String(contentsOf: folder.appendingPathComponent("turns.log"), encoding: .utf8)) ?? ""
        XCTAssertEqual(turns.split(whereSeparator: \.isNewline).count, 12, "Every turn reached Codex.")
    }

    func testCodexDropsTextFromAnInterruptedTurn() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-fake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var script = folder.appendingPathComponent("codex")
        try #"""
        #!/bin/sh
        if [ "$1" != app-server ]; then printf '[]\n'; exit 0; fi
        n=0
        while IFS= read -r line; do
          case "$line" in
            *'"initialize"'*) printf '{"id":1,"result":{}}\n' ;;
            *'"thread/start"'*) printf '{"id":2,"result":{"thread":{"id":"fixture"}}}\n' ;;
            *'"turn/start"'*)
              n=$((n+1))
              printf '{"method":"item/completed","params":{"item":{"type":"agentMessage","text":"Reply %s"}}}\n' "$n"
              if [ "$n" = 1 ]; then status=interrupted; else status=completed; fi
              printf '{"method":"turn/completed","params":{"turn":{"status":"%s"}}}\n' "$status" ;;
          esac
        done
        """#.write(to: script, atomically: true, encoding: .utf8)
        script = try TestProgram.startable(script)
        let launch = MCPServerLaunch(command: "/bin/true", arguments: [], environment: [:])
        let session = AgentSession(kind: .codex, binary: script, cwd: folder,
                                   plan: LiveAgentPlan.session(body: launch, model: "", effort: ""))
        let box = Box()
        session.onReply = { box.add($0) }
        try await session.start()
        defer { session.stop() }
        let first = await session.sendAndAwaitTurn("First", timeout: 5)
        let second = await session.sendAndAwaitTurn("Second", timeout: 5)
        XCTAssertEqual([first, second], [.completed, .completed])
        XCTAssertEqual(box.texts, ["Reply 2"])
    }
}
