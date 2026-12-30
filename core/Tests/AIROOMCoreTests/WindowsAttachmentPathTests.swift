#if os(Windows)
import AIROOMFiles
import AIROOMWindowsPDF
import Foundation
import XCTest
@testable import AIROOMCore

final class WindowsAttachmentPathTests: XCTestCase {
    private let disk = TransactionFiles()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("files-\(UUID())", isDirectory: true)
    private let password = "test export only"

    override func setUpWithError() throws { try disk.createPrivateDirectory(root) }
    override func tearDownWithError() throws { try disk.removeDirectory(root) }

    private func folder(units: Int) throws -> URL {
        let prefix = "資料+🍵-" + String(UUID().uuidString.prefix(8))
        let count = units - root.path.utf16.count - prefix.utf16.count - 1
        guard count >= 0, count + prefix.utf16.count < 256 else { throw CocoaError(.fileWriteInvalidFileName) }
        let result = root.appendingPathComponent(prefix + String(repeating: "p", count: count), isDirectory: true)
        try disk.createPrivateDirectory(result)
        XCTAssertEqual(result.path.utf16.count, units)
        return result
    }

    private func file(_ name: String, units: Int) throws -> URL {
        let url = try folder(units: units - name.utf16.count - 1).appendingPathComponent(name, isDirectory: false)
        XCTAssertEqual(url.path.utf16.count, units)
        return url
    }

    private var sample: [(String, Data)] {
        [("檔案_長度,測試.txt", Data("茶歇室+desk / content 1234567".utf8)),
         ("圖+片.png", Data([137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13]) + Data("IHDR".utf8) + Data(count: 8)),
         ("簡報.pdf", Data("%PDF-1.7\n%%EOF".utf8))]
    }

    func testOrdinaryAndPickerNamesReadTheSameBytesForDeskAndMaterials() throws {
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        let importer = AttachmentImporter(persistence: store)
        for limit in [259, 260, 300] {
            let paths = try sample.map { name, data in
                let url = try file(name, units: limit)
                try disk.writeNew(data, to: url)
                return url
            }
            let picked = paths.map { URL(fileURLWithPath: "//?/" + $0.path, isDirectory: false) }
            for files in [paths, picked] {
                let message = importer.addToMessage(files, existing: [], executor: .claude)
                XCTAssertTrue(message.problems.isEmpty, "\(limit) \(message.problems)")
                XCTAssertEqual(message.attachments.map(\.fileName), sample.map(\.0))
                XCTAssertEqual(try message.attachments.map { try store.loadAttachment(id: $0.id) }, sample.map(\.1))
                let materials = importer.pickMaterial(files)
                XCTAssertTrue(materials.problems.isEmpty)
                XCTAssertEqual(materials.files.map(\.data), sample.map(\.1))
                let avatar = try importer.importMemberImage(files[1]) { $0 == self.sample[1].1 }.get()
                XCTAssertEqual(try store.loadAttachment(id: avatar.id), sample[1].1)
                let textOnly = importer.addToMessage(files, existing: [], executor: .deepseek)
                XCTAssertEqual(textOnly.attachments.map(\.kind), [.text])
                XCTAssertEqual(textOnly.problems.count, 2)
            }
        }
    }

    func testDeepVaultSurvivesReopenExportImportAndPreparationWithoutPlaintext() throws {
        let data = try folder(units: 263)
        let original = try LocalStateStore(root: data, protector: BackupTestProtector())
        let urls = try sample.map { name, bytes in
            let url = root.appendingPathComponent(name)
            try disk.writeNew(bytes, to: url)
            return url
        }
        let picked = AttachmentImporter(persistence: original).pickMaterial(urls)
        XCTAssertTrue(picked.problems.isEmpty)
        XCTAssertEqual(picked.files.count, 3)
        var archive = SavedState()
        archive.settings.userName = "匯出長路徑"
        try original.save(archive, adding: picked.files)
        let store = try LocalStateStore(root: data, protector: BackupTestProtector())
        XCTAssertEqual(try store.load().settings.userName, archive.settings.userName)
        let items = picked.files.map(\.attachment)
        XCTAssertEqual(Set(try store.attachmentIDs()), Set(items.map(\.id)))
        for size in [259, 260, 300] {
            let url = try file("匯出+.airoomexport", units: size)
            try store.exportPortable(to: url, password: password, rounds: 10_000)
            let opened = try store.openPortable(url, password: password)
            XCTAssertEqual(opened.attachments.count, 3)
            XCTAssertEqual(items.map { opened.attachments[$0.id.uuidString] }, sample.map { Optional($0.1) })
            let pickerURL = URL(fileURLWithPath: "//?/" + url.path, isDirectory: false)
            XCTAssertEqual(try store.openPortable(pickerURL, password: password), opened)
            let other = try LocalStateStore(root: folder(units: 261), protector: BackupTestProtector())
            _ = try other.importPortable(opened)
            XCTAssertEqual(try items.map { try other.loadAttachment(id: $0.id) }, sample.map(\.1))
            let scratch = try folder(units: size)
            let batch = try AttachmentPreparation.prepare(items, from: other, temporary: scratch)
            defer { AttachmentPreparation.removeScratch(batch.scratch) }
            XCTAssertTrue(batch.inline.contains("茶歇室+desk"))
            XCTAssertEqual(try batch.files.map { try disk.read($0.file) }, Array(sample.dropFirst()).map(\.1))
            AttachmentPreparation.removeScratch(batch.scratch)
            XCTAssertTrue(try disk.children(of: scratch).isEmpty)
            let missing = ChatAttachment(fileName: "missing.pdf", kind: .pdf, mediaType: "application/pdf", byteCount: 10)
            XCTAssertThrowsError(try AttachmentPreparation.prepare(items + [missing], from: other, temporary: scratch))
            XCTAssertTrue(try disk.children(of: scratch).isEmpty)
        }
    }

