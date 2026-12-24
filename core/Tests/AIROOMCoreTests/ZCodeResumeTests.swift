import Foundation
import XCTest
@testable import AIROOMCore

/// Exercise the real app-server pipe against synthetic snapshots, without a
/// ZCode installation, account, or network. Both turns have the same prompt.
final class ZCodeResumeTests: XCTestCase {
    private var folder: URL!
    private typealias Message = [String: Any]

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("resume-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func user(_ id: String, at time: Int, file: String? = nil, error: Bool = false) -> Message {
        var parts: [Message] = [["type": "text", "text": "same question"]]
        if let file {
            var item: Message = ["type": "file", "filename": file]
            if error { item["metadata"] = ["errorCode": "attachment_read_failed"] }
            parts.append(item)
        }
        return ["info": ["role": "user", "messageId": id, "time": ["created": time]], "parts": parts]
    }

    private func reply(_ text: String, at time: Int) -> Message {
        ["info": ["role": "assistant", "messageId": "reply-\(text)",
                  "time": ["created": time, "completed": time + 1]],
         "parts": [["type": "text", "text": text]]]
    }

    private func pdf() throws -> PreparedAttachment {
        let data = try AttachmentFixtures.data("two-pages.pdf")
        let item = try AttachmentPolicy.classify(fileName: "brief.pdf", data: data)
        let url = folder.appendingPathComponent("\(item.id).pdf")
        try data.write(to: url)
        return PreparedAttachment(attachment: item, file: url)
    }

    func testStaleCompletedTextIsNeitherStreamedNorReturned() throws {
        let history = [user("old", at: 1), reply("old", at: 2)]
        let current = history + [user("new", at: 4), reply("new", at: 5)]
        var updates: [String] = []
        let result = try run(history: history, current: current) { updates.append($0) }
        XCTAssertEqual(updates, ["new"])
        XCTAssertEqual(result.text, "new")
        XCTAssertEqual(result.sessionID, "sess_resume")
        XCTAssertEqual(try deliveries(), 1)
    }

    func testPreviousTurnWithoutAttachmentDoesNotRejectNewPDF() throws {
        let file = try pdf()
        let history = [user("old", at: 1), reply("old", at: 2)]
        let current = history + [user("new", at: 4, file: file.file.lastPathComponent), reply("new", at: 5)]
        let result = try run(history: history, current: current, files: [file])
        XCTAssertEqual(result.text, "new")
        XCTAssertEqual(try deliveries(), 1)
    }

    func testOldFilenameOnlyReadErrorDoesNotRejectResentPDF() throws {
        let file = try pdf()
        let name = file.file.lastPathComponent
        let history = [user("old", at: 1, file: name, error: true), reply("old", at: 2)]
        let current = history + [user("new", at: 4, file: name), reply("new", at: 5)]
        XCTAssertEqual(try run(history: history, current: current, files: [file]).text, "new")
        XCTAssertEqual(try deliveries(), 1)
    }

    func testOldFilenameOnlySuccessDoesNotHideANewReadError() throws {
        let file = try pdf()
        let name = file.file.lastPathComponent
        let history = [user("old", at: 1, file: name), reply("old", at: 2)]
        let current = history + [user("new", at: 4, file: name, error: true), reply("new", at: 5)]
        XCTAssertThrowsError(try run(history: history, current: current, files: [file])) { error in
            XCTAssertTrue(error.localizedDescription.contains("brief.pdf"))
        }
        XCTAssertEqual(try deliveries(), 1)
    }

    func testSameTimestampAndSamePromptStillUseDistinctMessageIDs() throws {
        let old = user("old", at: 10)
        let new = user("new", at: 10)
        let history = [old, reply("old", at: 11)]
        let boundary = try ZCodeResumeBoundary(beforeSend: ["messages": history])
        XCTAssertNil(try boundary.current(in: ["messages": history]))
        XCTAssertNil(try boundary.current(in: ["messages": [reply("old", at: 11)]]))
        let current = try XCTUnwrap(boundary.current(in: ["messages": history + [new, reply("new", at: 12)]]))
        XCTAssertEqual((current["messages"] as? [Message])?.count, 2)
        XCTAssertEqual(ZCode.turnResult(current).text, "new")
    }

    func testAnOlderPageWithAnUnseenIDIsNotANewTurn() throws {
        let previous: Message = ["info": ["role": "user", "id": "same", "time": ["created": 8]]]
        let boundary = try ZCodeResumeBoundary(beforeSend: ["messages": [previous]])
        let earlier = [user("earlier", at: 1), reply("old", at: 2)]
        XCTAssertNil(try boundary.current(in: ["messages": earlier]))
        XCTAssertNil(try boundary.current(in: ["messages": [user("same", at: 9)]]))
    }

