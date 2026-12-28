#if os(Windows)
@testable import AIROOMCore
import AIROOMCommandWire
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// The real `airoom-command.exe`, started the way a commander's CLI starts it, against the pipe of a
/// room on made-up data. The Mac's program has the same tests in CommandToolServerTests.
@MainActor
final class CommandCompanionTests: XCTestCase {
    private var bench: CommandBench!
    private var programs: [Companion] = []

    override func tearDown() async throws {
        programs.forEach { $0.end() }
        bench?.close()
        (programs, bench) = ([], nil)
    }

    private func start(_ launch: MCPServerLaunch) throws -> Companion {
        let program = try Companion(launch)
        programs.append(program)
        return program
    }

    func testTheCoreFindsItBesideTheRunningProgram() throws {
        let tool = try XCTUnwrap(CommandRoomHub.bundledTool())
        XCTAssertEqual(tool.lastPathComponent, "airoom-command.exe")
        XCTAssertTrue(FileManager.default.fileExists(atPath: tool.deletingLastPathComponent().appendingPathComponent("airoom-host.exe").path))
    }

    func testACommanderReachesItsRoomThroughIt() async throws {
        bench = try await CommandBench(tool: CommandRoomHub.bundledTool)
        try await bench.makeProject()
        let id = try await bench.startRoom()
        let launch = try bench.commanders[0].toolServer()
        XCTAssertFalse(launch.arguments.contains { $0.contains(launch.environment.values.first ?? "-") }, "the secret is not in the process list")
        let program = try start(launch)

        try program.send(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]])
        try program.send(["jsonrpc": "2.0", "method": "notifications/initialized"])
        try program.send(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        try await bench.wait("tools") { program.result(2) != nil }
        XCTAssertEqual((program.result(1)?["serverInfo"] as? [String: Any])?["name"] as? String, "airoom-command")
        XCTAssertEqual((program.result(2)?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, CommandTools.names(.command))

        try program.call(3, "list_members")
        try await bench.wait("members") { program.text(3) != nil }
        XCTAssertTrue(program.text(3)?.contains("Codex") == true, program.text(3) ?? "")
        try program.call(4, "report", ["summary": "都清好了「✓」", "done": true])
        try await bench.wait("report") { program.text(4) != nil }
        try await bench.wait("words in the room") { bench.list("log").contains { $0["body"] as? String == "都清好了「✓」" } }
        try await bench.wait("card") { bench.list("approvals").first?["kind"] as? String == "handBack" }
        try program.call(5, "commit", ["path": "a", "message": "b"])
        try await bench.wait("refusal") { program.text(5) != nil }
        XCTAssertTrue(program.isError(5), "a worker's tool is not the commander's")

        // The room closes the pipe; the program stays and says so instead of hanging.
        try await bench.call("commandRooms.stop", ["room": id.uuidString])
        try program.call(6, "list_members")
        try await bench.wait("unreachable") { program.text(6) != nil }
        XCTAssertTrue(program.isError(6))
        program.closeInput()
        try await bench.wait("end") { !program.isRunning }
        XCTAssertEqual(program.exitCode, 0)
    }

    func testAForgedSecretAndAMissingRoomAreErrorsNotSilence() async throws {
        bench = try await CommandBench(tool: CommandRoomHub.bundledTool)
        try await bench.makeProject()
        _ = try await bench.startRoom()
        let real = try bench.commanders[0].toolServer()
        let forged = try start(MCPServerLaunch(command: real.command, arguments: real.arguments, environment: [CommandLinkMessage.secretVariable: "forged"]))
        try forged.call(1, "list_members")
        try await bench.wait("refused") { forged.text(1) != nil }
        XCTAssertTrue(forged.isError(1))
        let nowhere = try start(MCPServerLaunch(command: real.command, arguments: ["--server", "command", "--socket", bench.root.path + "/none.sock", "--english"], environment: [:]))
        try nowhere.call(1, "list_members")
        try await bench.wait("unreachable") { nowhere.text(1) != nil }
        XCTAssertTrue(nowhere.isError(1))
        XCTAssertTrue(nowhere.text(1)?.contains("AI Room cannot be reached") == true)
        let misused = try start(MCPServerLaunch(command: real.command, arguments: ["--server", "nothing"], environment: [:]))
        try await bench.wait("usage") { !misused.isRunning }
        XCTAssertEqual(misused.exitCode, 64)
    }
}

/// A started tool server and what it has answered so far.
private final class Companion: @unchecked Sendable {
    private let process = Process(), input = Pipe(), output = Pipe(), lock = NSLock()
    private var answers: [Int: [String: Any]] = [:]

    init(_ launch: MCPServerLaunch) throws {
        process.executableURL = URL(fileURLWithPath: launch.command)
        process.arguments = launch.arguments
        // A CLI hands its own environment on; the Swift libraries of a test build are found through it.
        process.environment = ProcessInfo.processInfo.environment.merging(launch.environment) { _, new in new }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let handle = output.fileHandleForReading
        Thread { [weak self] in
            var buffer = Data()
            while case let chunk = handle.availableData, !chunk.isEmpty {
                buffer.append(chunk)
                while let end = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[buffer.startIndex..<end])
                    buffer.removeSubrange(buffer.startIndex...end)
                    guard let answer = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let id = answer["id"] as? Int else { continue }
                    self?.lock.withLock { self?.answers[id] = answer }
                }
            }
        }.start()
    }

    var isRunning: Bool { process.isRunning }
    var exitCode: Int32 { process.terminationStatus }
    func send(_ message: [String: Any]) throws {
        var line = try JSONSerialization.data(withJSONObject: message)
        line.append(0x0A)
        try input.fileHandleForWriting.write(contentsOf: line)
    }
    func call(_ id: Int, _ tool: String, _ arguments: [String: Any] = [:]) throws {
        try send(["jsonrpc": "2.0", "id": id, "method": "tools/call", "params": ["name": tool, "arguments": arguments]])
    }
    func result(_ id: Int) -> [String: Any]? { lock.withLock { answers[id]?["result"] as? [String: Any] } }
    func text(_ id: Int) -> String? { (result(id)?["content"] as? [[String: Any]])?.first?["text"] as? String }
    func isError(_ id: Int) -> Bool { result(id)?["isError"] as? Bool ?? false }
    func closeInput() { try? input.fileHandleForWriting.close() }
    func end() {
        closeInput()
        if process.isRunning { process.terminate() }
    }
}
#endif
