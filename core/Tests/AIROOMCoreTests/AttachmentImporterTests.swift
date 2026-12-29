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
        store = try LocalStateStore(root: folder.appendingPathComponent("data"), protector: BackupTestProtector(), exportCrypto: fixtureExportCrypto)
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
        XCTAssertEqual(codex.attachments.map(\.fileName), ["note.txt", "spec.pdf"])
        XCTAssertTrue(codex.problems.isEmpty)
        let storedPDF = try XCTUnwrap(codex.attachments.last)
        XCTAssertEqual(storedPDF.kind, .pdf)
        XCTAssertEqual(try store.loadAttachment(id: storedPDF.id), Data("%PDF-1.7".utf8))
        XCTAssertEqual(try store.loadAttachment(id: codex.attachments[0].id), Data("hello".utf8), "stored sealed and readable")

        let textOnly = importer.addToMessage([picture], existing: codex.attachments, executor: .deepseek)
        XCTAssertEqual(textOnly.attachments, codex.attachments, "the earlier ones stay")
        XCTAssertEqual(textOnly.problems.map(\.localizedDescription), [AttachmentError.filesNotSupported("p.png").localizedDescription])
    }

    func testDeepSeekTakesTextFilesButNeitherAPictureNorAPDF() throws {
        // The owner keeps pictures and PDFs away from DeepSeek for now: it reads them poorly.
        let note = try file("ds-note.txt", Data("hello".utf8))
        let pdf = try file("ds-spec.pdf", Data("%PDF-1.7".utf8))
        let picture = try file("ds-p.png", png)
        let result = importer.addToMessage([note, pdf, picture], existing: [], executor: .deepseek)
        XCTAssertEqual(result.attachments.map(\.fileName), ["ds-note.txt"])
        XCTAssertEqual(result.problems.map(\.localizedDescription), [AttachmentError.filesNotSupported("ds-spec.pdf").localizedDescription,
                                         AttachmentError.filesNotSupported("ds-p.png").localizedDescription])
        XCTAssertFalse(Executor.deepseek.acceptsFiles)
    }

    func testAnUnreadableFileTellsEachMemberOnlyWhatItCanTake() throws {
        let binary = try file("blob-ds.bin", Data([0, 1, 2]))
        let deepseek = importer.addToMessage([binary], existing: [], executor: .deepseek)
        XCTAssertTrue(deepseek.attachments.isEmpty)
        XCTAssertEqual(deepseek.problems.map(\.localizedDescription), ["不支援的檔案類型：blob-ds.bin（這位成員只收文字檔）"])
        let claude = importer.addToMessage([binary], existing: [], executor: .claude)
        XCTAssertTrue(claude.attachments.isEmpty)
        XCTAssertEqual(claude.problems.map(\.localizedDescription), ["不支援的檔案類型：blob-ds.bin（可附圖片、PDF 或文字檔）"])
        XCTAssertTrue(try store.attachmentIDs().isEmpty)
    }

    func testAFullMessageStopsAtTheLimitWithOneNotice() throws {
        let existing = (0..<AttachmentPolicy.maxPerMessage - 1).map {
            ChatAttachment(fileName: "f\($0).txt", kind: .text, mediaType: "text/plain", byteCount: 1)
        }
        let urls = try (0..<3).map { try file("n\($0).txt", Data("x".utf8)) }
        let result = importer.addToMessage(urls, existing: existing, executor: .claude)
        XCTAssertEqual(result.attachments.count, AttachmentPolicy.maxPerMessage)
        XCTAssertEqual(result.problems.map(\.localizedDescription), [AttachmentError.tooMany.localizedDescription])
    }

    func testRoundtableMaterialTakesTheFirstFilesUpToTheLimit() throws {
        let urls = try (0..<(AttachmentPolicy.maxPerMessage + 2)).map { try file("m\($0).txt", Data("x".utf8)) }
        let binary = try file("blob.bin", Data([0, 1, 2]))
        let result = importer.pickMaterial([binary] + urls)
        XCTAssertEqual(result.files.map(\.attachment.fileName), urls.prefix(AttachmentPolicy.maxPerMessage - 1).map(\.lastPathComponent),
                       "the bad file still takes a place")
        XCTAssertEqual(result.problems.map(\.localizedDescription), [AttachmentError.unsupported("blob.bin").localizedDescription,
                                         AttachmentError.tooMany.localizedDescription])
        XCTAssertTrue(try store.attachmentIDs().isEmpty, "picking writes nothing until a topic is opened")
    }

    func testRepeatedPicksShareOneLimitAndNeverEnterThePortableExport() throws {
        let urls = try (0...AttachmentPolicy.maxPerMessage).map { try file("note\($0).txt", Data("picked".utf8)) }
        let first = importer.pickMaterial(Array(urls.dropLast(2)))
        let last = importer.pickMaterial(Array(urls.suffix(2)), existingCount: first.files.count)
        XCTAssertEqual(first.files.count + last.files.count, AttachmentPolicy.maxPerMessage)
        XCTAssertEqual(last.files.map(\.attachment.fileName), [urls[urls.count - 2].lastPathComponent])
        XCTAssertEqual(last.problems.map(\.localizedDescription), [AttachmentError.tooMany.localizedDescription])
        XCTAssertTrue(try store.attachmentIDs().isEmpty)
        let backup = try store.exportPortable(password: "fixture-only", rounds: 10_000)
        XCTAssertTrue(try PortableExportCodec.open(backup, password: "fixture-only", using: fixtureExportCrypto).attachments.isEmpty)
    }

    func testPickerRejectsInvalidOrOversizedMaterialWithoutWritingAnything() throws {
        let binary = try file("invalid.bin", Data([0, 1, 2]))
        let large = try file("large.pdf", Data())
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: UInt64(AttachmentPolicy.maxPDFBytes + 1))
        try handle.close()
        let result = importer.pickMaterial([binary, large, folder])
        XCTAssertTrue(result.files.isEmpty)
        XCTAssertEqual(result.problems.map(\.localizedDescription), [AttachmentError.unsupported("invalid.bin").localizedDescription,
                                         AttachmentError.tooLarge("large.pdf").localizedDescription,
                                         AttachmentError.unsupported(folder.lastPathComponent).localizedDescription])
        XCTAssertTrue(try store.attachmentIDs().isEmpty)
    }

    func testEncryptionFailureOnSecondPickLeavesNoFilesOrStagedArchive() throws {
        struct RejectSecond: StateProtector {
            let protector = BackupTestProtector()
            func seal(_ data: Data) throws -> Data {
                if data == Data("Second".utf8) { throw StateProtectionError.encryptionUnavailable }
                return try protector.seal(data)
            }
            func open(_ data: Data) throws -> Data { try protector.open(data) }
        }
        let destination = try LocalStateStore(root: store.root, protector: RejectSecond())
        try destination.save(SavedState())
        let state = store.root.appendingPathComponent("state.aesgcm")
        let original = try Data(contentsOf: state)
        let files = importer.pickMaterial([try file("first.txt", Data("First".utf8)),
                                           try file("second.txt", Data("Second".utf8))]).files
        XCTAssertEqual(files.count, 2)
        XCTAssertThrowsError(try destination.save(SavedState(), adding: files)) {
            guard case StateProtectionError.encryptionUnavailable = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(try Data(contentsOf: state), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.root.path).sorted(),
                       expectedAfterMaterialLock(["state.aesgcm"]))
    }

    func testCollisionOnSecondAttachmentRollsBackOnlyNewFilesAndKeepsOriginalState() throws {
        try store.save(SavedState())
        let state = store.root.appendingPathComponent("state.aesgcm")
        let originalState = try Data(contentsOf: state)
        let first = try file("first.txt", Data("First".utf8))
        let second = try file("second.txt", Data("Second".utf8))
        let files = importer.pickMaterial([first, second]).files
        XCTAssertEqual(files.count, 2)
        let existing = try XCTUnwrap(files.last?.attachment.id)
        let original = Data("Keep existing content".utf8)
        try store.storeAttachment(original, id: existing)
        let topic = RoundtableTopic(title: "Collision", kind: .review, material: "",
                                    attachments: files.map(\.attachment), members: [.claude, .codex], lead: .claude)
        XCTAssertThrowsError(try store.save(SavedState(roundtableTopics: [topic]), adding: files))
        XCTAssertEqual(try Data(contentsOf: state), originalState)
        XCTAssertEqual(try store.attachmentIDs(), [existing])
        XCTAssertEqual(try store.loadAttachment(id: existing), original)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: store.root.path).contains { $0.hasPrefix(".material-") })
    }

    func testAMemberPictureMustBeASmallImageTheAppCanOpen() throws {
        let picture = try file("face.png", png)
        let notAnImage = try file("face.txt", Data("text".utf8))
        let huge = try file("huge.png", png + Data(count: 8 * 1_048_576))
        guard case .failure(.unreadableOrTooLarge(maxBytes: let limit)) = importer.importMemberImage(huge, decodes: { _ in true })
        else { return XCTFail("Expected an image size limit") }
        XCTAssertEqual(limit, 8 * 1_048_576)
        guard case .failure(.unsupportedImage) = importer.importMemberImage(notAnImage, decodes: { _ in true })
        else { return XCTFail("Expected an unsupported image") }
        guard case .failure(.unsupportedImage) = importer.importMemberImage(picture, decodes: { _ in false })
        else { return XCTFail("The App's decoder has the last word") }
        let stored = try importer.importMemberImage(picture, decodes: { _ in true }).get()
        XCTAssertEqual(stored.mediaType, "image/png")
        XCTAssertEqual(try store.loadAttachment(id: stored.id), png)
    }
}
