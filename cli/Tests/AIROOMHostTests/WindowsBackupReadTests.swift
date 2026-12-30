#if os(Windows)
import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import WinSDK
import XCTest

@MainActor
final class WindowsBackupReadTests: XCTestCase {
    func testAListReadFailureIsDifferentFromAnEmptyListAndRefreshRetries() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let initial = try await bench.value("backupListUnavailable") as? Bool
        XCTAssertEqual(initial, false)
        let folder = bench.root.appendingPathComponent("backups", isDirectory: false)
        let name = try await bench.backUp("2026-12-24T06-19-02Z", number: 1)
        let saved = bench.root.appendingPathComponent("previous")
        try FileManager.default.moveItem(at: folder, to: saved)
        try Data("unrelated file".utf8).write(to: folder, options: .withoutOverwriting)
        try await bench.call("settings.refreshBackups")
        let unavailable = try await bench.value("backupListUnavailable") as? Bool
        XCTAssertEqual(unavailable, true)
        let rows = try await bench.entries("backups")
        XCTAssertTrue(rows.isEmpty)
        let refused = await bench.refusal("settings.deleteBackup", ["id": name])
        XCTAssertEqual(refused, "noSuchBackup")
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.moveItem(at: saved, to: folder)
        try await bench.call("settings.refreshBackups")
        let ready = try await bench.value("backupListUnavailable") as? Bool
        XCTAssertEqual(ready, false)
        let retry = try await bench.entries("backups")
        XCTAssertEqual(retry.first?["id"] as? String, name)
    }

    func testSkippedBackupNoticeSurvivesDeletingTheLastUsableRowAndClearsOnRetry() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let name = try await bench.backUp("2026-12-24T06-19-02Z", number: 1)
        let folder = bench.root.appendingPathComponent("backups", isDirectory: true)
        let link = folder.appendingPathComponent("AIROOM-backup-linked.airoombackup", isDirectory: true)
        let other = bench.root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        do {
            try junction(at: link, to: other)
            defer { XCTAssertTrue(native(link).withCString(encodedAs: UTF16.self) { RemoveDirectoryW($0) }) }
            try await bench.call("settings.refreshBackups")
            let listed = try await bench.entries("backups")
            XCTAssertEqual(listed.compactMap { $0["id"] as? String }, [name])
            let unavailable = try await bench.value("backupListUnavailable") as? Bool
            XCTAssertEqual(unavailable, false)
            let partial = try await bench.value("backupListNotice") as? String
            XCTAssertTrue(partial?.contains("1 份備份無法列出") == true)
            let failure = await bench.refusal("settings.deleteBackup", ["id": link.lastPathComponent])
            XCTAssertEqual(failure, "noSuchBackup")
            try await bench.call("settings.deleteBackup", ["id": name])
            let remaining = try await bench.entries("backups")
            XCTAssertTrue(remaining.isEmpty)
            try await bench.call("settings.setLanguage", ["value": "en"])
            let onlySkipped = try await bench.value("backupListNotice") as? String
            XCTAssertTrue(onlySkipped?.contains("Could not list 1 backup.") == true)
        }
        try await bench.call("settings.refreshBackups")
        let clear = try await bench.value("backupListNotice") as? String
        XCTAssertNil(clear)
    }

    func testRedirectedBackupFolderExplainsHowToRecoverInBothLanguages() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let folder = bench.root.appendingPathComponent("backups", isDirectory: true)
        let other = bench.root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        try junction(at: folder, to: other)
        defer { XCTAssertTrue(native(folder).withCString(encodedAs: UTF16.self) { RemoveDirectoryW($0) }) }
        try await bench.call("settings.refreshBackups")
        let unavailable = try await bench.value("backupListUnavailable") as? Bool
        XCTAssertEqual(unavailable, true)
        for (language, reason, remedy) in [("zh-Hant", "是連結", "一般資料夾"), ("en", "is a link", "regular folder")] {
            if language == "en" { try await bench.call("settings.setLanguage", ["value": language]) }
            let notice = try await bench.value("backupListNotice") as? String
            let text = try XCTUnwrap(notice)
            XCTAssertTrue(text.contains(reason) && text.contains(remedy) && text.contains("backups"), text)
            do {
                try await bench.call("settings.backUp")
                XCTFail("Writing to the redirected folder must fail.")
            } catch let error as HostError {
                XCTAssertEqual(error.code, "failed")
                XCTAssertTrue(error.message.contains(text), error.message)
            }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: other.path).isEmpty)
    }

    func testLongBackupsArePreviewedAndRecheckedThroughBothPickerSpellings() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let name = try await bench.backUp("2026-12-24T06-19-02Z", number: 1)
        let folder = bench.root.appendingPathComponent("backups", isDirectory: true)
        let short = folder.appendingPathComponent(name, isDirectory: false)
        let original = bench.host.archive.settings.userName
        for length in [260, 300] {
            let prefix = "AIROOM-backup-資料🗂"
            let suffix = ".airoombackup"
            let width = length - folder.appendingPathComponent(prefix + suffix, isDirectory: false).path.utf16.count
            guard width >= 0, width + prefix.utf16.count + suffix.utf16.count <= 255 else {
                return XCTFail("The synthetic backup name must fit in one component.")
            }
            let id = prefix + String(repeating: "a", count: width) + suffix
            let file = folder.appendingPathComponent(id, isDirectory: false)
            let long = "\\\\?\\" + native(file)
            XCTAssertEqual(file.path.utf16.count, length)
            let copied = native(short).withCString(encodedAs: UTF16.self) { source in
                long.withCString(encodedAs: UTF16.self) { CopyFileW(source, $0, true) }
            }
            guard copied else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
            defer { XCTAssertTrue(long.withCString(encodedAs: UTF16.self) { DeleteFileW($0) }) }
            try await bench.call("settings.refreshBackups")
            let listed = try await bench.entries("backups")
            XCTAssertTrue(listed.contains { $0["id"] as? String == id })
            try await bench.call("settings.previewBackup", ["id": id])
            let local = try await bench.look("preview")
            XCTAssertNotNil(local?["holds"] as? [String: Any])
            for input in [file.path, long.replacingOccurrences(of: "\\", with: "/")] {
                try await bench.call("settings.setOwnerName", ["value": "current"])
                try await bench.call("settings.previewFile", ["path": input])
                let viewed = try await bench.look("preview")
                XCTAssertEqual(viewed?["id"] as? String, input)
                XCTAssertEqual((viewed?["holds"] as? [String: Any])?["ownerName"] as? String, original)
                try await bench.call("settings.restoreBackup", ["id": input])
                XCTAssertEqual(bench.host.archive.settings.userName, original)
            }
        }
    }

    /// An open file can still be reached through a different junction between
    /// the summary, the digest and the core opening the previewed path again.
    func testJunctionAboveTheBackupFolderIsNotAReviewedBackup() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let name = try await bench.backUp("2026-12-24T06-19-02Z", number: 1)
        let parent = bench.root.deletingLastPathComponent()
        let link = parent.appendingPathComponent("airoom-alias-\(Foundation.UUID())", isDirectory: true)
        try junction(at: link, to: bench.root)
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

    private func junction(at link: URL, to target: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "C:/Windows/System32/cmd.exe")
        process.arguments = ["/d", "/c", "mklink", "/J", native(link), native(target)]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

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
