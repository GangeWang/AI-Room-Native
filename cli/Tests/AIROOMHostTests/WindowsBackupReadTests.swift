#if os(Windows)
import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import WinSDK
import XCTest

@MainActor
final class WindowsBackupReadTests: XCTestCase {
    /// An open file can still be reached through a different junction between
    /// the summary, the digest and the core opening the previewed path again.
    func testJunctionAboveTheBackupFolderIsNotAReviewedBackup() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let name = try await bench.backUp("2026-12-24T06-19-02Z", number: 1)
        let parent = bench.root.deletingLastPathComponent()
        let link = parent.appendingPathComponent("airoom-alias-\(Foundation.UUID())", isDirectory: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "C:/Windows/System32/cmd.exe")
        process.arguments = ["/d", "/c", "mklink", "/J", native(link), native(bench.root)]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return XCTFail("Could not create the synthetic junction") }
        defer { XCTAssertTrue(native(link).withCString(encodedAs: UTF16.self) { RemoveDirectoryW($0) }) }
        let alias = link.appendingPathComponent("backups").appendingPathComponent(name)
        let actual = bench.root.appendingPathComponent("backups").appendingPathComponent(name)
        XCTAssertEqual(try Data(contentsOf: actual), try Data(contentsOf: alias))
        try await bench.call("settings.previewFile", ["path": actual.path])
        let valid = try await bench.look("preview")
        XCTAssertNotNil(valid?["holds"] as? [String: Any])
        try await bench.call("settings.previewFile", ["path": alias.path])
        let refused = try await bench.look("preview")
        XCTAssertNil(refused?["holds"] as? [String: Any])
        XCTAssertFalse((refused?["problem"] as? String ?? "").isEmpty)
        let reason = await bench.refusal("settings.restoreBackup", ["id": alias.path])
        XCTAssertEqual(reason, "noSuchBackup")
    }

    func testReadPinsEachParentOnlyWhileTheCoreReopensTheFile() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let folder = bench.root.appendingPathComponent("臨時 資料", isDirectory: true)
        let sub = folder.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let file = sub.appendingPathComponent("test.bin")
        let contents = Data("fixture A".utf8)
        try contents.write(to: file)
        let paths = [folder, sub, file]
        for url in paths { XCTAssertTrue(canRename(url), url.path) }
        try withExtendedLifetime(BackupRead(file)) {
            for url in paths { XCTAssertFalse(canRename(url), url.path) }
            XCTAssertEqual(try Data(contentsOf: file), contents)
        }
        for url in paths { XCTAssertTrue(canRename(url), url.path) }
        XCTAssertThrowsError(try BackupRead(sub))
        XCTAssertThrowsError(try BackupRead(sub.appendingPathComponent("missing")))
        for url in paths { XCTAssertTrue(canRename(url), url.path) }
    }

    func testPreviewDoesNotResolveAnAmbiguousOrRemoteName() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let name = try await bench.backUp("2026-12-24T06-19-02Z", number: 1)
        for path in ["", "state.aesgcm", "C:state.aesgcm", "//test.invalid/share/name",
                     #"\\?\C:\root\file"#, "C:/../file", "C:/file:alternate"] {
            try await bench.call("settings.previewBackup", ["id": name])
            let error = await bench.refusal("settings.previewFile", ["path": path])
            XCTAssertEqual(error, "badPath")
            let preview = try await bench.look("preview")
            XCTAssertNil(preview)
        }
    }

    private func native(_ url: URL) -> String { url.path.replacingOccurrences(of: "/", with: "\\") }

    /// Request the access needed for a rename, without actually moving anything.
    private func canRename(_ url: URL) -> Bool {
        let opened = native(url).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(DELETE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                        nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let opened, opened != INVALID_HANDLE_VALUE else { return false }
        CloseHandle(opened)
        return true
    }
}
#endif
