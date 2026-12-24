import Foundation
#if os(Windows)
import AIROOMTransport
#endif
import XCTest
@testable import AIROOMCore

/// A connection to the hub that collects what comes back on a reader thread.
private final class Peer: @unchecked Sendable {
    let socket: LineSocket
    private let lock = NSLock()
    private var received: [CommandLinkMessage] = []
    private var closed = false
    private let arrived = DispatchSemaphore(value: 0)

    convenience init?(path: String) {
        guard let socket = LineSocket.connect(to: path) else { return nil }
        self.init(socket: socket)
    }

    init(socket: LineSocket) {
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

/// A listener that hands the hub one end of a socket pair whenever the test
/// asks, so a connection can arrive at any moment the test chooses.
private final class HandOverListener: LineSocketListening, @unchecked Sendable {
    let path = "/airoom-fixture/command.sock"
    private let lock = NSLock()
    private var handler: (@Sendable (LineSocket) -> Void)?
    private var isClosed = false

    func acceptLoop(_ handle: @escaping @Sendable (LineSocket) -> Void) { lock.lock(); handler = handle; lock.unlock() }
    func close() { lock.lock(); isClosed = true; lock.unlock() }
    var closed: Bool { lock.lock(); defer { lock.unlock() }; return isClosed }

    /// Hands one end to the hub as if it had just been accepted; returns the other.
    func connect() throws -> LineSocket {
        #if os(Windows)
        let left = Inbox(), right = Inbox()
        let server = LineSocket(connection: LocalEnd(input: left, output: right))
        let client = LineSocket(connection: LocalEnd(input: right, output: left))
        #else
        var ends: [Int32] = [-1, -1]
        #if canImport(Glibc)
        let stream = Int32(SOCK_STREAM.rawValue)
        #else
        let stream = SOCK_STREAM
        #endif
        guard socketpair(AF_UNIX, stream, 0, &ends) == 0 else { throw LineSocketError.cannotListen(path) }
        let server = LineSocket(fd: ends[0]), client = LineSocket(fd: ends[1])
        #endif
        lock.lock(); let handler = handler; lock.unlock()
        handler?(server)
        return client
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
        let handler: CommandHub.Handler = { caller, call in
            log.add(caller, call)
            if case .wait = call { try? await Task.sleep(nanoseconds: 800_000_000) }
            return CommandToolReply("handled \(call)")
        }
        #if os(Windows)
        return try CommandHub(makeListener: { _ in listener }, handler: handler)
        #else
        return try CommandHub(handler: handler)
        #endif
    }

    #if os(Windows)
    private let listener = HandOverListener()
    #endif

    private func peer(_ hub: CommandHub) throws -> Peer {
        #if os(Windows)
        return Peer(socket: try listener.connect())
        #else
        return try XCTUnwrap(Peer(path: hub.path))
        #endif
    }

    func testAConnectionBecomesACallerOnlyWithItsOwnSecretAndToolSet() throws {
        let log = CallLog()
        let hub = try hub(log)
        defer { hub.stop() }
        let room = UUID()
        let secret = hub.register(.commander(room: room))

        let stranger = try peer(hub)
        stranger.hello("guess", server: "command")
        stranger.call("1", "list_members")
        XCTAssertTrue(stranger.isClosed, "A wrong secret is cut off.")

        let wrongSet = try peer(hub)
        wrongSet.hello(secret, server: "worktree")
        XCTAssertTrue(wrongSet.isClosed, "A commander's secret does not open the worker's tools.")

        let silent = try peer(hub)
        silent.call("1", "list_members")
        XCTAssertTrue(silent.isClosed, "A call before hello is cut off.")
        XCTAssertTrue(log.all.isEmpty)

        let commander = try peer(hub)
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
        let worker = try peer(hub)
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
        let commander = try peer(hub)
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
        let first = try peer(hub)
        first.hello(secret, server: "command")
        first.call("1", "list_members")
        XCTAssertEqual(first.replies(1).count, 1)
        hub.revoke(caller)
        XCTAssertTrue(first.isClosed)
        let again = try peer(hub)
        again.hello(secret, server: "command")
        XCTAssertTrue(again.isClosed)
        XCTAssertNotEqual(hub.register(caller), secret, "Registering again gives a new secret.")
    }

    func testRegisteringAgainClosesThePreviousConnection() throws {
        let hub = try hub(CallLog())
        defer { hub.stop() }
        let caller = CommandCaller.commander(room: UUID())
        let first = try peer(hub)
        first.hello(hub.register(caller), server: "command")
        first.call("ready", "list_members")
        XCTAssertEqual(first.replies(1).count, 1)

        let replacement = hub.register(caller)
        XCTAssertTrue(first.isClosed)
        XCTAssertTrue(hub.connectedCallers.isEmpty)
        let second = try peer(hub)
        second.hello(replacement, server: "command")
        second.call("ready", "list_members")
        XCTAssertEqual(second.replies(1).count, 1)
        XCTAssertEqual(hub.connectedCallers, [caller])
    }

    func testStoppingRemovesTheSocket() throws {
        let hub = try hub(CallLog())
        #if os(Windows)
        XCTAssertFalse(listener.closed)
        hub.stop()
        XCTAssertTrue(listener.closed)
        XCTAssertThrowsError(try CommandHub { _, _ in CommandToolReply("unused") }) { error in
            guard case LineSocketError.cannotListen = error else { return XCTFail("\(error)") }
        }
        #else
        XCTAssertTrue(FileManager.default.fileExists(atPath: hub.path))
        let attributes = try FileManager.default.attributesOfItem(atPath: hub.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600, "Only the owner may connect.")
        hub.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: hub.path))
        #endif
        XCTAssertNil(LineSocket.connect(to: hub.path))
    }

