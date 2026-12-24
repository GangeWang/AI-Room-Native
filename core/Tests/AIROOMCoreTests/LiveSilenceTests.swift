import XCTest
@testable import AIROOMCore

final class LiveSilenceTests: XCTestCase {
    private let noBody = AgentNote.toolFailed.text("airoom-body")

    private let third = MemberID(rawValue: "third")

    func testEveryHostLosesATurnBeforeTheShowIsSilent() {
        for turns in [[.claude, .claude], [.claude, .codex], [.claude, .codex, third]] as [[MemberID]] {
            var silence = LiveSilence()
            for (index, host) in turns.enumerated() {
                XCTAssertFalse(silence.nobodyCanSpeak(among: Set(turns)), "Before turn \(index + 1) of \(turns)")
                XCTAssertEqual(silence.turnEnded(by: host, spoke: false, failure: "down"), "down")
            }
            XCTAssertTrue(silence.nobodyCanSpeak(among: Set(turns)), "\(turns)")
        }
    }

    func testOneHostLosingTurnsNeverSpeaksForAnother() {
        var silence = LiveSilence()
        for host in [.claude, .codex, .claude, .claude] as [MemberID] {
            _ = silence.turnEnded(by: host, spoke: false, failure: "down")
            XCTAssertFalse(silence.nobodyCanSpeak(among: [.claude, .codex, third]))
        }
        _ = silence.turnEnded(by: third, spoke: false, failure: "down")
        XCTAssertTrue(silence.nobodyCanSpeak(among: [.claude, .codex, third]))
    }

    func testOnlyHostsWhoCouldSpeakNextCount() {
        var silence = LiveSilence()
        for host in [.claude, .codex] as [MemberID] { _ = silence.turnEnded(by: host, spoke: false, failure: "down") }
        XCTAssertTrue(silence.nobodyCanSpeak(among: [.claude, .codex]))
        XCTAssertFalse(silence.nobodyCanSpeak(among: [.claude, .codex, third]), "The third had no turn yet")
        XCTAssertFalse(silence.nobodyCanSpeak(among: [.claude]), "A host left alone still gets a second try")
        XCTAssertFalse(silence.nobodyCanSpeak(among: []))
        _ = silence.turnEnded(by: .claude, spoke: false, failure: "down")
        XCTAssertTrue(silence.nobodyCanSpeak(among: [.claude]))
    }

    func testAnyoneHeardOrChoosingToStayQuietStartsTheCountAgain() {
        for spoke in [true, false] {
            var silence = LiveSilence()
            _ = silence.turnEnded(by: .claude, spoke: false, failure: "down")
            XCTAssertNil(silence.turnEnded(by: .codex, spoke: spoke, failure: nil))
            _ = silence.turnEnded(by: .claude, spoke: false, failure: "down")
            XCTAssertFalse(silence.nobodyCanSpeak(among: [.claude]), "The earlier loss is forgotten")
            XCTAssertFalse(silence.nobodyCanSpeak(among: [.claude, .codex]))
        }
    }

    func testATurnThatFailsAfterALineIsNotSilent() {
        var silence = LiveSilence()
        for _ in 0..<3 { XCTAssertNil(silence.turnEnded(by: .claude, spoke: true, failure: "cut off")) }
        XCTAssertFalse(silence.nobodyCanSpeak(among: [.claude]))
    }

    /// Codex reports a body that did not start once for the whole show.
    func testAMissingBodyIsRememberedUntilThatHostIsHeard() {
        var silence = LiveSilence()
        silence.noted(noBody, by: .codex)
        XCTAssertNil(silence.turnEnded(by: .claude, spoke: false, failure: nil), "Only that host lost its body")
        XCTAssertEqual(silence.turnEnded(by: .codex, spoke: false, failure: nil), noBody)
        XCTAssertEqual(silence.turnEnded(by: .codex, spoke: false, failure: nil), noBody)
        XCTAssertNil(silence.turnEnded(by: .codex, spoke: true, failure: nil))
        XCTAssertNil(silence.turnEnded(by: .codex, spoke: false, failure: nil))
    }

    func testOtherNotesDoNotExplainSilence() {
        var silence = LiveSilence()
        for note in [AgentNote.subAgentStopped.text(), AgentNote.codexError.text("retry"), "Something else"] {
            silence.noted(note, by: .codex)
            XCTAssertNil(silence.turnEnded(by: .codex, spoke: false, failure: nil), note)
        }
    }
}
