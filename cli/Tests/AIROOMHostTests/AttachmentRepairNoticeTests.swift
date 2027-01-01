import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMHostKit

@MainActor
final class AttachmentRepairNoticeTests: XCTestCase {
    private let affected = UUID(), other = UUID()
    private let picture = Data("withheld fixture picture".utf8)
    private let unaffected = Data("readable fixture".utf8)
    private enum Interrupted: Error { case copied }

    /// Capture the material directory after installation and before the
    /// state is published. The destination owns no links to the source.
    private func moved(_ store: LocalStateStore) throws {
        let root = store.root
        let original = root.appendingPathComponent("original", isDirectory: true)
        let before = try HostBench.store(original)
        try before.save(SampleTestCase.empty())
        try before.storeAttachment(picture, id: affected)
        try Data("damaged".utf8).write(to: original.appendingPathComponent("attachments/\(affected).aesgcm"))
        let attempt = try LocalStateStore(root: original, protector: PlainProtector(), publish: { source, destination in
            let stage = source.deletingLastPathComponent()
            if stage.lastPathComponent.hasPrefix(".material-") {
                try FileManager.default.copyItem(at: stage, to: root.appendingPathComponent(stage.lastPathComponent))
                throw Interrupted.copied
            }
            try FileManager.default.moveItem(at: source, to: destination)
        }, setFilePermissions: { _ in })
        let incoming = PortableExport(state: SampleTestCase.empty(), attachments: [affected.uuidString: picture])
        XCTAssertThrowsError(try attempt.importPortable(incoming)) { XCTAssertTrue($0 is Interrupted, "\($0)") }
        try store.storeAttachment(unaffected, id: other)
        let installed = original.appendingPathComponent("attachments/\(affected).aesgcm")
        // The interrupted source rolled back. The copy has the replacement.
        XCTAssertEqual(try Data(contentsOf: installed), Data("damaged".utf8))
    }

    private func open() async throws -> SettingsBench {
        var initial = SampleTestCase.empty()
        initial.settings.language = .zhTW
        return try await SettingsBench(initial, beforeOpen: { store in
            try store.storeAttachment(self.picture, id: self.affected)
            try self.moved(store)
        })
    }

    private func message(_ b: SettingsBench) async throws -> String? {
        try await b.value("attachmentRepairNotice", of: "shell") as? String
    }

    func testShellShowsRepairBeforeExportAndKeepsOtherDataReadable() async throws {
        let b = try await open()
        defer { b.remove() }
        let text = try await message(b)
        let warning = try XCTUnwrap(text)
        XCTAssertTrue(warning.contains("暫時無法開啟"))
        XCTAssertTrue(warning.contains("資料與備份"))
        XCTAssertTrue(warning.contains("完整密碼匯出檔"))
        XCTAssertTrue(warning.contains("本機備份不含附件"))
        for privateText in [b.root.path, affected.uuidString, ".material-", "withheld fixture picture"] {
            XCTAssertFalse(warning.contains(privateText))
        }
        XCTAssertEqual(b.host.storage, .saved)
        let denied = await b.refusal("attachment.read", ["id": affected.uuidString])
        XCTAssertEqual(denied, "noSuchAttachment")
        let allowed = try await b.call("attachment.read", ["id": other.uuidString]) as? String
        XCTAssertEqual(allowed, unaffected.base64EncodedString())
        try await b.call("settings.setLanguage", ["value": InterfaceLanguage.english.rawValue])
        let translated = try await message(b)
        XCTAssertTrue(try XCTUnwrap(translated).contains("complete password-protected export"))
        let backup = try await b.backUp("2026-12-31T12-00-00Z", number: 1)
        try await b.call("settings.previewBackup", ["id": backup])
        try await b.call("settings.restoreBackup", ["id": backup])
        let afterRestore = try await message(b)
        XCTAssertEqual(afterRestore, translated)
    }

    func testFailedAndCancelledImportsKeepTheWarningUntilACompleteImport() async throws {
        let b = try await open()
        defer { b.remove() }
        let initial = try await message(b)
        XCTAssertNotNil(initial)
        let password = "test-only-password"
        let url = b.root.appendingPathComponent("fixture.airoomexport")
        let input = ["path": url.path, "password": password]
        let selection = ["id": url.path]
        func preview(_ attachments: [String: Data]) async throws {
            let value = PortableExport(state: SampleTestCase.empty(), attachments: attachments)
            try PortableExportCodec.seal(value, password: password, rounds: 10_000, using: PlainExportCrypto()).write(to: url)
            try await b.call("settings.openExport", input)
        }
        try await preview([other.uuidString: unaffected])
        let failed = await b.refusal("settings.importExport", selection)
        XCTAssertEqual(failed, "failed")
        let afterFailure = try await message(b)
        XCTAssertEqual(afterFailure, initial)
        let all = [affected.uuidString: picture, other.uuidString: unaffected]
        try await preview(all)
        try b.damageSavedFile()
        try await b.call("settings.importExport", selection)
        let cancel = try await b.restoreAnswer()
        try await b.call("restoreQuestion.cancel", cancel)
        let afterCancel = try await message(b)
        XCTAssertEqual(afterCancel, initial)
        try await preview(all)
        try await b.call("settings.importExport", selection)
        let confirm = try await b.restoreAnswer()
        try await b.call("restoreQuestion.confirm", confirm)
        let cleared = try await message(b)
        XCTAssertNil(cleared)
        let restored = try await b.call("attachment.read", ["id": affected.uuidString]) as? String
        XCTAssertEqual(restored, picture.base64EncodedString())
    }

    func testOpenShellReceivesAnExplicitClearWithoutReopeningThePage() async throws {
        let b = try await open()
        defer { b.remove() }
        let client = HostClientDouble()
        let views = HostViews(output: HostOutput { try client.take($0) }, pause: .milliseconds(1))
        let stop = b.host.observeWillChange { views.changed() }
        defer { stop(); client.leave() }
        ShellPage(host: b.host).add(to: views, HostCommands())
        try views.open("shell", key: "")
        func changes() -> [Any] {
            client.views("shell").compactMap { ($0["set"] as? [String: Any])?["attachmentRepairNotice"] }
        }
        try await b.wait { changes().first is String }
        let export = PortableExport(state: SampleTestCase.empty(), attachments: [affected.uuidString: picture])
        b.host.restore(from: .portable(export))
        try await b.wait { changes().last is NSNull }
        XCTAssertEqual(changes().count, 2)
        XCTAssertEqual(client.views("shell").filter { $0["reset"] as? Bool == true }.count, 1)
    }
}
