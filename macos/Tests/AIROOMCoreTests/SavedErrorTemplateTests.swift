import AIROOMGit
import AIROOMProcesses
import AIROOMTransport
import Foundation
import XCTest
@testable import AIROOMCore

final class SavedErrorTemplateTests: XCTestCase {
    /// These errors live below AIROOMCore and keep their own wording. If one changes without its
    /// template, the screen falls back to a single language.
    func testLowerLayersStillSayWhatTheTemplatesRead() {
        func command(_ note: CommandFailureNote, _ error: Error, _ details: [String], line: UInt = #line) {
            XCTAssertEqual(note.details(in: error.localizedDescription), details, line: line)
        }
        func runtime(_ note: RuntimeNote, _ error: Error, _ details: [String], line: UInt = #line) {
            XCTAssertEqual(note.details(in: error.localizedDescription), details, line: line)
        }
        command(.gitTimedOut, GitRunError.timedOut(["push", "origin"]), ["push"])
        command(.socketPathTooLong, LineSocketError.pathTooLong("/茶"), ["/茶"])
        command(.socketUnavailable, LineSocketError.cannotListen("/茶"), ["/茶"])
        runtime(.intelOnly, ArchitectureError.intelOnly("/茶"), ["/茶"])
        runtime(.architectureUnverified, ArchitectureError.unverified("/茶"), ["/茶"])
        runtime(.inputTimedOut, AgentSessionInput.WriteError.timedOut, [])
        // The system words the rest, so only its place is checked.
        XCTAssertEqual(RuntimeNote.inputClosed.details(in: AgentSessionInput.WriteError.pipe(32).localizedDescription)?.count, 1)
    }

    func testEveryCommandLogLineIsReadBackInBothLanguages() throws {
        for line in CommandLogText.allCases {
            for english in [false, true] {
                for detail in ["tea", "", "已停止（x）。\nb", "100%@"] {
                    let details = Array(repeating: detail, count: line.detailCount)
                    let saved = line.text(details, english: english)
                    let found = try XCTUnwrap(line.details(in: saved), saved)
                    XCTAssertEqual(found.values, details)
                    XCTAssertEqual(found.english, english)
                    if detail == "tea" { XCTAssertEqual(CommandLogText.read(saved)?.line, line, "\(line) is read as another line") }
                    XCTAssertNil(line.details(in: "x" + saved))
                }
            }
        }
        XCTAssertNil(CommandLogText.read("指揮官的對話結束了（"), "the two halves may not overlap")
        XCTAssertNil(CommandLogText.read("a member wrote this"))
    }

    func testLiveRolesFollowTheLanguageAndNamesStay() {
        let host = LiveShowPolicy.hostDisplayName(userName: "柑橘")
        XCTAssertEqual(LiveSpeakerLabel.english(host), "Host · 柑橘")
        XCTAssertEqual(LiveSpeakerLabel.english(LiveShowPolicy.hostDisplayName(userName: "")), "Host")
        XCTAssertEqual(LiveSpeakerLabel.english("觀眾"), "Viewer")
        XCTAssertEqual(LiveSpeakerLabel.english("觀眾 · 觀眾"), "Viewer")
        XCTAssertEqual(LiveSpeakerLabel.english("觀眾 · 小茶"), "Viewer · 小茶")
        XCTAssertEqual(LiveSpeakerLabel.english("觀眾 · \(AppName.anonymousViewer.rawValue)"), "Viewer · Anonymous")
        XCTAssertNil(LiveSpeakerLabel.english("觀眾小茶"))
        XCTAssertNil(LiveSpeakerLabel.english("Claude"))
        for name in ["觀眾", host, "Claude"] { XCTAssertEqual(LiveSpeakerLabel.onScreen(name, in: .zhTW), name) }
        XCTAssertEqual(LiveSpeakerLabel.onScreen("Claude", in: .english), "Claude")
    }

    func testTemplateIntroductionsComeInTheInterfaceLanguage() throws {
        for template in MemberTemplate.all {
            XCTAssertNil(template.motto(in: .english).range(of: "[\\u3000-\\u9FFF\\uFF00-\\uFFEF]", options: .regularExpression), template.id)
            XCTAssertEqual(template.motto(in: .zhTW), template.motto)
            XCTAssertEqual(MemberTemplate.introduced(by: template.motto), template)
            XCTAssertEqual(MemberTemplate.introduced(by: template.motto(in: .english)), template)
            XCTAssertEqual(template.suggestedPersona(in: .english) == nil, template.suggestedPersona == nil)
            let english = MemberCard.added(from: template, executor: .codex, language: .english)
            XCTAssertEqual(english.motto, template.motto(in: .english))
            XCTAssertEqual(english.persona, template.suggestedPersona(in: .english) ?? "")
            XCTAssertEqual(english.resetCard().motto, template.motto, "the default stays Chinese")
            XCTAssertEqual(english.resetCard(language: .english).motto, english.motto)
        }
        XCTAssertNil(MemberTemplate.introduced(by: "我自己寫的"))
    }

    func testEnglishExportHasNoChineseOfItsOwn() {
        let at = Date(timeIntervalSince1970: 1_760_000_000)
        var room = TeamRoom(title: "A")
        room.carriedSummary = "the sea"
        room.entries = [
            RoomEntry(speaker: .user, displayName: "You", body: "Where?", createdAt: at),
            RoomEntry(speaker: .assistant, agent: .claude, displayName: "Ada", body: "👍", createdAt: at, isReaction: true),
            RoomEntry(speaker: .assistant, agent: .codex, displayName: "Bo", body: "The sea", createdAt: at, isMinutes: true),
            RoomEntry(speaker: .assistant, agent: .codex, displayName: "Bo", body: "Half", createdAt: at, delivery: .interrupted)
        ]
        let clock = at.formatted(date: .omitted, time: .shortened)
        let text = LoungeEngine.markdown(room: room, exportedAt: at, language: .english).replacingOccurrences(of: clock, with: "<time>")
        XCTAssertEqual(text, """
        # A

        _Exported 2025-10-09T08:53:20Z_

        > Summary carried over from the previous topic:
        > the sea

        **You** (<time>)

        Where?

        _Ada reacted 👍_

        **Bo** (meeting notes) (<time>)

        The sea

        **Bo** (not finished) (<time>)

        Half

        """)
    }

    #if os(macOS)
    func testEnglishLoginWindowRunsTheSameCommands() {
        func commands(_ text: String) -> [String] {
            text.components(separatedBy: "\n").filter { !$0.hasPrefix("echo") }.map { $0.components(separatedBy: "; echo ")[0] }
        }
        for agent in Executor.allCases where agent != .unavailable {
            let program = URL(fileURLWithPath: "/bin/it's")
            let english = LoginScript.contents(agent: agent, executable: program, language: .english)
            XCTAssertNil(english.range(of: "[\\u3000-\\u9FFF\\uFF00-\\uFFEF]", options: .regularExpression), english)
            XCTAssertEqual(commands(english), commands(LoginScript.contents(agent: agent, executable: program)))
        }
    }
    #endif
}
