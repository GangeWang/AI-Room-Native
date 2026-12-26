#if os(Windows)
import AIROOMWindowsPDF
import Foundation
import XCTest
@testable import AIROOMCore

final class WindowsCodexPDFTests: XCTestCase {
    private let renderer = WindowsPDFRenderer()

    func testTwoDifferentPagesHaveTheExpectedJPEGDimensions() throws {
        let pdf = try AttachmentFixtures.data("two-pages.pdf")
        var images: [Data] = []
        try renderer.render(pdf, pageLimit: 2, check: {}) { page, text, jpeg in
            XCTAssertEqual(page, images.count + 1)
            XCTAssertTrue(text.isEmpty)
            XCTAssertEqual(try frame(in: jpeg), [1800, 1200])
            images.append(jpeg)
        }
        XCTAssertEqual(images.count, 2)
        XCTAssertNotEqual(images.first, images.last)
    }

    func testPageRotationIsAppliedExactlyOnce() throws {
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 480 320] /Rotate 90 /Resources << >> >>"
        ]
        var content = "%PDF-1.4\n", table = "xref\n0 4\n0000000000 65535 f \n"
        for (i, object) in objects.enumerated() {
            table += String(format: "%010d 00000 n \n", content.utf8.count)
            content += "\(i + 1) 0 obj\n\(object)\nendobj\n"
        }
        content += table + "trailer\n<< /Size 4 /Root 1 0 R >>\nstartxref\n\(content.utf8.count)\n%%EOF\n"
        var frames: [[Int]] = []
        try renderer.render(Data(content.utf8), pageLimit: 1, check: {}) { _, _, jpeg in
            frames.append(try frame(in: jpeg))
        }
        XCTAssertEqual(frames, [[1200, 1800]])
    }

    func testLockedSecondAttachmentCancelsTheWholeTurnAndCleansTheFirst() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let names = ["two-pages.pdf", "locked.pdf"]
        let documents = try names.map { name in
            let bytes = try AttachmentFixtures.data(name)
            let path = folder.appendingPathComponent(name)
            try bytes.write(to: path)
            return PreparedAttachment(attachment: try AttachmentPolicy.classify(fileName: name, data: bytes), file: path)
        }
        let turn = CodexTurnInput(renderer: renderer, files: LocalPDFPageFiles(root: folder))
        XCTAssertThrowsError(try turn.withInput(prompt: "Q", attachments: documents, check: {}) { _ in
            XCTFail("Do not send partial input")
        }) { XCTAssertEqual($0 as? PDFInputError, .locked) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), names.sorted())
    }

    func testNoPageIsDeliveredForALockedCorruptOrOverLimitDocument() throws {
        let locked = try AttachmentFixtures.data("locked.pdf")
        let twoPages = try AttachmentFixtures.data("two-pages.pdf")
        for (data, reason) in [(locked, PDFInputError.locked), (Data("%PDF-broken".utf8), .unreadable),
                               (Data(), .unreadable), (twoPages, .tooManyPages)] {
            XCTAssertThrowsError(try renderer.render(data, pageLimit: 1, check: {}) { _, _, _ in
                XCTFail("Unexpected page for \(reason)")
            }) { XCTAssertEqual($0 as? PDFInputError, reason) }
        }
    }

    func testCancellationAndReceiverErrorsStopBeforeTheNextPage() throws {
        let pdf = try AttachmentFixtures.data("two-pages.pdf")
        var delivered = 0
        XCTAssertThrowsError(try renderer.render(pdf, pageLimit: 2, check: {
            if delivered == 1 { throw CancellationError() }
        }) { _, _, _ in delivered += 1 }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(delivered, 1)
        XCTAssertThrowsError(try renderer.render(pdf, pageLimit: 2, check: {}) { _, _, _ in
            throw PDFInputError.tooLarge
        }) { XCTAssertEqual($0 as? PDFInputError, .tooLarge) }
        // A failed call must leave this thread able to open another document.
        try renderer.render(pdf, pageLimit: 2, check: {}) { _, _, _ in delivered += 1 }
        XCTAssertEqual(delivered, 3)
    }

    func testAppServerGetsTwoPageImagesAndNoOriginalPDF() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("test.pdf")
        let bytes = try AttachmentFixtures.data("two-pages.pdf")
        try bytes.write(to: source)
        let doc = PreparedAttachment(attachment: try AttachmentPolicy.classify(fileName: "test.pdf", data: bytes), file: source)
        let capture = folder.appendingPathComponent("turn.json")
        let mock = CoreTests.mockAppServer(reply: "OK").replacingOccurrences(
            of: "echo '{\"id\":3,", with: "printf '%s' \"$msg\" > '\(capture.path)'\n      echo '{\"id\":3,")
        let program = try TestProgram.install(mock, at: folder.appendingPathComponent("fixture-codex"))
        let reply = try await CLIProcessRunner(pdfRenderer: renderer).runDetailed(agent: .codex, prompt: "fixture",
            settings: NativeSettings(codexPath: program.path, workspacePath: folder.path), fallbackWorkspace: folder,
            options: CLIRunOptions(attachments: [doc]), onUpdate: { _ in })
        XCTAssertEqual(reply.text, "OK")
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: capture)) as? [String: Any])
        let params = try XCTUnwrap(wire["params"] as? [String: Any])
        let items = try XCTUnwrap(params["input"] as? [[String: String]])
        XCTAssertEqual(items.compactMap { $0["type"] }, ["text", "text", "localImage", "text", "localImage"])
        let labels = items.compactMap { $0["text"] }
        XCTAssertTrue(labels.contains { $0.contains("第 1 頁") })
        XCTAssertTrue(labels.contains { $0.contains("第 2 頁") })
        let paths = items.compactMap { $0["path"] }
        XCTAssertEqual(Set(paths).count, 2)
        XCTAssertTrue(paths.allSatisfy { $0.hasSuffix(".jpg") && !FileManager.default.fileExists(atPath: $0) })
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    // Check the size in the JPEG start-of-frame marker, not the options passed to WinRT.
    private func frame(in data: Data) throws -> [Int] {
        let bytes = [UInt8](data)
        XCTAssertEqual(Array(bytes.prefix(2)), [0xff, 0xd8])
        XCTAssertEqual(Array(bytes.suffix(2)), [0xff, 0xd9])
        func word(_ i: Int) -> Int { Int(bytes[i]) * 256 + Int(bytes[i + 1]) }
        var i = 2
        while i + 9 < bytes.count, bytes[i] == 0xff {
            if [0xc0, 0xc1, 0xc2].contains(bytes[i + 1]) { return [word(i + 7), word(i + 5)] }
            i += 2 + word(i + 2)
        }
        throw PDFInputError.unreadable
    }
}
#endif
