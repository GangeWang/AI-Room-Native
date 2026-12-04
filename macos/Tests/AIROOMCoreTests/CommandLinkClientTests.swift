#if os(macOS)
import Foundation
import XCTest
@testable import AIROOMCore

/// A stand-in for AI Room's end of the link: a real listening socket that
/// drops its first connection once a call arrives, and answers calls on later ones.
final class DroppingRoom: @unchecked Sendable {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-test-\(UUID().uuidString.prefix(8)).sock").path
    private let listener: LineSocketListener
    private let lock = NSLock()
    private var connections: [[CommandLinkMessage]] = []

    init() throws {
        listener = try LineSocketListener(path: path)
        listener.acceptLoop { [self] socket in
            lock.lock(); let index = connections.count; connections.append([]); lock.unlock()
            Thread { [self] in
                socket.readLines { line in
                    guard let message = CommandLinkMessage.parse(line) else { return }
                    lock.lock(); connections[index].append(message); lock.unlock()
                    guard message.kind == .call else { return }
                    if index == 0 { socket.close(); return }
                    socket.send(CommandLinkMessage(kind: .reply, id: message.id, text: "answer to \(message.tool ?? "")").encoded())
                }
            }.start()
        }
    }

    var received: [[CommandLinkMessage]] { lock.lock(); defer { lock.unlock() }; return connections }
    func close() { listener.close() }
}

private final class ClientLog: @unchecked Sendable {
    private let lock = NSLock()
    private var replyList: [CommandLinkMessage] = []
    private var lostList: [[String]] = []
    let changed = DispatchSemaphore(value: 0)
    func reply(_ message: CommandLinkMessage) { lock.lock(); replyList.append(message); lock.unlock(); changed.signal() }
    func lost(_ ids: [String]) { lock.lock(); lostList.append(ids); lock.unlock(); changed.signal() }
    var replies: [CommandLinkMessage] { lock.lock(); defer { lock.unlock() }; return replyList }
    var losses: [[String]] { lock.lock(); defer { lock.unlock() }; return lostList }
}

private final class FakeCommandConnection: CommandLinkConnection, @unchecked Sendable {
    private let ended = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var sent: [String] = []
    private let rejectCalls: Bool

    init(rejectCalls: Bool) { self.rejectCalls = rejectCalls }

    func send(_ line: Data) -> Bool {
        guard let message = CommandLinkMessage.parse(line) else { return false }
        if let id = message.id { lock.withLock { sent.append(id) } }
        return message.kind == .hello || !rejectCalls
    }

    func readCommandLines(_ handle: (Data) -> Void) { ended.wait() }
    func close() { ended.signal() }
    var attemptedCalls: [String] { lock.withLock { sent } }
}

final class CommandLinkClientTests: XCTestCase {
    func testADroppedLinkLosesOnlyItsCallsAndTheNextCallReconnects() throws {
        let room = try DroppingRoom()
        defer { room.close() }
        let client = CommandLinkClient(path: room.path, secret: "s3cret", server: .command)
        defer { client.close() }
        let log = ClientLog()
        client.onReply = { log.reply($0) }
        client.onLost = { log.lost($0) }

        XCTAssertTrue(client.connect())
        XCTAssertTrue(client.send(CommandLinkMessage(kind: .call, id: "one", tool: "wait", arguments: "{}")))
        XCTAssertEqual(log.changed.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(log.losses, [["one"]], "The call on the dropped link is reported lost.")

        XCTAssertTrue(client.send(CommandLinkMessage(kind: .call, id: "two", tool: "list_members", arguments: "{}")))
        XCTAssertEqual(log.changed.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(log.replies.map(\.id), ["two"])
        XCTAssertEqual(log.replies.first?.text, "answer to list_members")
        XCTAssertEqual(log.losses, [["one"]], "The answered call is not reported lost.")

        let seen = room.received
        XCTAssertEqual(seen.count, 2, "A second link was opened.")
        for messages in seen {
            XCTAssertEqual(messages.first?.kind, .hello, "Every link introduces itself first.")
            XCTAssertEqual(messages.first?.secret, "s3cret")
            XCTAssertEqual(messages.first?.server, "command")
        }
    }

    func testFailedSendIsNotReplayedOnTheNextConnection() {
        let first = FakeCommandConnection(rejectCalls: true)
        let second = FakeCommandConnection(rejectCalls: false)
        let client = CommandLinkClient(path: "/fixture", secret: "fixture", server: .command) { _ in
            first.attemptedCalls.isEmpty ? first : second
        }
        defer { client.close() }
        XCTAssertFalse(client.send(CommandLinkMessage(kind: .call, id: "one", tool: "list_members")))
        XCTAssertEqual(first.attemptedCalls, ["one"])
        XCTAssertTrue(second.attemptedCalls.isEmpty)
        XCTAssertTrue(client.send(CommandLinkMessage(kind: .call, id: "two", tool: "list_members")))
        XCTAssertEqual(second.attemptedCalls, ["two"])
    }

    func testWithoutAIRoomSendingFailsAndAClosedClientStaysClosed() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-missing-\(UUID().uuidString.prefix(8)).sock").path
        let client = CommandLinkClient(path: missing, secret: "s", server: .worktree)
        XCTAssertFalse(client.connect())
        XCTAssertFalse(client.send(CommandLinkMessage(kind: .call, id: "x", tool: "commit", arguments: "{}")))

        let room = try DroppingRoom()
        defer { room.close() }
        let closing = CommandLinkClient(path: room.path, secret: "s", server: .worktree)
        closing.close()
        XCTAssertFalse(closing.send(CommandLinkMessage(kind: .call, id: "y", tool: "commit", arguments: "{}")))
        XCTAssertTrue(room.received.isEmpty, "A closed client does not reconnect.")
    }
}
#endif