    func testTimestampFallbackIgnoresOldSnapshotsAndWaitsForANewerUser() throws {
        func legacy(_ time: Int) -> Message {
            ["info": ["role": "user", "time": ["created": time]]]
        }
        let old = [legacy(4), reply("old", at: 5)]
        let boundary = try ZCodeResumeBoundary(beforeSend: ["messages": old])
        XCTAssertNil(try boundary.current(in: ["messages": old]))
        XCTAssertNil(try boundary.current(in: ["messages": [legacy(3), reply("earlier", at: 9)]]))
        let new = try XCTUnwrap(boundary.current(in: ["messages": old + [legacy(6), reply("new", at: 7)]]))
        XCTAssertEqual(ZCode.turnResult(new).text, "new")
    }

    func testUnreadableHistoryStopsBeforeSendingOrFallingBack() throws {
        let malformed: Message = ["info": ["role": "user"]]
        XCTAssertThrowsError(try ZCodeResumeBoundary(beforeSend: [:]))
        XCTAssertThrowsError(try ZCodeResumeBoundary(beforeSend: ["messages": []]))
        XCTAssertThrowsError(try run(history: [malformed], current: [user("new", at: 1), reply("new", at: 2)])) { error in
            XCTAssertFalse(error is SessionUnavailable)
            XCTAssertTrue(error.localizedDescription.contains("續談"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("deliveries").path))
    }

    func testUnidentifiableNewMessageCannotReuseAnEarlierReply() throws {
        let old: Message = ["info": ["role": "user", "messageId": "u-1"]]
        let unknown: Message = ["info": ["role": "user"]]
        let boundary = try ZCodeResumeBoundary(beforeSend: ["messages": [old]])
        XCTAssertThrowsError(try boundary.current(in: ["messages": [unknown, reply("old", at: 5)]]))
    }

    private func deliveries() throws -> Int {
        try String(contentsOf: folder.appendingPathComponent("deliveries"), encoding: .utf8).split(separator: "\n").count
    }

    private func run(history: [Message], current: [Message], files: [PreparedAttachment] = [],
                     onUpdate: (String) -> Void = { _ in }) throws -> CLIRunResult {
        let app = folder.appendingPathComponent("MacOS/ZCode")
        let script = ZCode.script(for: app)
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        for (name, messages) in [("history", history), ("current", current)] {
            try JSONSerialization.data(withJSONObject: ["messages": messages]).write(to: folder.appendingPathComponent(name))
        }
        let stub = #"""
        count=0
        sent=no
        polls=0
        while IFS= read -r line; do
            count=$((count + 1))
            [ "$count" -le 15 ] || exit 1
            id=$(printf '%s' "$line" | /usr/bin/sed -n 's/.*"id":\([0-9]*\).*/\1/p')
            result='{}'
            case "$line" in
              *'"method":"session'*'/subscribe"'*) continue ;;
              *'"method":"session'*'/resume"'*) result=$(cat history) ;;
              *'"method":"session'*'/send"'*) sent=yes; echo 1 >> deliveries ;;
              *'"method":"session'*'/messages"'*)
                  if [ "$sent" = yes ]; then polls=$((polls + 1)); fi
                  if [ "$polls" -lt 3 ]; then result=$(cat history); else result=$(cat current); fi ;;
            esac
            printf '{"id":%s,"result":%s}\n' "$id" "$result"
        done
        """#
        try Data(stub.utf8).write(to: script)
        let auth = ZCode.Auth(token: "", deviceMid: "", builtinFile: folder.appendingPathComponent("fixture.json"),
                              basedOnRevision: "fixture", modelIDs: [ZCode.defaultModel], appVersion: "4.2.0")
        let session = SessionPlan(resumeID: "sess_resume", fallbackPrompt: "fallback")
        return try ZCode.runTurn(inspector: FixtureInspector(), executable: app, auth: auth, prompt: "same question", cwd: folder,
            options: CLIRunOptions(attachments: files, session: session), access: .readOnly,
            environment: ["HOME": folder.path, "PATH": "/bin:/usr/bin"], cancellation: CLIRunCancellation(),
            delivered: {}, onUpdate: onUpdate, runtimeOverride: .init(executable: URL(fileURLWithPath: "/bin/sh"), isElectron: false))
    }
}
