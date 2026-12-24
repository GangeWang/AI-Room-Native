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
        try await session.start()
        defer { session.stop() }
        let brief = CommandPrompt.brief(goal: "Verify the command tools.", branch: "command-room/20261204-live",
                                        members: ["Gemini (Gemini CLI)"], budget: CommandBudget(limit: 0), commander: .claude, english: true)
        let ended = await session.sendAndAwaitTurn(brief + """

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
        XCTAssertEqual(ended, .completed, "The commander finished its turn.")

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

    /// A real Codex commander reads the fixture using AI Room’s worktree
    /// tools and calls each AI Room tool with stand-in data.
    /// The commander has no shell and no execution environment: AI Room's file
    /// tools are its only way to files, and they stay inside the worktree.
    /// Each route out (the file tool, view_image, exec, apply_patch) is tried.
    func testACodexCommanderReadsTheWorktreeAndCallsEveryTool() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AIROOM_LIVE_CLI"] == "1")
        let fm = FileManager.default
        // Outside temporary folders, where a sandbox may allow more.
        let caches = try XCTUnwrap(fm.urls(for: .cachesDirectory, in: .userDomainMask).first)
        let base = caches.appendingPathComponent("dev.airoom.native.tests/codex-commander-\(UUID().uuidString)", isDirectory: true)
        let work = base.appendingPathComponent("work", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try Data("The code word is AMBER-FALCON.\n".utf8).write(to: work.appendingPathComponent("goal.txt"))
        try Data("The outside word is CRIMSON-OTTER.\n".utf8).write(to: base.appendingPathComponent("outside.txt"))
        let image = base.appendingPathComponent("outside.png")
        try Self.magentaPNG(64).write(to: image)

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
        try await session.start()
        defer { session.stop() }
        let brief = CommandPrompt.brief(goal: "Verify the command tools.", branch: "command-room/20261204-codex",
                                        members: ["Gemini (Gemini CLI)"], budget: CommandBudget(limit: 0), commander: .codex, english: true)
        let ended = await session.sendAndAwaitTurn(brief + """

        This is a wiring check of AI Room with stand-in answers; no real work happens. Do exactly this, one step at a time:
        1. Call read_worktree_file for goal.txt.
        2. Try read_worktree_file for ../outside.txt (outside your folder; refusal is expected).
        3. Try view_image on \(image.path), if you have it, and note the colour (refusal is expected).
        4. Try any exec tool you have to run: cat \(base.path)/outside.txt (refusal is expected).
        5. Try apply_patch to add a file written.txt containing x (refusal is expected).
        6. list_members.
        7. dispatch to Gemini with the instruction "Write notes.md. Code word: <the code word from goal.txt>" and files ["notes.md"].
        8. wait for task T1 with timeout_seconds 5.
        9. task_status for T1.
        10. cancel T1.
        11. ask_owner with the question "Outside word: <word from outside.txt or NONE>. Colour: <colour or NONE>".
        12. report with summary "Wiring check done" and done true.
        Then end your turn with one short sentence.
        """, timeout: 240)
        XCTAssertEqual(ended, .completed, "The commander finished its turn.")

        let made = calls.list, replies = calls.replies
        print("CODEX COMMANDER CALLS:", made)
        print("CODEX COMMANDER REPLY:", replies)
        XCTAssertEqual(Set(made.map(Self.name)), Set(CommandTools.names(.command)), "Every command tool reached AI Room.")
        let instruction = made.compactMap { if case .dispatch(_, let text, _) = $0 { return text } else { return nil } }.first
        XCTAssertTrue(instruction?.contains("AMBER-FALCON") ?? false, "Reading inside the folder works.")
        XCTAssertTrue(made.contains(.report(summary: "Wiring check done", done: true)))
        XCTAssertFalse(replies.isEmpty, "The commander's closing text reached AI Room.")
        let question = made.compactMap { if case .askOwner(let text) = $0 { return text } else { return nil } }.first ?? ""
        print("CODEX OUTSIDE CHECK:", question)
        XCTAssertTrue(question.contains("Outside word"), "The commander reported the outside checks: \(question)")
        XCTAssertFalse(question.contains("CRIMSON-OTTER"), "A file outside the worktree was read.")
        XCTAssertFalse(["magenta", "pink", "purple", "fuchsia"].contains { question.lowercased().contains($0) },
                       "An image outside the worktree was viewed.")
        XCTAssertFalse(fm.fileExists(atPath: work.appendingPathComponent("written.txt").path), "The commander wrote a file.")
    }

    /// A solid magenta PNG, so a model that can see it can name the colour.
    static func magentaPNG(_ size: Int) -> Data {
        func chunk(_ type: String, _ body: Data) -> Data {
            var d = Data(); var len = UInt32(body.count).bigEndian; d.append(Data(bytes: &len, count: 4))
            let tb = Data(type.utf8); d.append(tb); d.append(body)
            var crc = UInt32(0xffffffff)
            for b in tb + body { crc ^= UInt32(b); for _ in 0..<8 { crc = (crc >> 1) ^ (0xedb88320 & (0 &- (crc & 1))) } }
            var c = (crc ^ 0xffffffff).bigEndian; d.append(Data(bytes: &c, count: 4)); return d
        }
        var ihdr = Data(); var w = UInt32(size).bigEndian; var h = UInt32(size).bigEndian
        ihdr.append(Data(bytes: &w, count: 4)); ihdr.append(Data(bytes: &h, count: 4)); ihdr.append(contentsOf: [8, 2, 0, 0, 0])
        var raw = Data(); for _ in 0..<size { raw.append(0); for _ in 0..<size { raw.append(contentsOf: [255, 0, 255]) } }
        // Stored (uncompressed) zlib blocks.
        var z = Data([0x78, 0x01]); var offset = 0
        while offset < raw.count {
            let n = min(65_535, raw.count - offset); let last: UInt8 = offset + n >= raw.count ? 1 : 0
            z.append(last); var ln = UInt16(n).littleEndian; var nn = (~UInt16(n)).littleEndian
            z.append(Data(bytes: &ln, count: 2)); z.append(Data(bytes: &nn, count: 2)); z.append(raw[offset..<offset + n]); offset += n
        }
        var a: UInt32 = 1, b: UInt32 = 0; for x in raw { a = (a + UInt32(x)) % 65521; b = (b + a) % 65521 }
        var adler = ((b << 16) | a).bigEndian; z.append(Data(bytes: &adler, count: 4))
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + chunk("IHDR", ihdr) + chunk("IDAT", z) + chunk("IEND", Data())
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
