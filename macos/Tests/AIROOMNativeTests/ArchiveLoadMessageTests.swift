import AIROOMAppleStorage
import AIROOMCore
import CryptoKit
import Foundation
import XCTest
@testable import AIROOMNative

/// Exercise the startup outlet and real file protector with in-memory keys.
/// These tests never read, write or replace the user's keychain or archive.
@MainActor
final class ArchiveLoadMessageTests: XCTestCase {
    private enum Fixture: CaseIterable {
        case wrongKey, damagedHeader, truncated, damagedPayload, unknownStep, unreadableJSON, legacyJSON
    }

    private func check(_ fixture: Fixture, language: InterfaceLanguage) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("archive-message-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let original = SymmetricKey(size: .bits256), other = SymmetricKey(size: .bits256)
        let protector = KeychainStateProtector { original }
        let disk = try LocalStateStore(root: root, protector: protector)
        let protectedFile = root.appendingPathComponent("state.aesgcm")
        let url = fixture == .legacyJSON ? root.appendingPathComponent("state.json") : protectedFile
        var saved = SavedState()
        saved.projectFlows = [ProjectFlow(title: "Private fixture", folder: root.path, members: [.claude, .codex])]
        let bytes: Data
        switch fixture {
        case .legacyJSON:
            bytes = Data("not valid JSON".utf8)
        case .unknownStep, .unreadableJSON:
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
            var flows = try XCTUnwrap(object["projectFlows"] as? [[String: Any]])
            flows[0]["step"] = "private-future-step"
            object["projectFlows"] = flows
            let contents = fixture == .unknownStep ? try JSONSerialization.data(withJSONObject: object) : Data("{".utf8)
            bytes = Data("AIROOM1\n".utf8) + (try protector.seal(contents))
        case .wrongKey, .damagedHeader, .truncated, .damagedPayload:
            try disk.save(saved)
            var file = try Data(contentsOf: protectedFile)
            if fixture == .damagedHeader { file[0] = 0 }
            if fixture == .truncated { file = file.prefix(9) }
            if fixture == .damagedPayload { file[file.count - 1] ^= 1 }
            bytes = file
        }
        try bytes.write(to: url)
        let reader = KeychainStateProtector { fixture == .wrongKey ? other : original }
        let input = try LocalStateStore(root: root, protector: reader)
        let app = WorkbenchFixture(store: input, runner: FakeCLIRunner([:]))
        app.state.archive.settings.language = language
        let model = app.model
        let deadline = ContinuousClock.now + .seconds(5)
        while !model.lifecycle.host.isLoaded {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
        let error = try XCTUnwrap(model.lifecycle.host.initialLoadError, "\(fixture)")
        let text = try XCTUnwrap(model.status.message, "\(fixture)")
        let en = language == .english
        XCTAssertTrue(text.contains(en ? "Saving stopped" : "已停止寫入"), "\(fixture) \(text)")
        XCTAssertFalse(text.contains("Private fixture") || text.contains("private-future-step") || text.contains(root.path))
        switch fixture {
        case .unknownStep, .unreadableJSON, .legacyJSON:
            XCTAssertTrue(error is DecodingError)
            XCTAssertTrue(text.contains(en ? "could not read its contents" : "無法解析內容"), text)
            XCTAssertTrue(text.contains(en ? "newer version" : "較新版本"), text)
            XCTAssertTrue(text.contains(en ? "Update AI Room" : "更新 AI Room"), text)
            XCTAssertTrue(text.contains(en ? "restore from a backup" : "從備份還原"), text)
            XCTAssertFalse(text.lowercased().contains("decrypt") || text.contains("解密") || text.contains("鑰匙圈"), text)
        case .damagedHeader, .truncated:
            XCTAssertTrue(text.contains(en ? "incomplete" : "不完整"), text)
            XCTAssertFalse(text.contains(en ? "key" : "金鑰"), text)
        case .wrongKey, .damagedPayload:
            XCTAssertTrue(error is CryptoKitError)
            XCTAssertTrue(text.contains(en ? "Could not decrypt" : "無法解密"), text)
            XCTAssertTrue(text.contains(en ? "key" : "金鑰"), text)
            XCTAssertTrue(text.contains(en ? "damaged" : "損壞"), text)
        }
        XCTAssertEqual(model.archiveStore.storage, .unavailable)
        let previous = model.archiveStore.archive
        model.preferences.setWorkspacePath("/ignored")
        model.archiveStore.persist()
        XCTAssertEqual(model.archiveStore.archive, previous)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        if fixture == .legacyJSON { XCTAssertFalse(FileManager.default.fileExists(atPath: protectedFile.path)) }
    }

    func testBilingualStartupErrorsPreserveAffectedArchives() async throws {
        for language in [InterfaceLanguage.zhTW, .english] {
            for fixture in Fixture.allCases { try await check(fixture, language: language) }
        }
    }

    func testKeychainErrorsAndReadFailuresHaveSeparateDiagnostics() {
        for language in [InterfaceLanguage.zhTW, .english] {
            let words = ArchiveLoadMessage(language: language)
            let en = language == .english
            let keychain = words.text(StateProtectionError.keychain(-25308))
            XCTAssertTrue(keychain.contains(en ? "Keychain" : "鑰匙圈"))
            XCTAssertTrue(keychain.contains("-25308"))
            let missing = words.text(CocoaError(.fileReadNoSuchFile))
            XCTAssertTrue(missing.contains(en ? "Could not open" : "無法開啟"))
            XCTAssertFalse(missing.contains(en ? "decrypt" : "解密"))
        }
    }
}
