import Foundation
import XCTest
@testable import AIROOMCore

/// Picked files going into the sealed attachment store, with a test key.
final class AttachmentImporterTests: XCTestCase {
    private var folder: URL!
    private var store: LocalStateStore!
    private var importer: AttachmentImporter!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-import-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = try LocalStateStore(root: folder.appendingPathComponent("data"), protector: BackupTestProtector())
        importer = AttachmentImporter(persistence: store)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func file(_ name: String, _ data: Data) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    /// The smallest bytes GeneratedImages.imageType accepts as PNG.
    private var png: Data { Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13]) + Data("IHDR".utf8) + Data(count: 8) }

    func testAMessageTakesWhatTheProgramCanReadAndSaysWhyTheRestWasLeftOut() throws {
        let note = try file("note.txt", Data("hello".utf8))
        let pdf = try file("spec.pdf", Data("%PDF-1.7".utf8))
        let picture = try file("p.png", png)
        let codex = importer.addToMessage([note, pdf], existing: [], executor: .codex)
        XCTAssertEqual(codex.attachments.map(\.fileName), ["note.txt"])
        XCTAssertEqual(codex.problems, [AttachmentError.pdfNotSupported("spec.pdf").localizedDescription])
        XCTAssertEqual(try store.loadAttachment(id: codex.attachments[0].id), Data("hello".utf8), "stored sealed and readable")

        let textOnly = importer.addToMessage([picture], existing: codex.attachments, executor: .deepseek)
        XCTAssertEqual(textOnly.attachments.count, 1, "the earlier ones stay")
        XCTAssertEqual(textOnly.problems, [AttachmentError.filesNotSupported("p.png").localizedDescription])
    }

    func testAFullMessageStopsAtTheLimitWithOneNotice() throws {
        let existing = (0..<AttachmentPolicy.maxPerMessage - 1).map {
            ChatAttachment(fileName: "f\($0).txt", kind: .text, mediaType: "text/plain", byteCount: 1)
        }
        let urls = try (0..<3).map { try file("n\($0).txt", Data("x".utf8)) }
        let result = importer.addToMessage(urls, existing: existing, executor: .claude)
        XCTAssertEqual(result.attachments.count, AttachmentPolicy.maxPerMessage)
        XCTAssertEqual(result.problems, [AttachmentError.tooMany.localizedDescription])
    }

    func testRoundtableMaterialTakesTheFirstFilesUpToTheLimit() throws {
        let urls = try (0..<(AttachmentPolicy.maxPerMessage + 2)).map { try file("m\($0).txt", Data("x".utf8)) }
        let binary = try file("blob.bin", Data([0, 1, 2]))
        let result = importer.importMaterial([binary] + urls)
        XCTAssertEqual(result.attachments.count, AttachmentPolicy.maxPerMessage - 1, "the bad file still takes a place")
        XCTAssertEqual(result.problems, [AttachmentError.unsupported("blob.bin").localizedDescription])
    }

    func testAMemberPictureMustBeASmallImageTheAppCanOpen() throws {
        let picture = try file("face.png", png)
        let notAnImage = try file("face.txt", Data("text".utf8))
        let huge = try file("huge.png", png + Data(count: 8 * 1_048_576))
        let tooBig = LocalizedUI.text("圖片需在 8 MB 以內。", language: .english)
        let unsupported = LocalizedUI.text("只支援 PNG、JPG 或 WebP 圖片。", language: .english)
        XCTAssertEqual(importer.importMemberImage(huge, language: .english, decodes: { _ in true }),
                       .failure(AttachmentImportFailure(message: tooBig)))
        XCTAssertEqual(importer.importMemberImage(notAnImage, language: .english, decodes: { _ in true }),
                       .failure(AttachmentImportFailure(message: unsupported)))
        XCTAssertEqual(importer.importMemberImage(picture, language: .english, decodes: { _ in false }),
                       .failure(AttachmentImportFailure(message: unsupported)), "the App's decoder has the last word")
        let stored = try importer.importMemberImage(picture, language: .english, decodes: { _ in true }).get()
        XCTAssertEqual(stored.mediaType, "image/png")
        XCTAssertEqual(try store.loadAttachment(id: stored.id), png)
    }
}