    private func storeImageAndPDF(in store: LocalStateStore) throws -> [ChatAttachment] {
        try ["chart.png", "two-pages.pdf"].map { name in
            let data = try AttachmentFixtures.data(name)
            let item = try AttachmentPolicy.classify(fileName: name, data: data)
            try store.storeAttachment(data, id: item.id)
            return item
        }
    }

    func testAntigravityGetsOrdinaryFolderAndFileNamesAcrossLongTempBoundaries() throws {
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        let items = try storeImageAndPDF(in: store)
        let suffix = "/airoom-attachments-\(UUID())/0-\(UUID()).png"
        for length in [247, 248, 259, 260, 300] {
            let temp = try folder(units: length - suffix.utf16.count)
            let batch = try AttachmentPreparation.prepare(items, from: store, temporary: temp)
            defer { AttachmentPreparation.removeScratch(batch.scratch) }
            let folder = try XCTUnwrap(batch.scratch)
            XCTAssertEqual(folder.deletingLastPathComponent().path, temp.path)
            let args = Antigravity.arguments(access: .readOnly, options: CLIRunOptions(attachments: batch.files))
            let added = try XCTUnwrap(args.firstIndex(of: "--add-dir"))
            XCTAssertEqual(args.filter { $0 == "--add-dir" }.count, 1)
            XCTAssertEqual(args.dropFirst(added + 1).first, folder.path)

            let line = try Antigravity.userMessage(prompt: "read", attachments: batch.files)
            let request = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
            let message = try XCTUnwrap((request["message"] as? [String: Any])?["content"] as? String)
            XCTAssertEqual(batch.files.map(\.attachment), items)
            for item in batch.files {
                XCTAssertEqual(item.file.path.utf16.count, length)
                XCTAssertEqual(item.file.deletingLastPathComponent().path, folder.path)
                let kind = item.attachment.kind == .pdf ? "PDF" : "image"
                XCTAssertTrue(message.contains("- \"\(item.attachment.fileName)\" (\(kind)): \(item.file.path)"))
                XCTAssertEqual(try disk.read(item.file), try AttachmentFixtures.data(item.attachment.fileName))
            }
        }
    }

    func testDeepTemporaryFilesStayReadableForClaudeCodexAndZCode() throws {
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        let items = try storeImageAndPDF(in: store)
        let temp = try folder(units: 300)
        let batch = try AttachmentPreparation.prepare(items, from: store, temporary: FileAccessPath.url(temp))
        defer { AttachmentPreparation.removeScratch(batch.scratch) }
        let paths = batch.files.map(\.file.path)
        XCTAssertEqual(paths.count, 2)
        XCTAssertTrue(paths.allSatisfy { $0.hasPrefix(temp.path + "/airoom-attachments-") })

        let line = try ClaudeStreamInput.userMessage(prompt: "read", attachments: batch.files)
        let message = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
        let blocks = try XCTUnwrap((message["message"] as? [String: Any])?["content"] as? [[String: Any]])
        XCTAssertEqual(blocks.compactMap { $0["type"] as? String }, ["image", "document", "text"])
        XCTAssertEqual(blocks.compactMap { ($0["source"] as? [String: Any])?["data"] as? String },
                       try items.map { try AttachmentFixtures.data($0.fileName).base64EncodedString() })

        let zcode = try ZCodeTurnInput(attachments: batch.files, inspector: FixtureInspector(), check: {})
        let params = zcode.parameters(sessionID: "test", prompt: "read")
        let files = try XCTUnwrap(params["attachments"] as? [[String: Any]])
        XCTAssertEqual(files.compactMap { $0["localPath"] as? String }, paths)

        let image = try XCTUnwrap(batch.files.first)
        try CodexTurnInput(renderer: UnexpectedPDFRenderer()).withInput(prompt: "read", attachments: [image], check: {}) { parts in
            XCTAssertEqual(parts.compactMap { $0["path"] }, [image.file.path])
        }
    }

