#if os(macOS) || os(Windows)
import Foundation
import XCTest
@testable import AIROOMCore

/// Windows imported the synthetic mac-sample.airoomexport from 5c54bc3, added a message,
/// a draft and seven binary bytes, then used LocalStateStore.exportPortable at its default
/// cost. Keep the actual Windows output: generating it in the test would only test one host.
final class WindowsPortableExchangeTests: XCTestCase {
    private let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/windows-239.airoomexport")
    // The writer used composed é. The file and password are both synthetic.
    private let password = "cafe\u{301} Windows 239 樣本"
    private let macFile = "11111111-2222-3333-4444-555555555555"
    private let windowsFile = "11111111-2390-4123-8000-000000000002"
    private let bytes = Data([0, 1, 0x80, 0xff, 13, 10, 0])

    func testWindowsExportKeepsTheMacTopicAndTheWindowsReply() throws {
        let opened = try PortableExportCodec.open(Data(contentsOf: file), password: password, using: fixtureExportCrypto)
        XCTAssertEqual(opened.version, 1)
        XCTAssertEqual(opened.createdAt.timeIntervalSinceReferenceDate, 820171401.0973091, accuracy: 0.00001)
        XCTAssertEqual(opened.state.settings.userName, "合成使用者")
        XCTAssertEqual(opened.state.conversations.map(\.title), ["樣本話題"])
        let topic = try XCTUnwrap(opened.state.conversations.first)
        XCTAssertEqual(topic.id.uuidString, "188078B7-DA82-4A22-8338-0039245BABC3")
        XCTAssertEqual(topic.messages.count, 2)
        let reply = try XCTUnwrap(topic.messages.last)
        XCTAssertEqual(reply.id.uuidString, "11111111-2390-4123-8000-000000000001")
        XCTAssertEqual(reply.role, .user)
        XCTAssertEqual(reply.body, "來自 Windows 🪟\n第二行 café")
        XCTAssertEqual(reply.createdAt, Date(timeIntervalSinceReferenceDate: 876543210.125))
        XCTAssertEqual(topic.draft, "下次回來繼續")
        XCTAssertEqual(opened.attachments, [macFile: Data("附件內容".utf8), windowsFile: bytes])
        XCTAssertFalse(opened.state.liveStage.vtsEnabled)
        XCTAssertFalse(opened.state.liveStage.obs.enabled)
        XCTAssertTrue(opened.state.liveStage.obs.password.isEmpty)
    }

    func testImportBacksUpTheDestinationAndDoesNotAdoptTheWindowsFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-239-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Only the destination's device key is a test double. The export uses the platform reader.
        let store = try LocalStateStore(root: root, protector: BackupTestProtector(), exportCrypto: fixtureExportCrypto)
        var prior = SavedState(members: [], rooms: [])
        prior.settings.userName = "匯入前"
        try store.save(prior)
        let preview = try store.openPortable(file, password: password)
        XCTAssertEqual(preview.state.settings.workspacePath, #"Z:\AIROOM-239-SYNTHETIC\test-root"#)
        XCTAssertEqual(try store.load(), prior)
        XCTAssertTrue(store.backups().filter(\.beforeRestore).isEmpty)

        let imported = try store.importPortable(preview)
        XCTAssertTrue(imported.machineSettings.isEmpty)
        XCTAssertEqual(imported.conversations, preview.state.conversations)
        XCTAssertEqual(try store.load(), imported)
        XCTAssertEqual(try store.loadAttachment(id: XCTUnwrap(UUID(uuidString: macFile))), Data("附件內容".utf8))
        XCTAssertEqual(try store.loadAttachment(id: XCTUnwrap(UUID(uuidString: windowsFile))), bytes)

        let backups = store.backups().filter(\.beforeRestore)
        XCTAssertEqual(backups.count, 1)
        let backup = try XCTUnwrap(backups.first)
        XCTAssertEqual(try store.restore(from: backup.url), prior)
        XCTAssertEqual(try store.load(), prior)
    }
}
#endif
