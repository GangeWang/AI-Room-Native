import Foundation
import XCTest
@testable import AIROOMCore
#if os(macOS)
import AIROOMApplePDF
import CoreGraphics
import ImageIO
#endif

final class CodexPDFTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-fixture-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func file(_ bytes: Data, name: String = "test.pdf") throws -> PreparedAttachment {
        let url = folder.appendingPathComponent(name)
        try bytes.write(to: url)
        return PreparedAttachment(attachment: try AttachmentPolicy.classify(fileName: name, data: bytes), file: url)
    }

    private func scratch() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("airoom-pdf-") }
    }

    #if os(macOS)
    func testRendersAllPagesInOrderKeepsOtherImagesAndRemovesOnlyGeneratedFiles() throws {
        let pdf = try file(AttachmentFixtures.data("two-pages.pdf"))
        let image = try file(Data([1]), name: "before.png")
        let input = CodexTurnInput(renderer: ApplePDFRenderer(), files: LocalPDFPageFiles(root: folder))
        try input.withInput(prompt: "question", attachments: [image, pdf], check: {}) { items in
            XCTAssertEqual(items.compactMap { $0["type"] }, ["text", "localImage", "text", "localImage", "text", "localImage"])
            guard items.count == 6 else { return }
            XCTAssertEqual(items[0]["text"], "question")
            XCTAssertEqual(items[1]["path"], image.file.path)
            XCTAssertTrue(try XCTUnwrap(items[2]["text"]).contains("TULIP-431"))
            XCTAssertTrue(try XCTUnwrap(items[4]["text"]).contains("第 2 頁"))
            let paths = items.compactMap { $0["path"] }.dropFirst()
            XCTAssertEqual(Set(paths).count, 2)
            for path in paths {
                let fileURL = URL(fileURLWithPath: path)
                let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.deletingLastPathComponent().path)
                XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o700)
                let source = try XCTUnwrap(CGImageSourceCreateWithURL(fileURL as CFURL, nil))
                let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
                XCTAssertEqual(decoded.width, 1800)
                XCTAssertEqual(decoded.height, 1200)
            }
        }
        XCTAssertEqual(try scratch(), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: pdf.file.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: image.file.path))
    }

    func testCorruptAndLockedDocumentsStopTheWholeRequest() throws {
        let input = CodexTurnInput(renderer: ApplePDFRenderer(), files: LocalPDFPageFiles(root: folder))
        for (data, reason) in [(Data("%PDF-broken".utf8), PDFInputError.unreadable), (try AttachmentFixtures.data("locked.pdf"), .locked)] {
            if reason == .locked {
                let source = try XCTUnwrap(CGDataProvider(data: data as CFData))
                let doc = try XCTUnwrap(CGPDFDocument(source))
                XCTAssertTrue(doc.isEncrypted && !doc.isUnlocked, "The test requires a password-protected document")
            }
            let docs = [try file(AttachmentFixtures.data("two-pages.pdf"), name: "good.pdf"), try file(data)]
            XCTAssertThrowsError(try input.withInput(prompt: "Q", attachments: docs, check: {}) { _ in
                XCTFail("Must not send a partial request for \(reason)")
            }) { XCTAssertEqual($0 as? PDFInputError, reason) }
            XCTAssertEqual(try scratch(), [])
        }
    }
    #endif

    func testCumulativeLimitAndCleanupOnFailureAndCancellation() throws {
        struct Pages: PDFPageRendering {
            func render(_ data: Data, pageLimit: Int, check: () throws -> Void,
                        receive: (Int, String, Data) throws -> Void) throws {
                for number in 1...(CodexTurnInput.pageLimit / 2 + 1) {
                    try check()
                    try receive(number, "sample", Data([1]))
                }
            }
        }
        let input = CodexTurnInput(renderer: Pages(), files: LocalPDFPageFiles(root: folder))
        let pdf = try file(Data([1]))
        XCTAssertThrowsError(try input.withInput(prompt: "Q", attachments: [pdf, pdf], check: {}) { _ in XCTFail() }) {
            XCTAssertEqual($0 as? PDFInputError, .tooManyPages)
        }
        XCTAssertEqual(try scratch(), [])
        var checks = 0
        XCTAssertThrowsError(try input.withInput(prompt: "Q", attachments: [pdf], check: {
            checks += 1
            if checks == 5 { throw CancellationError() }
        }) { _ in XCTFail() }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try scratch(), [])
        XCTAssertThrowsError(try input.withInput(prompt: "Q", attachments: [pdf], check: {}) { _ in
            throw NativeCLIError.cancelled
        })
        XCTAssertEqual(try scratch(), [])
    }

    #if os(macOS)
    func testRealRunnerSendsTwoImagesAndTextThroughTheAppServerProtocol() async throws {
        let doc = try file(AttachmentFixtures.data("two-pages.pdf"))
        let script = folder.appendingPathComponent("codex")
        let capture = folder.appendingPathComponent("turn.json")
        let mock = CoreTests.mockAppServer(reply: "OK").replacingOccurrences(
            of: "echo '{\"id\":3,", with: "printf '%s' \"$msg\" > '\(capture.path)'\n      echo '{\"id\":3,")
        try Data(mock.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let reply = try await CLIProcessRunner().runDetailed(agent: .codex, prompt: "fixture",
            settings: NativeSettings(codexPath: script.path, workspacePath: folder.path), fallbackWorkspace: folder,
            options: CLIRunOptions(attachments: [doc]), onUpdate: { _ in })
        XCTAssertEqual(reply.text, "OK")
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: capture)) as? [String: Any])
        let params = try XCTUnwrap(wire["params"] as? [String: Any])
        let items = try XCTUnwrap(params["input"] as? [[String: String]])
        XCTAssertEqual(items.compactMap { $0["type"] }, ["text", "text", "localImage", "text", "localImage"])
        XCTAssertTrue(items.contains { $0["text"]?.contains("TULIP-431") == true })
        let paths = items.compactMap { $0["path"] }
        XCTAssertEqual(paths.count, 2)
        XCTAssertTrue(paths.allSatisfy { $0.hasSuffix(".jpg") && !FileManager.default.fileExists(atPath: $0) })
    }
    #endif

    @MainActor
    func testDeskForwardsTheCurrentPDFButDoesNotRetryItOnAnUnrelatedQuestion() async throws {
        let card = MemberCard(agent: .make(), executor: .codex)
        let id = card.agent
        let state = try SealedState(SavedState(conversations: [Conversation(agent: id)], members: [card]), root: folder)
        let store = try XCTUnwrap(state.persistence)
        let doc = try file(AttachmentFixtures.data("two-pages.pdf"))
        let imported = AttachmentImporter(persistence: store).addToMessage([doc.file], existing: [], executor: .codex)
        XCTAssertEqual(imported.attachments.count, 1)
        let runner = ScriptedRunner()
        let activity = ActivityState()
        let desk = try DeskWorkspace(root: folder.appendingPathComponent("desk"), trashSnapshot: { $0 })
        let engine = DeskEngine(state: state, services: DeskServices(runner: runner, workspace: folder, activity: activity,
                                                                     report: { _ in }, notify: { _, _ in }), deskWorkspace: desk)
        XCTAssertTrue(engine.submit("Read this", attachments: imported.attachments, to: id))
        for _ in 0..<500 where !activity.isDeskIdle(id) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(activity.isDeskIdle(id))
        let first = try XCTUnwrap(runner.requests.first)
        XCTAssertEqual(first.options.attachments.map(\.attachment), imported.attachments)
        XCTAssertEqual(state.archive.conversations.first?.messages.first?.attachments, imported.attachments)
        XCTAssertTrue(engine.submit("Unrelated", attachments: [], to: id))
        for _ in 0..<500 where !activity.isDeskIdle(id) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(runner.requests.count, 2)
        XCTAssertTrue(try XCTUnwrap(runner.requests.last).options.attachments.isEmpty)
    }

    @MainActor
    func testRoundtableSharesTheOriginalWithCodexAndClaudeOnlyWhenSupported() async throws {
        let textOnly = MemberCard(agent: .make(), executor: .deepseek)
        let cards = [MemberCard(agent: .codex), MemberCard(agent: .claude), textOnly]
        let state = try SealedState(SavedState(members: cards), root: folder)
        let runner = ScriptedRunner()
        let activity = ActivityState()
        let engine = RoundtableEngine(state: state, deliberation: RecordingDeliberation(),
            services: RoundtableServices(runner: runner, workspace: folder, activity: activity))
        let pdf = try file(AttachmentFixtures.data("two-pages.pdf"))
        let picks = AttachmentImporter(persistence: try XCTUnwrap(state.persistence)).pickMaterial([pdf.file])
        let original = try XCTUnwrap(picks.files.first?.attachment)
        _ = try XCTUnwrap(engine.open(title: "Fixture", kind: .review, material: "Read",
                                      attachments: [], members: cards.map(\.agent), lead: .codex,
                                      peerReview: false, pickedFiles: picks.files))
        for _ in 0..<500 where activity.roundtableRunning { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(activity.roundtableRunning)
        XCTAssertEqual(Set(runner.requests.map(\.agent)), Set(cards.map(\.agent)))
        for request in runner.requests {
            XCTAssertEqual(request.options.attachments.map(\.attachment), request.agent == textOnly.agent ? [] : [original])
        }
    }

    @MainActor
    func testRoundtableTellsOnlyTheTextOnlyMemberAboutTheFilesItCannotSee() async throws {
        let textOnly = MemberCard(agent: .make(), executor: .deepseek)
        let cards = [MemberCard(agent: .codex), MemberCard(agent: .claude), textOnly]
        let state = try SealedState(SavedState(members: cards), root: folder)
        let runner = ScriptedRunner()
        let activity = ActivityState()
        let engine = RoundtableEngine(state: state, deliberation: RecordingDeliberation(),
            services: RoundtableServices(runner: runner, workspace: folder, activity: activity))
        let pdf = try file(AttachmentFixtures.data("two-pages.pdf"), name: "withheld.pdf")
        let picks = AttachmentImporter(persistence: try XCTUnwrap(state.persistence)).pickMaterial([pdf.file])
        _ = try XCTUnwrap(engine.open(title: "Fixture", kind: .review, material: "Read",
                                      attachments: [], members: cards.map(\.agent), lead: .codex,
                                      peerReview: false, pickedFiles: picks.files))
        for _ in 0..<500 where activity.roundtableRunning { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(activity.roundtableRunning)
        XCTAssertEqual(runner.requests.count, cards.count)
        for request in runner.requests {
            let told = request.prompt.contains("主人另外附了 1 個圖片或 PDF：「withheld.pdf」。你的程式讀不到圖片和 PDF")
            XCTAssertEqual(told, request.agent == textOnly.agent, "only the member who gets no files is told about them")
            XCTAssertEqual(request.options.attachments.isEmpty, request.agent == textOnly.agent)
        }
    }

    #if os(macOS)
    func testPDFLimitIsSharedAndTextBudgetNeverDropsPageImages() throws {
        let first = try file(AttachmentFixtures.data("two-pages.pdf"), name: "one.pdf")
        let second = try file(AttachmentFixtures.data("two-pages.pdf"), name: "two.pdf")
        let input = CodexTurnInput(renderer: ApplePDFRenderer(), files: LocalPDFPageFiles(root: folder))
        try input.withInput(prompt: String(repeating: "Q", count: 30_000), attachments: [first, second], check: {}) { items in
            let labels = items.dropFirst().compactMap { $0["text"] }
            XCTAssertFalse(labels.joined().contains("TULIP-431"))
            XCTAssertEqual(labels.filter { $0.contains("one.pdf") }.count, 2)
            XCTAssertEqual(labels.filter { $0.contains("two.pdf") }.count, 2)
            XCTAssertEqual(Set(items.compactMap { $0["path"] }).count, 4)
        }
        XCTAssertThrowsError(try ApplePDFRenderer().render(try AttachmentFixtures.data("two-pages.pdf"), pageLimit: 1, check: {}) {
            _, _, _ in XCTFail("Do not render only the beginning of an oversized document")
        }) { XCTAssertEqual($0 as? PDFInputError, .tooManyPages) }
        XCTAssertEqual(try scratch(), [])
    }
    #endif

    func testSensitivePageTextIsCheckedEvenWhenThePromptHasNoTextBudgetLeft() throws {
        struct SensitivePage: PDFPageRendering {
            func render(_ data: Data, pageLimit: Int, check: () throws -> Void,
                        receive: (Int, String, Data) throws -> Void) throws {
                let fixture = "sk-ant-" + String(repeating: "a", count: 36)
                try receive(1, "fixture \(fixture)", Data([1]))
            }
        }
        let input = CodexTurnInput(renderer: SensitivePage(), files: LocalPDFPageFiles(root: folder))
        let pdf = try file(Data([1]))
        XCTAssertThrowsError(try input.withInput(prompt: String(repeating: "Q", count: 30_000),
                                                 attachments: [pdf], check: {}) { _ in XCTFail() }) {
            guard case PrivacyError.sensitivePrompt = $0 else { return XCTFail("Unexpected error \($0)") }
        }
        XCTAssertEqual(try scratch(), [])
    }

    private struct FakeFiles: PDFPageFiles {
        enum Failure: Error, CaseIterable { case create, read, secondWrite, remove }
        let failure: Failure
        let cleaned: XCTestExpectation
        let scratch = URL(fileURLWithPath: "/fixture/turn", isDirectory: true)

        func createDirectory() throws -> URL {
            if failure == .create { throw failure }
            return scratch
        }

        func readSource(_ url: URL) throws -> Data {
            XCTAssertEqual(url.lastPathComponent, "pages.pdf")
            if failure == .read { throw failure }
            return Data([1])
        }

        func writePage(_ data: Data, to url: URL) throws {
            XCTAssertEqual(url.deletingLastPathComponent().path, scratch.path)
            if failure == .secondWrite && url.lastPathComponent == "2.jpg" { throw failure }
        }

        func removeDirectory(_ url: URL) throws {
            XCTAssertEqual(url, scratch)
            cleaned.fulfill()
            if failure == .remove { throw failure }
        }
    }

    func testFileErrorsDoNotSendPartialPagesOrTurnAnAnsweredRequestIntoARetry() throws {
        struct TwoPages: PDFPageRendering {
            func render(_ data: Data, pageLimit: Int, check: () throws -> Void,
                        receive: (Int, String, Data) throws -> Void) throws {
                try receive(1, "", Data([1]))
                try receive(2, "", Data([2]))
            }
        }
        let doc = PreparedAttachment(attachment: try AttachmentPolicy.classify(fileName: "pages.pdf", data: Data([1])),
                                     file: URL(fileURLWithPath: "/fixture/pages.pdf"))
        for failure in FakeFiles.Failure.allCases {
            let cleanup = expectation(description: "cleanup \(failure)")
            cleanup.isInverted = failure == .create
            let files = FakeFiles(failure: failure, cleaned: cleanup)
            let input = CodexTurnInput(renderer: TwoPages(), files: files)
            if failure == .remove {
                let reply = try input.withInput(prompt: "Q", attachments: [doc], check: {}) { items in
                    XCTAssertEqual(items.compactMap { $0["path"] }.count, 2)
                    return "already delivered"
                }
                XCTAssertEqual(reply, "already delivered")
            } else {
                XCTAssertThrowsError(try input.withInput(prompt: "Q", attachments: [doc], check: {}) { _ in
                    XCTFail("Should stop before the server is called")
                }) { XCTAssertEqual($0 as? FakeFiles.Failure, failure) }
            }
            wait(for: [cleanup], timeout: 0.05)
        }
    }
}