    func testLongReferenceAndCodexPageFilesAreReadableAndCleaned() throws {
        for length in [260, 300] {
            let png = try file("參考圖.png", units: length)
            let bytes = sample[1].1
            try disk.writeNew(bytes, to: png)
            XCTAssertEqual(try MediaFiles.readReference(png, maximumBytes: bytes.count), .bytes(bytes))
            XCTAssertEqual(try MediaFiles.readReference(png, maximumBytes: bytes.count - 1), .tooLarge)
            XCTAssertEqual(MediaFiles.readGenerated(png, maximumBytes: bytes.count), .bytes(bytes))
            XCTAssertEqual(try MediaFiles.readAttachment(png, maximumBytes: bytes.count), bytes)
            let temp = try folder(units: length)
            let input = CodexTurnInput(renderer: WindowsPDFRenderer(), files: LocalPDFPageFiles(root: temp))
            let source = try file("雙頁.pdf", units: length)
            let pdf = try AttachmentFixtures.data("two-pages.pdf")
            try disk.writeNew(pdf, to: source)
            let metadata = ChatAttachment(fileName: "雙頁.pdf", kind: .pdf, mediaType: "application/pdf", byteCount: pdf.count)
            let item = PreparedAttachment(attachment: metadata, file: source)
            try input.withInput(prompt: "read", attachments: [item], check: {}) { parts in
                let images = parts.filter { $0["type"] == "localImage" }.compactMap { $0["path"] }
                XCTAssertEqual(images.count, 2)
                for path in images {
                    let page = URL(fileURLWithPath: path, isDirectory: false)
                    XCTAssertTrue(path.hasPrefix(temp.path + "/airoom-pdf-"))
                    XCTAssertTrue(try disk.read(page).starts(with: [0xff, 0xd8]))
                }
            }
            XCTAssertTrue(try disk.children(of: temp).isEmpty)
            XCTAssertEqual(try disk.read(source), pdf)
        }
    }

    func testPickerPathCannotTurnIntoADeviceOrAnAmbiguousFilename() throws {
        for path in ["//?/GLOBALROOT/Device/test", "//./NUL", "//?/C:/data/../file", "//?/C:/data/file:stream",
                     "//?/C:/data//child", "//?/C:/data/CON.txt", "//?/C:/data/trailing.", "//?/UNC/server"] {
            XCTAssertThrowsError(try FileAccessPath.url(URL(fileURLWithPath: path, isDirectory: false)), path)
        }
        let share = URL(fileURLWithPath: "//?/UNC/server/share/folder/file.txt", isDirectory: false)
        XCTAssertEqual(try FileAccessPath.ordinary(share).path, "//server/share/folder/file.txt")
    }

    func testDeniedListingCannotReplaceThePreviousPortableExport() throws {
        let store = try LocalStateStore(root: folder(units: 263), protector: BackupTestProtector())
        let id = UUID(), bytes = Data("preserve".utf8)
        try store.storeAttachment(bytes, id: id)
        let target = try file("保留.airoomexport", units: 300)
        try store.exportPortable(to: target, password: password, rounds: 10_000)
        let before = try disk.read(target)
        let directory = store.root.appendingPathComponent("attachments", isDirectory: true)
        let original = try WindowsFileFixture.rules(of: directory)
        do {
            try WindowsFileFixture.setRules("D:P(D;;0x1;;;WD)(A;;FA;;;OW)", on: directory)
            defer { try? WindowsFileFixture.setRules(original, on: directory) }
            XCTAssertThrowsError(try disk.children(of: directory))
            XCTAssertThrowsError(try store.exportPortable(to: target, password: password, rounds: 10_000))
            XCTAssertEqual(try disk.read(target), before)
        }
        XCTAssertEqual(try store.openPortable(target, password: password).attachments[id.uuidString], bytes)
        XCTAssertEqual(try store.loadAttachment(id: id), bytes)
    }
}
#endif
