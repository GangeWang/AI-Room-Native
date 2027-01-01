import Foundation
import XCTest
@testable import AIROOMCore

/// The time limit of the tests' own tool client, against a room that answers late, or never.
final class ToolClientTests: XCTestCase {
    private let task = "11111111-2222-3333-4444-555555555555"
    private let still = "還沒結束：\n- task-state"

    /// A command room that stays connected and answers only what the test lets it.
    private final class Room: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [CommandLinkMessage] = []
        private weak var client: ToolClient?
        /// The answer to a call, given before `send` returns. Nil says nothing.
        private let answer: @Sendable (Int) -> String?
        private let now: @Sendable () -> ContinuousClock.Instant

        init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }, answer: @escaping @Sendable (Int) -> String? = { _ in nil }) {
            self.now = now
            self.answer = answer
        }

        var calls: [CommandLinkMessage] { lock.withLock { asked } }

        func connect() -> ToolClient {
            let client = ToolClient(send: { [self] line in
                guard let call = CommandLinkMessage.parse(line) else { return }
                let number = lock.withLock { asked.append(call); return asked.count }
                if let text = answer(number) { reply(to: call, text) }
            }, now: now)
            self.client = client
            return client
        }

        func reply(to call: CommandLinkMessage, _ text: String) {
            client?.receive(CommandLinkMessage(kind: .reply, id: call.id, text: text).encoded())
        }
    }

    /// A clock that stands still until the test moves it.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var time = ContinuousClock.now
        var now: ContinuousClock.Instant { lock.withLock { time } }
        func advance(by duration: Duration) { lock.withLock { time += duration } }
    }

    private func isOverdue(_ client: ToolClient, _ tool: String, by deadline: ContinuousClock.Instant) async throws -> Bool {
        do { _ = try await client.call(tool, [:], by: deadline); return false } catch is ToolClient.Overdue { return true }
    }

    private func failure(of client: ToolClient, within limit: Duration, line: UInt = #line) async -> String {
        do {
            let reply = try await client.finish(task, within: limit)
            XCTFail("accepted: \(reply)", line: line)
            return ""
        } catch { return "\(error)" }
    }

    func testATaskIsAskedAboutAgainUntilItEnds() async throws {
        let room = Room { [task, still] in $0 < 3 ? still : task + " done" }, client = room.connect()
        let reply = try await client.finish(task)
        XCTAssertEqual(reply, task + " done")
        XCTAssertEqual(room.calls.map(\.tool), ["wait", "wait", "wait"])
        XCTAssertEqual(client.openCalls, 0)
    }

    func testAnAnswerAfterTheLimitDoesNotCount() async throws {
        // By the real clock there is a minute left, so no timer ends this call: only the limit can refuse the answer.
        let clock = Clock()
        let slow = Room(now: { clock.now }) { [task] _ in clock.advance(by: .seconds(60)); return task + " done" }, late = slow.connect()
        let wasLate = try await isOverdue(late, "wait", by: clock.now + .seconds(60))
        XCTAssertTrue(wasLate)
        XCTAssertEqual(slow.calls.count, 1)

        let room = Room { [task] _ in task + " done" }, client = room.connect()
        let wasOver = try await isOverdue(client, "wait", by: .now - .seconds(1))
        XCTAssertTrue(wasOver)
        XCTAssertEqual(room.calls.count, 0, "It was over before it could be sent.")
        let reason = await failure(of: client, within: .zero)
        XCTAssertTrue(reason.contains("did not end within"), reason)
    }

    func testARoomThatNeverAnswersEndsTheWait() async throws {
        let room = Room(), client = room.connect()
        let reason = await failure(of: client, within: .milliseconds(200))
        XCTAssertTrue(reason.contains("Last reply to wait: none"), reason)
        XCTAssertEqual(client.openCalls, 0, "Nobody is left waiting.")
    }

    /// The other side does not read, so the send itself does not come back.
    func testASendThatIsStuckDoesNotOutlastTheLimit() async throws {
        let reads = DispatchSemaphore(value: 0), stuck = expectation(description: "stuck")
        let room = Room { [task] in
            if $0 == 1 { stuck.fulfill(); _ = reads.wait(timeout: .now() + 30) }
            return task + " \($0)"
        }
        let client = room.connect(), started = ContinuousClock.now
        let reason = await failure(of: client, within: .seconds(1))
        XCTAssertTrue(reason.contains("Last reply to wait: none"), reason)
        await fulfillment(of: [stuck], timeout: 0)
        let wasOver = try await isOverdue(client, "status", by: .now + .milliseconds(200))
        XCTAssertTrue(wasOver, "It waits behind the one that is stuck.")
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(20), "Neither waited for the other side.")
        XCTAssertEqual(client.openCalls, 0)

        reads.signal()
        let reply = try await client.finish(task)
        XCTAssertEqual(reply, task + " 2")
        XCTAssertEqual(room.calls.map(\.tool), ["wait", "wait"], "The old status call is not sent any more.")
    }

    func testTheReasonNeedsNoFurtherAnswer() async throws {
        let room = Room { [still] in $0 == 1 ? still : nil }, client = room.connect()
        let reason = await failure(of: client, within: .seconds(1))
        XCTAssertTrue(reason.contains("task-state"), reason)
        XCTAssertEqual(room.calls.map(\.tool), ["wait", "wait"])
    }

    func testAnAnswerAfterTheWaitHasEndedIsDropped() async throws {
        let room = Room { [task] in $0 == 2 ? task + " second" : nil }, client = room.connect()
        _ = await failure(of: client, within: .seconds(1))
        // A second resume of the same wait would end the process.
        room.reply(to: try XCTUnwrap(room.calls.first), task + " first")
        let reply = try await client.finish(task)
        XCTAssertEqual(reply, task + " second", "The late answer is not taken for the next one.")
        XCTAssertEqual(client.openCalls, 0)
    }

    func testNoSingleWaitIsLongerThanTheTimeThatIsLeft() async throws {
        let room = Room { [task] _ in task + " done" }, client = room.connect()
        _ = try await client.finish(task, asking: 100, within: .seconds(60))
        let arguments = try XCTUnwrap(room.calls.first?.arguments)
        let asked = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? [String: Any])
        XCTAssertLessThanOrEqual(try XCTUnwrap(asked["timeout_seconds"] as? Int), 60)
    }
}
