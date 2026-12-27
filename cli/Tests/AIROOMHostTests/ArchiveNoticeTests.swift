@testable import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import XCTest

/// Both the transient notice and the persistent shell explanation have to
/// describe what was actually observed. None of these inputs may be rewritten.
@MainActor
final class ArchiveNoticeTests: SampleTestCase {
    func testMalformedLegacyJSONStopsSavingWithoutBlamingAKey() async throws {
        try await failed("state.json", bytes: Data("{unreadable".utf8), expected: "無法解析")
    }

    func testMalformedDecodedStateIsNotADecryptionFailure() async throws {
        try await failed("state.aesgcm", bytes: Data("AIROOM1\n[]".utf8), expected: "無法解析")
    }

    func testMissingHeaderPreservesTheOriginal() async throws {
        try await failed("state.aesgcm", bytes: Data("wrong-header".utf8), expected: "格式")
    }

    private func failed(_ name: String, bytes: Data, expected: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("test-archive-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent(name)
        try bytes.write(to: file)
        var reason: Error?
        let host = try HostBench.workstation(root, outlets: WorkstationOutlets(report: { report in
            if case .loadFailed(let error) = report { reason = error }
        }))
        try await wait { host.isLoaded && reason != nil }
        let error = try XCTUnwrap(reason)
        let notice = try XCTUnwrap(HostWords(host).notice(.loadFailed(error)))
        XCTAssertTrue(notice.isProblem)
        XCTAssertTrue(notice.text.contains(expected), notice.text)
        XCTAssertTrue(notice.text.contains("停止寫入"))
        XCTAssertFalse(notice.text.contains("無法解密"))
        XCTAssertFalse(notice.text.contains(root.path))
        XCTAssertEqual(host.storage, .unavailable)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        if name == "state.json" {
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("state.aesgcm").path))
        }
    }

    func testReadErrorsAndUnknownCausesDoNotAssertDecryptionFailed() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("test-load-words-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var saved = Self.empty()
        saved.settings.language = .english
        try HostBench.store(root).save(saved)
        let host = try HostBench.workstation(root)
        try await wait { host.isLoaded }
        let words = HostWords(host)
        struct Unexpected: Error {}
        let errors: [(Error, String)] = [
            (DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "private fixture text")), "contents"),
            (StateProtectionError.invalidCiphertext, "format"),
            (CocoaError(.fileReadNoPermission), "permission"),
            (StateProtectionError.encryptionUnavailable, "protection"),
            (Unexpected(), "open")
        ]
        for (error, reason) in errors {
            let message = try XCTUnwrap(words.notice(.loadFailed(error))).text
            XCTAssertTrue(message.contains(reason), message)
            XCTAssertTrue(message.contains("Saving stopped"))
            XCTAssertFalse(message.contains("Could not decrypt"))
            XCTAssertFalse(message.contains("private fixture text"))
            XCTAssertFalse(message.contains("Keychain"))
        }
    }
}
