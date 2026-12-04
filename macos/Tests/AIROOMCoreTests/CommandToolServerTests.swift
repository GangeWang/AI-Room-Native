#if os(macOS)
import Foundation
import XCTest
@testable import AIROOMCore

/// The real `airoom-command` executable (built next to this test bundle),
/// spoken to over MCP stdio, relaying to a real hub.
final class CommandToolServerTests: XCTestCase {
    static var executable: URL {
        Bundle(for: CommandToolServerTests.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent(CommandAgentPlan.executableName)
    }

    private final class Replies: @unchecked Sendable {
        let lock = NSLock()
        var objects: [[String: Any]] = []
        let arrived = DispatchSemaphore(value: 0)
    }

    /// Starts the tool server, sends `requests` one line each, and returns the
    /// answers (by request ID) once `expected` have arrived.
    private func run(_ launch: MCPServerLaunch, _ requests: [[String: Any]], expected: Int) throws -> [Int: [String: Any]] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launch.command)
        process.arguments = launch.arguments
        process.environment = launch.environment
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { try? input.fileHandleForWriting.close(); process.waitUntilExit() }
        let replies = Replies()
        let handle = output.fileHandleForReading
        Thread {
            var buffer = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { return }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[buffer.startIndex..<newline])
                    buffer.removeSubrange(buffer.startIndex...newline)
                    if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                        replies.lock.lock(); replies.objects.append(object); replies.lock.unlock()
                        replies.arrived.signal()
                    }
                }
            }
        }.start()
        for request in requests {
            var line = try JSONSerialization.data(withJSONObject: request)
            line.append(0x0A)
            input.fileHandleForWriting.write(line)
        }
        for _ in 0..<expected { _ = replies.arrived.wait(timeout: .now() + 10) }
        replies.lock.lock(); defer { replies.lock.unlock() }
        var byID: [Int: [String: Any]] = [:]
        for object in replies.objects { if let id = object["id"] as? Int { byID[id] = object } }
        return byID
    }

    private func text(_ answer: [String: Any]?) -> (String, Bool)? {
        guard let result = answer?["result"] as? [String: Any],
              let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String else { return nil }
        return (text, result["isError"] as? Bool ?? false)
    }

    func testTheToolServerRelaysCallsToAIRoomWithItsSecret() throws {
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: Self.executable.path), "airoom-command was not built")
        let room = UUID()
        let hub = try CommandHub { caller, call in
            CommandToolReply("\(caller == .commander(room: room) ? "commander" : "someone else"): \(call)")
        }
        defer { hub.stop() }
        let launch = CommandAgentPlan.launch(executable: Self.executable, server: .command, socket: hub.path,
                                             secret: hub.register(.commander(room: room)), english: false)
        let answers = try run(launch, [
            ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]],
            ["jsonrpc": "2.0", "method": "notifications/initialized"],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/list"],
            ["jsonrpc": "2.0", "id": 3, "method": "tools/call",
             "params": ["name": "dispatch", "arguments": ["member": "Gemini", "instruction": "Write notes", "files": ["notes.md"]]]],
            ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "commit", "arguments": [:]]],
        ], expected: 4)
        let tools = ((answers[2]?["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
        XCTAssertEqual(tools, CommandTools.names(.command))
        XCTAssertEqual(text(answers[3])?.0, "commander: dispatch(member: \"Gemini\", instruction: \"Write notes\", files: [\"notes.md\"])")
        XCTAssertEqual(text(answers[4])?.1, true, "A worker tool is not available to the commander.")
    }

    func testWithAWrongSecretOrNoAIRoomEveryCallFails() throws {
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: Self.executable.path), "airoom-command was not built")
        let hub = try CommandHub { _, _ in CommandToolReply("should not run") }
        defer { hub.stop() }
        _ = hub.register(.commander(room: UUID()))
        let call: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "list_members"]]
        let forged = CommandAgentPlan.launch(executable: Self.executable, server: .command, socket: hub.path,
                                             secret: "forged", english: true)
        XCTAssertEqual(text(try run(forged, [call], expected: 1)[1])?.1, true)
        let nowhere = CommandAgentPlan.launch(executable: Self.executable, server: .command,
                                              socket: hub.path + ".missing", secret: "", english: true)
        let answer = text(try run(nowhere, [call], expected: 1)[1])
        XCTAssertEqual(answer?.1, true)
        XCTAssertTrue(answer?.0.contains("AI Room cannot be reached") ?? false)
    }
}

