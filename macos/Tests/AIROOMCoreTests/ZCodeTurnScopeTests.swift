import Foundation
import XCTest
@testable import AIROOMCore

/// The turn scope only decides which records belong to this turn. The full
/// pipe is covered by ZCodeResumeTests and ZCodeTests.
final class ZCodeTurnScopeTests: XCTestCase {
    private typealias Message = [String: Any]

    private func user(_ id: String, at time: Int) -> Message {
        ["info": ["role": "user", "messageId": id, "time": ["created": time]], "parts": [["type": "text", "text": "q"]]]
    }

    private func reply(_ text: String, at time: Int) -> Message {
        ["info": ["role": "assistant", "time": ["created": time, "completed": time + 1]],
         "parts": [["type": "text", "text": text]]]
    }

    func testANewSessionNeverReadsBeforeSendingAndSeesTheWholeSnapshot() throws {
        var reads = 0
        let scope = try ZCodeTurnScope.beforeSend(resumeID: nil) { reads += 1; return [:] }
        XCTAssertEqual(reads, 0)
        let snapshot: Message = ["messages": [user("u-1", at: 1), reply("new", at: 2)]]
        let current = try XCTUnwrap(scope.current(in: snapshot))
        XCTAssertEqual(ZCode.turnResult(current).text, "new")
    }

    func testANewSessionReadsOnceMoreForTheFinalReply() throws {
        let scope = try ZCodeTurnScope.beforeSend(resumeID: nil) { [:] }
        let input = try ZCodeTurnInput(attachments: [], inspector: UnexpectedInspector(), check: {})
        var reads = 0
        let final = try scope.finalReply(streamed: "partial", input: input) {
            reads += 1
            return ["messages": [user("u-1", at: 1), reply("final", at: 2)]]
        }
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(final, "final")
        let empty = try scope.finalReply(streamed: "partial", input: input) { ["messages": []] }
        XCTAssertEqual(empty, "partial")
    }

    func testAResumeReadsHistoryOnceAndSkipsTheEarlierTurn() throws {
        var reads = 0
        let old = [user("u-1", at: 1), reply("old", at: 2)]
        let scope = try ZCodeTurnScope.beforeSend(resumeID: "sess") { reads += 1; return ["messages": old] }
        XCTAssertEqual(reads, 1)
        XCTAssertNil(try scope.current(in: ["messages": old]))
        let current = try XCTUnwrap(scope.current(in: ["messages": old + [user("u-2", at: 3), reply("new", at: 4)]]))
        XCTAssertEqual(ZCode.turnResult(current).text, "new")
    }

    func testAResumeKeepsTheCheckedReplyWithoutAnotherRead() throws {
        let scope = try ZCodeTurnScope.beforeSend(resumeID: "sess") { ["messages": [self.user("u-1", at: 1)]] }
        let input = try ZCodeTurnInput(attachments: [], inspector: UnexpectedInspector(), check: {})
        var reads = 0
        let final = try scope.finalReply(streamed: "checked", input: input) { reads += 1; return ["messages": []] }
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(final, "checked")
    }

    func testAResumeWithUnreadableHistoryStopsBeforeSending() {
        XCTAssertThrowsError(try ZCodeTurnScope.beforeSend(resumeID: "sess") { ["messages": []] })
    }
}
