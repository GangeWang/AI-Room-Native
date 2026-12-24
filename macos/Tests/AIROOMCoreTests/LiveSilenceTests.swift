import XCTest
@testable import AIROOMCore

final class LiveSilenceTests: XCTestCase {
    private let noBody = AgentNote.toolFailed.text("airoom-body")

    func testEveryHostLosesATurnBeforeTheShowIsSilent() {
        for (hosts, needed) in [(1, 2), (2, 2), (4, 4)] {
            var silence = LiveSilence(hosts: hosts)
            for turn in 1...needed {
                XCTAssertFalse(silence.nobodyCanSpeak, "\(hosts) hosts before turn \(turn)")
                XCTAssertEqual(silence.turnEnded(by: .claude, spoke: false, failure: "down"), "down")
            }
            XCTAssertTrue(silence.nobodyCanSpeak, "\(hosts) hosts")
        }
    }

    func testAnyoneHeardOrChoosingToStayQuietStartsTheCountAgain() {
        for spoke in [true, false] {
            var silence = LiveSilence(hosts: 2)
            _ = silence.turnEnded(by: .claude, spoke: false, failure: "down")
            XCTAssertNil(silence.turnEnded(by: .codex, spoke: spoke, failure: nil))
            _ = silence.turnEnded(by: .claude, spoke: false, failure: "down")
            XCTAssertFalse(silence.nobodyCanSpeak)
        }
    }

    func testATurnThatFailsAfterALineIsNotSilent() {
        var silence = LiveSilence(hosts: 1)
        for _ in 0..<3 { XCTAssertNil(silence.turnEnded(by: .claude, spoke: true, failure: "cut off")) }
        XCTAssertFalse(silence.nobodyCanSpeak)
    }

    /// Codex reports a body that did not start once for the whole show.
    func testAMissingBodyIsRememberedUntilThatHostIsHeard() {
        var silence = LiveSilence(hosts: 2)
        silence.noted(noBody, by: .codex)
        XCTAssertNil(silence.turnEnded(by: .claude, spoke: false, failure: nil), "Only that host lost its body")
        XCTAssertEqual(silence.turnEnded(by: .codex, spoke: false, failure: nil), noBody)
        XCTAssertEqual(silence.turnEnded(by: .codex, spoke: false, failure: nil), noBody)
        XCTAssertNil(silence.turnEnded(by: .codex, spoke: true, failure: nil))
        XCTAssertNil(silence.turnEnded(by: .codex, spoke: false, failure: nil))
    }

    func testOtherNotesDoNotExplainSilence() {
        var silence = LiveSilence(hosts: 1)
        for note in [AgentNote.subAgentStopped.text(), AgentNote.codexError.text("retry"), "Something else"] {
            silence.noted(note, by: .codex)
            XCTAssertNil(silence.turnEnded(by: .codex, spoke: false, failure: nil), note)
        }
    }
}