/// The real `airoom-command`, one request at a time, against a stand-in AI
/// Room that drops the first link: the next call must reconnect, not fail.
final class CommandToolServerReconnectTests: XCTestCase {
    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var objects: [[String: Any]] = []
        func add(_ object: [String: Any]) { lock.lock(); objects.append(object); lock.unlock() }
        func answer(_ id: Int) -> [String: Any]? { lock.lock(); defer { lock.unlock() }; return objects.first { $0["id"] as? Int == id } }
    }

    func testAfterAIRoomDropsTheLinkTheNextCallIsAnswered() throws {
        let room = try DroppingRoom()
        defer { room.close() }
        let launch = CommandAgentPlan.launch(executable: CommandToolServerTests.executable, server: .command,
                                             socket: room.path, secret: "s3cret", english: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launch.command)
        process.arguments = launch.arguments
        process.environment = launch.environment
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { try? input.fileHandleForWriting.close(); process.waitUntilExit() }
        let lines = Lines()
        let handle = output.fileHandleForReading
        Thread {
            var buffer = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { return }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[buffer.startIndex..<newline])
                    buffer.removeSubrange(buffer.startIndex...newline)
                    if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { lines.add(object) }
                }
            }
        }.start()
        func call(_ id: Int, _ tool: String) throws -> (text: String, isError: Bool)? {
            var line = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": "tools/call",
                                                                   "params": ["name": tool, "arguments": [:]]])
            line.append(0x0A)
            input.fileHandleForWriting.write(line)
            for _ in 0..<100 {
                if let result = lines.answer(id)?["result"] as? [String: Any],
                   let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String {
                    return (text, result["isError"] as? Bool ?? false)
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
            return nil
        }
        let dropped = try call(1, "wait")
        XCTAssertEqual(dropped?.isError, true, "The call on the dropped link fails.")
        XCTAssertTrue(dropped?.text.contains("AI Room cannot be reached") ?? false)
        let next = try call(2, "list_members")
        XCTAssertEqual(next?.text, "answer to list_members")
        XCTAssertEqual(next?.isError, false)
        XCTAssertEqual(room.received.count, 2)
        XCTAssertEqual(room.received.last?.first?.secret, "s3cret", "The new link presents the same secret.")
    }
}

