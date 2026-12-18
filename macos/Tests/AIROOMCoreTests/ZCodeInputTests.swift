import Foundation
import XCTest
@testable import AIROOMCore

final class ZCodeInputTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("glm-input-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func file(_ name: String, _ data: Data) throws -> PreparedAttachment {
        let info = try AttachmentPolicy.classify(fileName: name, data: data)
        let url = folder.appendingPathComponent(info.id.uuidString).appendingPathExtension((name as NSString).pathExtension)
        try data.write(to: url)
        return PreparedAttachment(attachment: info, file: url)
    }

    func testPlainTextKeepsOriginalWireFormatAndToolRestrictions() throws {
        let input = try ZCodeTurnInput(attachments: [], inspector: FixtureInspector(), check: {}, read: { _ in XCTFail(); return Data() })
        let params = input.parameters(sessionID: "s", prompt: "plain")
        XCTAssertEqual(Set(params.keys), ["sessionId", "content", "toolDenylist"])
        XCTAssertEqual(params["sessionId"] as? String, "s")
        XCTAssertEqual(params["content"] as? String, "plain")
        XCTAssertEqual(params["toolDenylist"] as? [String], ZCode.disallowedTools)
    }

    func testMalformedLockedOrMislabeledAttachmentsFailBeforeDelivery() throws {
        let corrupt = try file("bad.pdf", Data("%PDF-1.7\n%%EOF".utf8))
        let locked = try file("locked.pdf", AttachmentFixtures.data("locked.pdf"))
        let renamed = try file("misnamed.jpg", AttachmentFixtures.data("chart.png"))
        let invalid = try file("empty.png", Data())
        let text = try file("note.txt", Data("inline".utf8))
        for item in [corrupt, locked, renamed, invalid, text] {
            XCTAssertThrowsError(try ZCodeTurnInput(attachments: [item], inspector: FixtureInspector(), check: {})) { error in
                if item.attachment.kind == .pdf {
                    XCTAssertEqual(error as? PDFInputError, item.attachment.id == locked.attachment.id ? .locked : .unreadable)
                }
            }
        }
    }

    func testMissingSecondFileNeverSendsTheFirstOrLeaksItsPath() throws {
        let image = try file("image.png", AttachmentFixtures.data("chart.png"))
        let pdf = try file("missing.pdf", AttachmentFixtures.data("two-pages.pdf"))
        try FileManager.default.removeItem(at: pdf.file)
        XCTAssertThrowsError(try turn([image, pdf], delivered: { XCTFail("Partial send") })) { error in
            XCTAssertTrue(error.localizedDescription.contains("missing.pdf"))
            XCTAssertFalse(error.localizedDescription.contains(self.folder.path))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("send.json").path))
    }

    func testChecksSizeCountSecretsAndCancellationBeforeSending() throws {
        let data = try AttachmentFixtures.data("chart.png")
        let image = try file("chart.png", data)
        let excess = Array(repeating: image, count: AttachmentPolicy.maxPerMessage + 1)
        XCTAssertThrowsError(try ZCodeTurnInput(attachments: excess, inspector: FixtureInspector(), check: {})) {
            XCTAssertEqual($0 as? AttachmentError, .tooMany)
        }
        let sensitive = try file("sk-ant-" + String(repeating: "a", count: 36) + ".png", data)
        XCTAssertThrowsError(try ZCodeTurnInput(attachments: [sensitive], inspector: FixtureInspector(), check: {}, read: { _ in XCTFail(); return data }))
        XCTAssertThrowsError(try ZCodeTurnInput(attachments: [image], inspector: FixtureInspector(), check: {}, read: { _ in Data([1]) }))
        XCTAssertThrowsError(try ZCodeTurnInput(attachments: [image], inspector: FixtureInspector(), check: {}, read: { _ in
            Data(count: AttachmentPolicy.maxImageBytes + 1)
        })) { XCTAssertEqual($0 as? AttachmentError, .tooLarge("chart.png")) }

        let cancel = CLIRunCancellation()
        var reads = 0
        XCTAssertThrowsError(try ZCodeTurnInput(attachments: [image, image], inspector: FixtureInspector(), check: cancel.check, read: { _ in
            reads += 1
            cancel.cancel()
            return data
        })) { guard case NativeCLIError.cancelled = $0 else { return XCTFail("Wrong cancellation error") } }
        XCTAssertEqual(reads, 1)
    }

    func testSessionSendContainsOrderedOriginalFilesWithoutChangingThePrompt() throws {
        let image = try file("圖 表.PNG", AttachmentFixtures.data("chart.png"))
        let pdf = try file("two pages.pdf", AttachmentFixtures.data("two-pages.pdf"))
        var deliveries = 0
        let result = try turn([image, pdf]) { deliveries += 1 }
        XCTAssertEqual(deliveries, 1)
        XCTAssertEqual(result.text, "ok")
        let wire = try Data(contentsOf: folder.appendingPathComponent("send.json"))
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: wire) as? [String: Any])
        XCTAssertEqual(request["method"] as? String, "session/send")
        let params = try XCTUnwrap(request["params"] as? [String: Any])
        XCTAssertEqual(params["sessionId"] as? String, "fixture-session")
        XCTAssertEqual(params["content"] as? String, "Read both")
        XCTAssertEqual(params["toolDenylist"] as? [String], ZCode.disallowedTools)
        let files = try XCTUnwrap(params["attachments"] as? [[String: Any]])
        XCTAssertEqual(files.count, 2)
        for (entry, source) in zip(files, [image, pdf]) {
            XCTAssertEqual(Set(entry.keys), ["kind", "filename", "mimeType", "sizeBytes", "localPath"])
            XCTAssertEqual(entry["kind"] as? String, source.attachment.kind.rawValue)
            XCTAssertEqual(entry["filename"] as? String, source.attachment.fileName)
            XCTAssertEqual(entry["mimeType"] as? String, source.attachment.mediaType)
            XCTAssertEqual(entry["sizeBytes"] as? Int, source.attachment.byteCount)
            XCTAssertEqual(entry["localPath"] as? String, source.file.path)
        }
    }

    func testAcceptedSendIsNotProofOfReceipt() throws {
        let pdf = try file("paper.pdf", AttachmentFixtures.data("two-pages.pdf"))
        let input = try ZCodeTurnInput(attachments: [pdf], inspector: FixtureInspector(), check: {})
        let path = pdf.file.path
        func message(_ url: String, _ error: String? = nil) -> [String: Any] {
            var meta = ["originalUrl": url]
            if let error { meta["errorCode"] = error }
            return ["info": ["role": "user"], "parts": [["type": "file", "metadata": meta]]]
        }
        let old = message("/old/other.pdf", "attachment_read_failed")
        XCTAssertFalse(try input.verifyReceipt(["messages": [old]], completed: false))
        XCTAssertTrue(try input.verifyReceipt(["messages": [old, message(path)]], completed: true))
        XCTAssertThrowsError(try input.verifyReceipt(["messages": [message(path), old]], completed: true))
        let failed = message(path, "attachment_read_failed")
        XCTAssertThrowsError(try input.verifyReceipt(["messages": [failed]], completed: false)) { error in
            XCTAssertTrue(error.localizedDescription.contains("paper.pdf"))
            XCTAssertFalse(error.localizedDescription.contains(path))
        }
    }

    // Exercise the real pipe and session/send without Node, a desktop login or a network.
    private func turn(_ files: [PreparedAttachment], delivered: () -> Void) throws -> CLIRunResult {
        let app = folder.appendingPathComponent("MacOS/ZCode")
        let script = ZCode.script(for: app)
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        let parts = files.map { ["type": "file", "filename": $0.file.lastPathComponent] }
        let receipts = try JSONSerialization.data(withJSONObject: parts)
        let stub = #"""
        count=0
        while IFS= read -r line; do
            count=$((count + 1))
            [ "$count" -le 10 ] || exit 1
            case "$line" in
              *'"method":"session'*'/subscribe"'*) continue ;;
              *'"method":"session'*'/send"'*) printf '%s' "$line" > send.json ;;
            esac
            id=$(printf '%s' "$line" | /usr/bin/sed -n 's/.*"id":\([0-9]*\).*/\1/p')
            case "$line" in
              *'"method":"session'*'/create"'*) result='{"sessionId":"fixture-session"}' ;;
              *'"method":"session'*'/messages"'*) result='{"messages":[{"info":{"role":"user","time":{"created":1}},"parts":\#(String(decoding: receipts, as: UTF8.self))},{"info":{"role":"assistant","time":{"created":2,"completed":3}},"parts":[{"type":"text","text":"ok"}]}]}' ;;
              *) result='{}' ;;
            esac
            printf '{"id":%s,"result":%s}\n' "$id" "$result"
        done
        """#
        try Data(stub.utf8).write(to: script)
        let auth = ZCode.Auth(token: "", deviceMid: "", builtinFile: folder.appendingPathComponent("fixture.json"),
                              basedOnRevision: "fixture", modelIDs: [ZCode.defaultModel], appVersion: "4.2.0")
        return try ZCode.runTurn(inspector: FixtureInspector(), executable: app, auth: auth, prompt: "Read both", cwd: folder,
            options: CLIRunOptions(effort: "low", attachments: files), access: .readOnly,
            environment: ["HOME": folder.path], cancellation: CLIRunCancellation(), delivered: delivered,
            onUpdate: { _ in }, runtimeOverride: .init(executable: URL(fileURLWithPath: "/bin/sh"), isElectron: false))
    }

    func testTruncatedURLBeforeResultDoesNotLosePendingRequest() throws {
        let script = folder.appendingPathComponent("reply.sh")
        let stub = #"""
        while IFS= read -r request; do
            id=$(printf '%s' "$request" | /usr/bin/sed -n 's/.*"id":\([0-9]*\).*/\1/p')
            printf '{"url":\n{"id":%s,"result":{"text":"ready"}}\n' "$id"
        done
        """#
        try Data(stub.utf8).write(to: script)
        let auth = ZCode.Auth(token: "", deviceMid: "", builtinFile: folder.appendingPathComponent("fixture.json"),
                              basedOnRevision: "fixture", modelIDs: [ZCode.defaultModel], appVersion: "4.2.0")
        let server = ZCodeAppServer(runtime: .init(executable: URL(fileURLWithPath: "/bin/sh"), isElectron: false),
                                    script: script, cwd: folder, auth: auth, access: .readOnly,
                                    environment: ["HOME": folder.path])
        let cancellation = CLIRunCancellation()
        try server.start(cancellation: cancellation)
        defer { server.stop(); cancellation.detach() }
        let result = try server.request("session/messages", [:], timeout: 3)
        XCTAssertEqual(result["text"] as? String, "ready")
    }
}
