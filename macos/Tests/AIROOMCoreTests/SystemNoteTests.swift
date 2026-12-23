import XCTest
@testable import AIROOMCore

final class SystemNoteTests: XCTestCase {
    private func count<Note: NoteTemplate>(_ note: Note) -> Int { note.rawValue.components(separatedBy: "%@").count - 1 }

    private func write<Note: NoteTemplate>(_ note: Note, _ details: [String]) -> String {
        switch details.count {
        case 0: return note.text()
        case 1: return note.text(details[0])
        case 2: return note.text(details[0], details[1])
        default: return note.text(details[0], details[1], details[2])
        }
    }

    private func checkRoundTrip<Note: NoteTemplate & Equatable>(_ type: Note.Type, file: StaticString = #filePath, line: UInt = #line) {
        for note in Note.allCases {
            for detail in ["tea", "", "小茶「A」", "100%@ off %d", "a\n🍵 b", "：x（y）"] {
                let details = Array(repeating: detail, count: count(note))
                let text = write(note, details)
                XCTAssertEqual(note.details(in: text), details, "\(note)", file: file, line: line)
                if !detail.isEmpty, detail != "：x（y）" {
                    XCTAssertEqual(Note.read(text, among: Note.allCases)?.note, note, "\(note) is read as another note", file: file, line: line)
                }
                for other in ["x" + text, text + "x"] where !note.rawValue.hasPrefix("%@") && !note.rawValue.hasSuffix("%@") {
                    XCTAssertNil(note.details(in: other), "\(note)", file: file, line: line)
                }
            }
        }
    }

    func testEveryTemplateReadsBackExactlyWhatItWrote() {
        checkRoundTrip(SystemNote.self)
        checkRoundTrip(FailureNote.self)
        checkRoundTrip(CommandFailureNote.self)
        checkRoundTrip(AgentNote.self)
        checkRoundTrip(RuntimeNote.self)
    }

    func testTextThatOnlyResemblesANoteIsNotRecognized() {
        XCTAssertNil(SystemNote.read("已停止，這則回覆沒有轉交", among: SystemNote.allCases))
        XCTAssertNil(SystemNote.read("他說：你已停止討論。", among: SystemNote.allCases))
        XCTAssertNil(SystemNote.read("你已停止討論。", among: [.handRaised, .meetingEnded]), "only the listed notes are tried")
        XCTAssertNil(FailureNote.read("Model overloaded", among: FailureNote.allCases))
        XCTAssertNil(SystemNote.showEnded.details(in: "直播結束：已完成"), "prefix and suffix must not overlap")
    }

    func testTheLongerFailureWinsOverTheShorterOneInsideIt() throws {
        let inner = FailureNote.programFailed.text("Codex")
        let match = try XCTUnwrap(FailureNote.read(FailureNote.programExited.text("Codex", "1", inner), among: FailureNote.allCases))
        XCTAssertEqual(match.note, .programExited)
        XCTAssertEqual(match.details, ["Codex", "1", inner])
    }

    func testArchiveWordsAreFoundInEitherLanguage() {
        for language in [InterfaceLanguage.zhTW, .english] {
            XCTAssertTrue(ArchiveText.deskRunning.matches(ArchiveText.deskRunning.text(in: language)))
            XCTAssertEqual(ArchiveText.deskFailed.detail(in: ArchiveText.deskFailed.text(in: language) + ": 原文: a"), "原文: a")
        }
        XCTAssertNil(ArchiveText.deskFailed.detail(in: "執行失敗／結果尚待確認"))
        XCTAssertFalse(ArchiveText.deskRunning.matches("執行中……"))
    }

    // MARK: Reminders

    func testIgnoredRemindersStayIgnoredInBothLanguagesAndAfterAnUpgrade() {
        for language in [InterfaceLanguage.zhTW, .english] {
            var state = SavedWordingTests.remindersFixture()
            state.settings.language = language
            let items = AttentionBuilder.items(state: state, cli: SavedWordingTests.accounts)
            XCTAssertEqual(items.count, 18)
            var dismissed = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.fingerprint) })
            state.settings.language = language == .english ? .zhTW : .english
            let switched = AttentionBuilder.items(state: state, cli: SavedWordingTests.accounts)
            XCTAssertTrue(AttentionBuilder.visible(switched, dismissed: dismissed).isEmpty, "switching the language must not bring them back")
            // The one reminder v0.6.0 saved in English.
            dismissed["login-ZCode"] = "login|GLM 茶 · Unsupported sign-in format|AIROOM can't read the saved ZCode sign-in. "
                + "Use the official ZCode app for now."
            XCTAssertTrue(AttentionBuilder.visible(switched, dismissed: dismissed).isEmpty)
        }
    }

    func testAnOlderFingerprintNeverHidesAnotherReminder() {
        let needed = AttentionItem(id: "login-ZCode", reason: .signInNeeded(members: ["GLM"]), target: .settings)
        let older = AttentionItem(id: "login-ZCode", reason: .signInUnsupported(members: ["GLM"]), target: .settings).reason.olderFingerprint
        XCTAssertNotNil(older)
        XCTAssertFalse(needed.isDismissed(as: older))
        XCTAssertFalse(needed.isDismissed(as: nil), "a reminder without an older wording must not match a missing record")
        XCTAssertTrue(needed.isDismissed(as: needed.fingerprint))
    }

    // MARK: Desk replies

    func testDeskReplyStatusIsOptionalInTheArchive() throws {
        let old = #"{"id":"00000000-0000-0000-0000-000000000001","role":"assistant","body":"x","createdAt":0}"#
        XCTAssertNil(try JSONDecoder().decode(ChatMessage.self, from: Data(old.utf8)).delivery)
        for unknown in [#""later""#, "null", "7", "{}"] {
            let next = old.replacingOccurrences(of: #""body":"x""#, with: #""body":"x","delivery":\#(unknown)"#)
            let message = try JSONDecoder().decode(ChatMessage.self, from: Data(next.utf8))
            XCTAssertNil(message.delivery)
            XCTAssertEqual(message.body, "x", "an unknown status must not lose the message")
        }
        let saved = ChatMessage(role: .assistant, body: "x", delivery: .failed)
        XCTAssertEqual(try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(saved)), saved)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(ChatMessage(role: .user, body: "x")), as: UTF8.self).contains("delivery"),
                       "the owner's messages keep their old shape")
    }
}
