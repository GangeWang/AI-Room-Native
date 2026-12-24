import Foundation
import XCTest
import AIROOMProcesses
import AIROOMGit
import AIROOMTransport
import AIROOMCommandWire

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    func hit() { lock.withLock { calls += 1 } }
    var count: Int { lock.withLock { calls } }
}

private final class MemoryChannel: LineConnection, @unchecked Sendable {
    let sends = Counter(), closes = Counter()
    func send(_ line: Data) -> Bool { sends.hit(); return false }
    func readLines(limit: Int, _ handle: (Data) -> Void) { handle(Data([UInt8(limit)])) }
    func close() { closes.hit() }
}

private struct ScriptedGit: GitRunning {
    let calls = Counter()
    func run(_ arguments: [String], in directory: URL, input: Data?, environment: [String: String]) throws -> GitResult {
        calls.hit()
        guard environment.isEmpty && arguments == ["status"] else { throw GitRunError.timedOut(arguments) }
        return GitResult(status: 7, stdout: input ?? Data(), stderr: "fixture")
    }
}

final class ExecutionAdapterTests: XCTestCase {
    private var directory: URL { FileManager.default.temporaryDirectory }

    private func git() throws -> URL {
        #if os(Windows)
        let environment = ProcessInfo.processInfo.environment
        let path = environment["AIROOM_TEST_GIT"] ?? (environment["ProgramFiles"] ?? "C:/Program Files") + "/Git/cmd/git.exe"
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "Set AIROOM_TEST_GIT to the installed git.exe")
        return URL(fileURLWithPath: path)
        #else
        return URL(fileURLWithPath: "/usr/bin/git")
        #endif
    }

    func testNativeChildReceivesStdinOnceAndReturnsKnownBlob() throws {
        let command = PromptProcess(executable: try git(), arguments: ["hash-object", "--stdin"],
                                    directory: directory, environment: ProcessInfo.processInfo.environment,
                                    input: Data("hello\n".utf8))
        let delivered = Counter(), detached = Counter(), launches = Counter()
        var output = Data(), eof = 0
        ChildProcess.ignoreBrokenPipe()
        let result = try command.run(launch: { launches.hit(); try $0.run() }, detach: detached.hit,
                                     shouldWrite: { true }, delivered: { delivered.hit() }) {
            if $0.isEmpty { eof += 1 }
            output.append($0)
        }
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
                       "ce013625030ba8dba906f756967f9e9ca394464a")
        XCTAssertEqual([launches.count, delivered.count, detached.count, eof], [1, 1, 1, 1])
    }

    func testSuppressedInputIsNeverReportedDelivered() throws {
        let command = PromptProcess(executable: try git(), arguments: ["hash-object", "--stdin"],
                                    directory: directory, environment: ProcessInfo.processInfo.environment, input: Data([99]))
        var output = Data()
        let result = try command.run(launch: { try $0.run() }, detach: {}, shouldWrite: { false },
                                     delivered: { XCTFail("cancelled prompt") }) { output.append($0) }
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
                       "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391")
    }

    func testRemovedWorkspaceNeverDeliversOrDetaches() throws {
        let missing = directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: missing, withIntermediateDirectories: false)
        try FileManager.default.removeItem(at: missing)
        let command = PromptProcess(executable: try git(), arguments: ["--version"], directory: missing,
                                    environment: ProcessInfo.processInfo.environment, input: Data([1]))
        XCTAssertThrowsError(try command.run(launch: { try $0.run() }, detach: { XCTFail("not attached") },
                                            shouldWrite: { true }, delivered: { XCTFail("not launched") },
                                            receive: { _ in XCTFail("no child") }))
    }

    func testToolFailureKeepsStatusAndStderr() throws {
        let command = PromptProcess(executable: try git(), arguments: ["--airoom-invalid-option"], directory: directory,
                                    environment: ProcessInfo.processInfo.environment, input: Data())
        let result = try command.run(launch: { try $0.run() }, detach: {}, shouldWrite: { false },
                                     delivered: { XCTFail("no input") }, receive: { _ in })
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(String(decoding: result.errors, as: UTF8.self).contains("airoom-invalid-option"))
    }

    func testGitContractForwardsInputAndPreservesTimeout() throws {
        let fake = ScriptedGit()
        let service: any GitRunning = fake
        let result = try service.run(["status"], in: directory, input: Data([0, 255]))
        XCTAssertFalse(result.succeeded)
        XCTAssertEqual(result.stdout, Data([0, 255]))
        XCTAssertEqual(result.stderr, "fixture")
        XCTAssertThrowsError(try service.run(["push"], in: directory, input: nil)) {
            XCTAssertEqual($0 as? GitRunError, .timedOut(["push"]))
        }
        XCTAssertEqual(fake.calls.count, 2)
    }

    func testInjectedChannelReturnsFailureWithoutReplaying() {
        let connection = MemoryChannel()
        let socket = LineSocket(connection: connection)
        XCTAssertFalse(socket.send(Data([1])))
        var values: [Data] = []
        socket.readLines(limit: 12) { values.append($0) }
        socket.close()
        XCTAssertEqual(values, [Data([12])])
        XCTAssertEqual(connection.sends.count, 1)
        XCTAssertEqual(connection.closes.count, 1)
    }

    func testCommandBridgeRejectsUnknownMethodAndForwardsOneCall() {
        let forwards = Counter(), outputs = Counter()
        let bridge = CommandMCPBridge(server: .command, english: true, send: { message in
            XCTAssertEqual(message.tool, "list_members")
            forwards.hit()
            return false
        }, output: { _ in outputs.hit() })
        bridge.handle(["id": 1, "method": "unknown"])
        XCTAssertEqual(forwards.count, 0)
        bridge.handle(["id": 2, "method": "tools/call", "params": ["name": "list_members"]])
        XCTAssertEqual(forwards.count, 1)
        XCTAssertEqual(outputs.count, 2)
    }

    #if !os(Windows)
    func testGitAdapterAndNativeSocketRoundTrip() throws {
        let result = try GitProcessRunner(executable: git(), timeout: 10)
            .run(["hash-object", "--stdin"], in: directory, input: Data("hello\n".utf8))
        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.output.trimmingCharacters(in: .whitespacesAndNewlines),
                       "ce013625030ba8dba906f756967f9e9ca394464a")
        let path = directory.appendingPathComponent("qa-\(UUID().uuidString.prefix(8)).sock").path
        let server = try LocalListener.open(path)
        defer { server.close() }
        let done = expectation(description: "one reply")
        server.acceptLoop { socket in
            socket.readLines { data in
                XCTAssertTrue(socket.send(data))
                socket.close()
            }
        }
        let client = try XCTUnwrap(LineSocket.connect(to: path))
        defer { client.close() }
        XCTAssertTrue(client.send(Data([65, 66])))
        DispatchQueue.global().async {
            client.readLines { data in
                XCTAssertEqual(data, Data([65, 66]))
                done.fulfill()
            }
        }
        wait(for: [done], timeout: 4)
    }
    #else
    func testGitAdapterRoundTrip() throws {
        let result = try GitProcessRunner(executable: git(), timeout: 10)
            .run(["hash-object", "--stdin"], in: directory, input: Data("hello\n".utf8))
        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.output.trimmingCharacters(in: .whitespacesAndNewlines),
                       "ce013625030ba8dba906f756967f9e9ca394464a")
    }

    func testMissingUnixAdaptersFailBeforeLaunchingOrConnecting() {
        let missing = directory.appendingPathComponent("no-such-git-\(UUID().uuidString).exe")
        XCTAssertThrowsError(try GitProcessRunner(executable: missing).run(["status"], in: directory, input: nil))
        XCTAssertThrowsError(try LocalListener.open("missing"))
        XCTAssertNil(LineSocket.connect(to: "missing"))
    }
    #endif
}
