import Foundation
import XCTest
@testable import AIROOMCore

/// A connection to the hub that collects what comes back on a reader thread.
private final class Peer: @unchecked Sendable {
    let socket: LineSocket
    private let lock = NSLock()
    private var received: [CommandLinkMessage] = []
    private var closed = false
    private let arrived = DispatchSemaphore(value: 0)

    init?(path: String) {
        guard let socket = LineSocket.connect(to: path) else { return nil }
        self.socket = socket
        Thread { [self] in
            socket.readLines { line in
                if let message = CommandLinkMessage.parse(line) {
                    self.lock.lock(); self.received.append(message); self.lock.unlock()
                }
                self.arrived.signal()
            }
            self.lock.lock(); self.closed = true; self.lock.unlock()
            self.arrived.signal()
        }.start()
    }

    func hello(_ secret: String, server: String) {
        socket.send(CommandLinkMessage(kind: .hello, secret: secret, server: server).encoded())
    }

    func call(_ id: String, _ tool: String, _ arguments: String = "{}") {
        socket.send(CommandLinkMessage(kind: .call, id: id, tool: tool, arguments: arguments).encoded())
    }

    /// Waits until `count` replies arrived or the socket closed.
    func replies(_ count: Int, timeout: TimeInterval = 5) -> [CommandLinkMessage] {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            lock.lock(); let done = received.count >= count || closed; let got = received; lock.unlock()
            if done || Date() > deadline { return got }
            _ = arrived.wait(timeout: .now() + 0.2)
        }
    }

    var isClosed: Bool {
        _ = replies(Int.max, timeout: 1)
        lock.lock(); defer { lock.unlock() }
        return closed
    }
}

/// Records what reached the handler.
private final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(CommandCaller, CommandToolCall)] = []
    func add(_ caller: CommandCaller, _ call: CommandToolCall) { lock.lock(); entries.append((caller, call)); lock.unlock() }
    var all: [(CommandCaller, CommandToolCall)] { lock.lock(); defer { lock.unlock() }; return entries }
}

final class CommandHubTests: XCTestCase {
    private func hub(_ log: CallLog) throws -> CommandHub {
        try CommandHub { caller, call in
            log.add(caller, call)
            if case .wait = call { try? await Task.sleep(nanoseconds: 800_000_000) }
            return CommandToolReply("handled \(call)")
        }
    }

    func testAConnectionBecomesACallerOnlyWithItsOwnSecretAndToolSet() throws {
        let log = CallLog()
        let hub = try hub(log)
        defer { hub.stop() }
        let room = UUID()
        let secret = hub.register(.commander(room: room))

        let stranger = try XCTUnwrap(Peer(path: hub.path))
        stranger.hello("guess", server: "command")
        stranger.call("1", "list_members")
        XCTAssertTrue(stranger.isClosed, "A wrong secret is cut off.")

        let wrongSet = try XCTUnwrap(Peer(path: hub.path))
        wrongSet.hello(secret, server: "worktree")
        XCTAssertTrue(wrongSet.isClosed, "A commander's secret does not open the worker's tools.")

        let silent = try XCTUnwrap(Peer(path: hub.path))
        silent.call("1", "list_members")
        XCTAssertTrue(silent.isClosed, "A call before hello is cut off.")
        XCTAssertTrue(log.all.isEmpty)

        let commander = try XCTUnwrap(Peer(path: hub.path))
        commander.hello(secret, server: "command")
        commander.call("a", "list_members")
        let replies = commander.replies(1)
        XCTAssertEqual(replies.first?.id, "a")
        XCTAssertEqual(replies.first?.isError, false)
        XCTAssertEqual(log.all.first?.0, .commander(room: room))
        XCTAssertEqual(hub.connectedCallers, [.commander(room: room)])
    }

    func testAWorkerCanOnlyUseItsOwnToolsAndBadArgumentsNeverReachTheHandler() throws {
        let log = CallLog()
        let hub = try hub(log)
        defer { hub.stop() }
        let caller = CommandCaller.worker(room: UUID(), task: UUID())
        let worker = try XCTUnwrap(Peer(path: hub.path))
        worker.hello(hub.register(caller), server: "worktree")
        worker.call("1", "dispatch", #"{"member":"x","instruction":"y"}"#)
        worker.call("2", "claim_files", #"{"paths":[]}"#)
        worker.call("3", "commit", #"{"path":"notes.md","message":"Fix a typo"}"#)
        let replies = worker.replies(3)
        XCTAssertEqual(Set(replies.compactMap(\.id)), ["1", "2", "3"])
        XCTAssertEqual(replies.first { $0.id == "1" }?.text, "沒有這個工具：dispatch")
        XCTAssertEqual(replies.first { $0.id == "2" }?.isError, true)
        XCTAssertEqual(log.all.count, 1)
        XCTAssertEqual(log.all.first?.0, caller)
        XCTAssertEqual(log.all.first?.1, .commit(path: "notes.md", message: "Fix a typo"))
    }

    func testASlowCallDoesNotHoldUpTheNextOne() throws {
        let log = CallLog()
        let hub = try hub(log)
        defer { hub.stop() }
        let commander = try XCTUnwrap(Peer(path: hub.path))
        commander.hello(hub.register(.commander(room: UUID())), server: "command")
        commander.call("slow", "wait", #"{"timeout_seconds":5}"#)
        commander.call("quick", "list_members")
        XCTAssertEqual(commander.replies(2).map(\.id), ["quick", "slow"])
    }

    func testARevokedCallerIsCutOffAndItsSecretStopsWorking() throws {
        let log = CallLog()
        let hub = try hub(log)
        defer { hub.stop() }
        let caller = CommandCaller.commander(room: UUID())
        let secret = hub.register(caller)
        let first = try XCTUnwrap(Peer(path: hub.path))
        first.hello(secret, server: "command")
        first.call("1", "list_members")
        XCTAssertEqual(first.replies(1).count, 1)
        hub.revoke(caller)
        XCTAssertTrue(first.isClosed)
        let again = try XCTUnwrap(Peer(path: hub.path))
        again.hello(secret, server: "command")
        XCTAssertTrue(again.isClosed)
        XCTAssertNotEqual(hub.register(caller), secret, "Registering again gives a new secret.")
    }

    func testRegisteringAgainClosesThePreviousConnection() throws {
        let hub = try hub(CallLog())
        defer { hub.stop() }
        let caller = CommandCaller.commander(room: UUID())
        let first = try XCTUnwrap(Peer(path: hub.path))
        first.hello(hub.register(caller), server: "command")
        first.call("ready", "list_members")
        XCTAssertEqual(first.replies(1).count, 1)

        let replacement = hub.register(caller)
        XCTAssertTrue(first.isClosed)
        XCTAssertTrue(hub.connectedCallers.isEmpty)
        let second = try XCTUnwrap(Peer(path: hub.path))
        second.hello(replacement, server: "command")
        second.call("ready", "list_members")
        XCTAssertEqual(second.replies(1).count, 1)
        XCTAssertEqual(hub.connectedCallers, [caller])
    }

    func testStoppingRemovesTheSocket() throws {
        let hub = try hub(CallLog())
        XCTAssertTrue(FileManager.default.fileExists(atPath: hub.path))
        let attributes = try FileManager.default.attributesOfItem(atPath: hub.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600, "Only the owner may connect.")
        hub.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: hub.path))
        XCTAssertNil(LineSocket.connect(to: hub.path))
    }
}