    func testAConnectionArrivingAsTheHubStopsIsClosedAndNeverServed() throws {
        let listener = HandOverListener()
        let log = CallLog()
        let hub = try CommandHub(makeListener: { _ in listener }) { caller, call in
            log.add(caller, call)
            return CommandToolReply("handled")
        }
        XCTAssertEqual(hub.path, listener.path)
        let secret = hub.register(.commander(room: UUID()))
        let before = Peer(socket: try listener.connect())
        before.hello(secret, server: "command")
        before.call("1", "list_members")
        XCTAssertEqual(before.replies(1).map(\.text), ["handled"])

        hub.stop()
        XCTAssertTrue(listener.closed)
        XCTAssertTrue(before.isClosed)
        let late = Peer(socket: try listener.connect())
        XCTAssertTrue(late.isClosed, "A connection handed over after stop is closed at once, not left waiting.")
        XCTAssertEqual(log.all.count, 1)
    }
}

#if os(Windows)
/// Exercise the real hub without assuming the host has a Unix listener.
private final class Inbox: @unchecked Sendable {
    private let condition = NSCondition()
    private var queue: [Data] = []
    private var closed = false

    func send(_ data: Data) -> Bool {
        condition.lock(); defer { condition.unlock() }
        guard !closed else { return false }
        queue.append(data)
        condition.signal()
        return true
    }

    func next() -> Data? {
        condition.lock(); defer { condition.unlock() }
        while queue.isEmpty && !closed { condition.wait() }
        return queue.isEmpty ? nil : queue.removeFirst()
    }

    func close() {
        condition.lock(); defer { condition.unlock() }
        closed = true
        condition.broadcast()
    }
}

private final class LocalEnd: LineConnection {
    private let input: Inbox, output: Inbox
    init(input: Inbox, output: Inbox) { self.input = input; self.output = output }
    func send(_ line: Data) -> Bool { output.send(line) }
    func readLines(limit: Int, _ handle: (Data) -> Void) {
        while let data = input.next(), data.count <= limit { handle(data) }
    }
    func close() { input.close(); output.close() }
}
#endif
