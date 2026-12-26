import XCTest
@testable import AIROOMCore

/// Golden JSONL sequences captured as expectations against the pre-split accumulator.
final class CLIEventReplayTests: XCTestCase {
    func testClaudeKeepsDeltasSeparateFromCompletedBlocksAndRejectsOnlyBeforeOutput() {
        var events = CLIEventAccumulator(agent: .claude)
        XCTAssertNil(events.consume(line: #"{"type":"system","subtype":"init","model":"m","session_id":"s"}"#))
        let delta = #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"茶"}}}"#
        XCTAssertEqual(events.consume(line: delta), "茶")
        var copy = events
        let blocks = #"{"type":"assistant","message":{"content":[{"type":"text","text":"A"},{"type":"tool_use","text":"hidden"},{"type":"text","text":"B"}]}}"#
        XCTAssertEqual(events.consume(line: blocks), "A\nB")
        XCTAssertEqual(events.consume(line: delta), "茶茶")
        XCTAssertEqual(copy.text, "茶")
        XCTAssertEqual(copy.consume(line: #"{"type":"result","result":"ok","session_id":"s2"}"#), "ok")
        XCTAssertEqual(copy.sessionID, "s2")
        XCTAssertEqual(events.sessionID, "s")
        XCTAssertEqual(events.model, "m")
        XCTAssertNil(events.consume(line: #"{"type":"result","is_error":true,"num_turns":0,"duration_api_ms":0,"result":"failed"}"#))
        XCTAssertEqual(events.failure, "failed")
        XCTAssertTrue(events.endedBeforeModel)
        XCTAssertFalse(events.rejectedSession("s", stderr: ""))
        XCTAssertNil(copy.failure)
    }

    func testClaudeRejectionSignalsAreIndependent() {
        var events = CLIEventAccumulator(agent: .claude)
        XCTAssertTrue(events.rejectedSession("s", stderr: "No conversation found with session ID: s"))
        XCTAssertFalse(events.rejectedSession("s", stderr: "unknown session"))
        for fields in [#""num_turns":1,"duration_api_ms":0"#, #""num_turns":0,"duration_api_ms":1"#,
                       #""num_turns":0"#, #""duration_api_ms":0"#] {
            events.consume(line: #"{"type":"result","is_error":true,\#(fields)}"#)
            XCTAssertFalse(events.rejectedSession("s", stderr: ""), fields)
        }
        events.consume(line: #"{"type":"result","is_error":true,"num_turns":0,"duration_api_ms":0}"#)
        XCTAssertTrue(events.rejectedSession("s", stderr: ""))
    }

    #if os(Windows)
    func testClaudeNeverRetriesPartialOutputOrAnUnrelatedFailure() {
        let missing = "No conversation found with session ID: old"
        for response in [
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"partial"}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"tool_use"}]}}"#,
            #"{"type":"stream_event","event":{"type":"message_start"}}"#,
            #"{"type":"result","is_error":true,"num_turns":0,"duration_api_ms":0,"result":"network unavailable"}"#,
            #"{"type":"result","is_error":true,"num_turns":0,"duration_api_ms":0,"errors":["rate limited"]}"#,
            #"{"type":"result","is_error":true,"num_turns":1,"duration_api_ms":50}"#,
            #"{"type":"system","subtype":"init","session_id":"different"}"#
        ] {
            var events = CLIEventAccumulator(agent: .claude)
            events.consume(line: response)
            XCTAssertFalse(events.rejectedSession("old", stderr: missing), response)
            XCTAssertFalse(events.rejectedSession("old", stderr: ""), response)
        }
        let events = CLIEventAccumulator(agent: .claude)
        XCTAssertFalse(events.rejectedSession("other", stderr: missing))
        XCTAssertFalse(events.rejectedSession("old", stderr: "notice: \(missing)"))
        XCTAssertTrue(events.rejectedSession("old", stderr: missing + "\r\n"))
    }
    #endif

    func testDeepSeekUnknownSessionDependsOnWhetherAnIDArrived() {
        var events = CLIEventAccumulator(agent: .deepseek)
        XCTAssertTrue(events.rejectedSession("s", stderr: "unknown session"))
        XCTAssertFalse(events.rejectedSession("s", stderr: "unknown model"))
        XCTAssertNil(events.consume(line: #"{"type":"session","sessionId":"s"}"#))
        XCTAssertFalse(events.rejectedSession("s", stderr: "unknown session"))
        XCTAssertTrue(events.rejectedSession("s", stderr: "No conversation found"))
        XCTAssertEqual(events.consume(line: #"{"type":"text","text":"a"}"#), "a")
        XCTAssertNil(events.consume(line: #"{"type":"thinking","text":"private"}"#))
        XCTAssertEqual(events.consume(line: #"{"type":"text","text":"b"}"#), "ab")
        XCTAssertEqual(events.consume(line: #"{"type":"final","text":"done"}"#), "done")
        events.consume(line: #"{"type":"status","phase":"turn_end","reason":{"kind":"error","error":{"message":"oops"}}}"#)
        XCTAssertEqual(events.failure, "oops")
        XCTAssertEqual(events.text, "done")
        XCTAssertEqual(events.sessionID, "s")
        XCTAssertNil(events.model)
    }

    func testAntigravityIgnoresOtherFormatsAndUsesItsOwnRejectionRule() {
        var events = CLIEventAccumulator(agent: .antigravity)
        XCTAssertNil(events.consume(line: #"{"type":"result","result":"not agy"}"#))
        let missing = #"{"event":"result","result":{"status":"ERROR","num_turns":0,"usage":{"total_tokens":0},"error":"conversation \"s\" not found"}}"#
        var partial = events
        let delta = #"{"event":"step_update","step_update":{"step_type":"agent_response","text_delta":"a"}}"#
        XCTAssertEqual(partial.consume(line: delta), "a")
        partial.consume(line: missing)
        XCTAssertFalse(partial.rejectedSession("s", stderr: "No conversation found"))
        events.consume(line: missing)
        XCTAssertTrue(events.rejectedSession("s", stderr: ""))
        XCTAssertFalse(events.rejectedSession("other", stderr: "No conversation found"))
        XCTAssertEqual(events.text, "")
    }

    func testCodexLegacyUpdatesAndFailurePrecedence() {
        var events = CLIEventAccumulator(agent: .codex)
        XCTAssertEqual(events.consume(line: #"{"type":"item.updated","item":{"type":"agent_message","text":"a"}}"#), "a")
        XCTAssertEqual(events.consume(line: #"{"type":"item.completed","item":{"type":"agent_message","text":"ab"}}"#), "ab")
        XCTAssertNil(events.consume(line: #"{"type":"turn.failed","error":{"message":"inner"},"message":"outer"}"#))
        XCTAssertEqual(events.failure, "inner")
        XCTAssertEqual(events.text, "ab")
        XCTAssertTrue(events.rejectedSession("s", stderr: "No conversation found"))
        XCTAssertFalse(events.rejectedSession("s", stderr: "unknown session"))
    }

    func testNonObjectsAreIgnoredAndZCodeIsNotAJSONLExecutor() {
        for agent in Executor.allCases {
            var events = CLIEventAccumulator(agent: agent)
            for line in ["", "garbage", "[]", "42", "{}", #"{"session_id":"s","model":"m"}"#] {
                XCTAssertNil(events.consume(line: line))
            }
            XCTAssertEqual(events.agent, agent)
            XCTAssertEqual(events.text, "")
            XCTAssertNil(events.sessionID)
            XCTAssertNil(events.failure)
            XCTAssertNil(events.model)
            XCTAssertFalse(events.endedBeforeModel)
        }
        var events = CLIEventAccumulator(agent: .zcode)
        XCTAssertNil(events.consume(line: #"{"type":"result","result":"hidden","session_id":"s"}"#))
        XCTAssertEqual(events.text, "")
        XCTAssertNil(events.sessionID)
        XCTAssertTrue(events.rejectedSession("s", stderr: "No conversation found"))
    }
}