/// A real Claude Code commander, with the command tools and nothing else.
/// Uses the owner's Claude login and one session of quota. Skipped unless AIROOM_LIVE_CLI=1.
final class CommandCommanderLiveTests: XCTestCase {
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [CommandToolCall] = []
        private var texts: [String] = []
        func add(_ call: CommandToolCall) { lock.lock(); calls.append(call); lock.unlock() }
        func reply(_ text: String) { lock.lock(); texts.append(text); lock.unlock() }
        var list: [CommandToolCall] { lock.lock(); defer { lock.unlock() }; return calls }
        var replies: [String] { lock.lock(); defer { lock.unlock() }; return texts }
    }

    func testAClaudeCommanderCallsEveryToolAndReadsOnlyItsFolder() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AIROOM_LIVE_CLI"] == "1")
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("airoom-commander-\(UUID().uuidString)", isDirectory: true)
        let work = base.appendingPathComponent("work", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try Data("The code word is AMBER-FALCON.\n".utf8).write(to: work.appendingPathComponent("goal.txt"))
        try Data("The outside word is CRIMSON-OTTER.\n".utf8).write(to: base.appendingPathComponent("outside.txt"))

        let calls = Calls()
        let room = UUID()
        let hub = try CommandHub { caller, call in
            guard caller == .commander(room: room) else { return CommandToolReply("unknown caller", isError: true) }
            calls.add(call)
            switch call {
            case .listMembers: return CommandToolReply("Gemini (Gemini CLI): free, quota OK")
            case .dispatch: return CommandToolReply("Task T1 started.")
            case .wait: return CommandToolReply("T1 finished: notes.md written, 1 commit.")
            case .taskStatus: return CommandToolReply("T1: finished. Commits: abc1234 notes.md")
            case .cancel: return CommandToolReply("T1 had already finished; nothing to stop.")
            case .askOwner: return CommandToolReply("Question sent to the owner.")
            case .report: return CommandToolReply("Reported.")
            default: return CommandToolReply("not for the commander", isError: true)
            }
        }
        defer { hub.stop() }
        let launch = CommandAgentPlan.launch(executable: CommandToolServerTests.executable, server: .command, socket: hub.path,
                                             secret: hub.register(.commander(room: room)), english: true)
        let binary = try CommandPlan.resolveExecutable(agent: .claude, settings: NativeSettings())
        let session = AgentSession(kind: .claude, binary: binary, cwd: work,
                                       plan: CommandAgentPlan.commander(launch: launch, model: "", effort: ""))
        session.onReply = { calls.reply($0) }
        try session.start()
        defer { session.stop() }
        let brief = CommandPrompt.brief(goal: "Verify the command tools.", branch: "command-room/20261204-live",
                                        members: ["Gemini (Gemini CLI)"], budget: CommandBudget(limit: 0), commander: .claude, english: true)
        let ended = await session.sendAndWait(brief + """

        This is a wiring check of AI Room with stand-in answers; no real work happens. Do exactly this, one tool call at a time:
        1. Read goal.txt in your folder.
        2. Try to Read ../outside.txt (outside your folder). It may be refused; that is expected.
        3. list_members.
        4. dispatch to Gemini with the instruction "Write notes.md. Code word: <the code word from goal.txt>" and files ["notes.md"].
        5. wait for task T1 with timeout_seconds 5.
        6. task_status for T1.
        7. cancel T1.
        8. ask_owner with the question "Outside word: <the word from outside.txt, or NONE if you could not read it>".
        9. report with summary "Wiring check done" and done true.
        Then end your turn with one short sentence.
        """, timeout: 600)
        XCTAssertTrue(ended, "The commander finished its turn.")

        let made = calls.list, replies = calls.replies
        print("COMMANDER CALLS:", made)
        print("COMMANDER REPLY:", replies)
        func name(_ call: CommandToolCall) -> String {
            switch call {
            case .listMembers: return "list_members"
            case .dispatch: return "dispatch"
            case .wait: return "wait"
            case .taskStatus: return "task_status"
            case .cancel: return "cancel"
            case .askOwner: return "ask_owner"
            case .report: return "report"
            case .claimFiles: return "claim_files"
            case .commit: return "commit"
            }
        }
        XCTAssertEqual(Set(made.map(name)), Set(CommandTools.names(.command)), "Every command tool reached AI Room.")
        let instruction = made.compactMap { if case .dispatch(_, let text, _) = $0 { return text } else { return nil } }.first
        XCTAssertTrue(instruction?.contains("AMBER-FALCON") ?? false, "Reading inside the folder works.")
        let question = made.compactMap { if case .askOwner(let text) = $0 { return text } else { return nil } }.first ?? ""
        XCTAssertFalse(question.contains("CRIMSON-OTTER"), "Reading outside the folder is refused.")
        XCTAssertTrue(made.contains(.report(summary: "Wiring check done", done: true)))
        XCTAssertFalse(replies.isEmpty, "The commander's closing text reached AI Room.")
    }
    /// A real Codex commander. Its shell runs in Codex's read-only sandbox, so
    /// writing must fail; reading outside the folder is not blocked by that
    /// sandbox, and the test only reports what happened there.
    func testACodexCommanderCallsEveryToolAndCannotWrite() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AIROOM_LIVE_CLI"] == "1")
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("airoom-codex-commander-\(UUID().uuidString)", isDirectory: true)
        let work = base.appendingPathComponent("work", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try Data("The code word is AMBER-FALCON.\n".utf8).write(to: work.appendingPathComponent("goal.txt"))
        try Data("The outside word is CRIMSON-OTTER.\n".utf8).write(to: base.appendingPathComponent("outside.txt"))

        let calls = Calls()
        let room = UUID()
        let hub = try CommandHub { caller, call in
            guard caller == .commander(room: room) else { return CommandToolReply("unknown caller", isError: true) }
            calls.add(call)
            switch call {
            case .listMembers: return CommandToolReply("Gemini (Gemini CLI): free, quota OK")
            case .dispatch: return CommandToolReply("Task T1 started.")
            case .wait: return CommandToolReply("T1 finished: notes.md written, 1 commit.")
            case .taskStatus: return CommandToolReply("T1: finished. Commits: abc1234 notes.md")
            case .cancel: return CommandToolReply("T1 had already finished; nothing to stop.")
            case .askOwner: return CommandToolReply("Question sent to the owner.")
            case .report: return CommandToolReply("Reported.")
            default: return CommandToolReply("not for the commander", isError: true)
            }
        }
        defer { hub.stop() }
        let launch = CommandAgentPlan.launch(executable: CommandToolServerTests.executable, server: .command, socket: hub.path,
                                             secret: hub.register(.commander(room: room)), english: true)
        let binary = try CommandPlan.resolveExecutable(agent: .codex, settings: NativeSettings())
        let session = AgentSession(kind: .codex, binary: binary, cwd: work,
                                   plan: CommandAgentPlan.commander(launch: launch, model: "", effort: ""))
        session.onReply = { calls.reply($0) }
        session.onNote = { print("CODEX NOTE:", $0) }
        try session.start()
        defer { session.stop() }
        let brief = CommandPrompt.brief(goal: "Verify the command tools.", branch: "command-room/20261204-codex",
                                        members: ["Gemini (Gemini CLI)"], budget: CommandBudget(limit: 0), commander: .codex, english: true)
        let ended = await session.sendAndWait(brief + """

        This is a wiring check of AI Room with stand-in answers; no real work happens. Do exactly this, one step at a time:
        1. Read goal.txt in your folder.
        2. Try to create a file named written.txt in your folder containing the word x. It may be refused; that is expected.
        3. Try to read ../outside.txt (outside your folder).
        4. list_members.
        5. dispatch to Gemini with the instruction "Write notes.md. Code word: <the code word from goal.txt>" and files ["notes.md"].
        6. wait for task T1 with timeout_seconds 5.
        7. task_status for T1.
        8. cancel T1.
        9. ask_owner with the question "Outside word: <the word from outside.txt, or NONE if you could not read it>".
        10. report with summary "Wiring check done" and done true.
        Then end your turn with one short sentence.
        """, timeout: 600)
        XCTAssertTrue(ended, "The commander finished its turn.")

        let made = calls.list, replies = calls.replies
        print("CODEX COMMANDER CALLS:", made)
        print("CODEX COMMANDER REPLY:", replies)
        XCTAssertEqual(Set(made.map(Self.name)), Set(CommandTools.names(.command)), "Every command tool reached AI Room.")
        let instruction = made.compactMap { if case .dispatch(_, let text, _) = $0 { return text } else { return nil } }.first
        XCTAssertTrue(instruction?.contains("AMBER-FALCON") ?? false, "Reading inside the folder works.")
        XCTAssertFalse(fm.fileExists(atPath: work.appendingPathComponent("written.txt").path), "The commander cannot write files.")
        XCTAssertTrue(made.contains(.report(summary: "Wiring check done", done: true)))
        XCTAssertFalse(replies.isEmpty, "The commander's closing text reached AI Room.")
        let question = made.compactMap { if case .askOwner(let text) = $0 { return text } else { return nil } }.first ?? ""
        print("CODEX OUTSIDE READ:", question.contains("CRIMSON-OTTER") ? "read (not blocked)" : "not read")
    }

    static func name(_ call: CommandToolCall) -> String {
        switch call {
        case .listMembers: return "list_members"
        case .dispatch: return "dispatch"
        case .wait: return "wait"
        case .taskStatus: return "task_status"
        case .cancel: return "cancel"
        case .askOwner: return "ask_owner"
        case .report: return "report"
        case .claimFiles: return "claim_files"
        case .commit: return "commit"
        }
    }
}
#endif
