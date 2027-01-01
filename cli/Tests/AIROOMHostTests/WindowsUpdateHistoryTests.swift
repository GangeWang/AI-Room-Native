#if os(Windows)
@testable import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import WinSDK
import XCTest

@MainActor
final class WindowsUpdateHistoryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)
    private let release = ReleaseInfo(version: "9.9.9", page: URL(string: "https://example.invalid/release")!)

    private func workstation() async throws -> SettingsBench {
        var state = SampleTestCase.empty()
        state.settings.checkForUpdates = true
        let bench = try await SettingsBench(state, folderUpdates: true)
        bench.release = release
        return bench
    }

    func testIndependentFoldersDoNotShareDatesOrSkippedVersions() async throws {
        let a = try await workstation()
        defer { a.remove() }
        let b = try await workstation()
        defer { b.remove() }
        XCTAssertNotEqual(a.root, b.root)
        a.reports.outlets.beforeOpening(now)
        try await a.settle()
        try await a.call("update.skip")
        b.reports.outlets.beforeOpening(now.addingTimeInterval(60))
        try await b.settle()
        XCTAssertEqual(b.fetches, 1, "A's check must not delay B")
        b.reports.outlets.beforeOpening(now.addingTimeInterval(90_000))
        try await b.settle()
        let shown = try await b.look("release")
        XCTAssertEqual(shown?["version"] as? String, "9.9.9", "A's skipped version must not silence B")
        a.reports.outlets.beforeOpening(now.addingTimeInterval(90_000))
        try await a.settle()
        let hidden = try await a.look("release")
        XCTAssertNil(hidden)
        XCTAssertEqual(a.fetches, 2, "B's check must not delay A")
    }

    private func file(_ bench: SettingsBench) -> URL {
        bench.root.appendingPathComponent(WindowsUpdateHistory.name, isDirectory: false)
    }

    func testAnotherReminderInTheSameFolderKeepsTheSkipAndCheckInterval() async throws {
        let bench = try await workstation()
        defer { bench.remove() }
        let state = bench.root.appendingPathComponent("state.aesgcm")
        let before = try Data(contentsOf: state)
        let entries = try names(bench)
        XCTAssertFalse(entries.contains(WindowsUpdateHistory.name), "Opening settings alone creates no file")
        bench.reports.outlets.beforeOpening(now)
        try await bench.settle()
        try await bench.call("update.skip")

        let history = WindowsUpdateHistory(host: bench.host)
        XCTAssertEqual(history.lastUpdateCheck, now)
        XCTAssertEqual(history.skippedUpdateVersion, "9.9.9")
        let reopened = UpdateReminders(currentVersion: "0.7.0", history: history, fetch: { [release] in release },
                                       language: { .english }, report: { _ in })
        reopened.check(manual: false, automatic: true, now: now.addingTimeInterval(60))
        XCTAssertFalse(reopened.checking)
        reopened.check(manual: false, automatic: true, now: now.addingTimeInterval(90_000))
        try await bench.wait { !reopened.checking }
        XCTAssertNil(reopened.available)
        XCTAssertEqual(WindowsUpdateHistory(host: bench.host).lastUpdateCheck, now.addingTimeInterval(90_000))
        reopened.check(manual: true, automatic: false, now: now.addingTimeInterval(90_001))
        try await bench.wait { !reopened.checking }
        XCTAssertEqual(reopened.available?.version, "9.9.9")
        XCTAssertEqual(try names(bench), entries.union([WindowsUpdateHistory.name]))
        XCTAssertEqual(try Data(contentsOf: state), before)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file(bench))) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["format", "checked", "skipped"])
    }

    private func names(_ bench: SettingsBench) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: bench.root.path))
    }

    private func onlyInMemory(_ history: WindowsUpdateHistory) {
        history.lastUpdateCheck = now.addingTimeInterval(90_000)
        history.skippedUpdateVersion = "2.3.4"
        XCTAssertEqual(history.lastUpdateCheck, now.addingTimeInterval(90_000))
        XCTAssertEqual(history.skippedUpdateVersion, "2.3.4")
    }

    func testUnavailableSavingAndFailedFetchLeaveNoFile() async throws {
        let bench = try await workstation()
        defer { bench.remove() }
        let before = try names(bench)
        bench.release = nil
        try await bench.call("update.check")
        try await bench.settle()
        XCTAssertEqual(try names(bench), before)
        bench.release = release
        bench.host.state.storageAvailable = false
        try await bench.call("update.check")
        try await bench.settle()
        try await bench.call("update.skip")
        XCTAssertEqual(try names(bench), before)
        let stored = WindowsUpdateHistory(host: bench.host)
        onlyInMemory(stored)
        bench.host.state.storageAvailable = true
        XCTAssertNil(WindowsUpdateHistory(host: bench.host).lastUpdateCheck)
        XCTAssertEqual(try names(bench), before)
    }

    func testALimitedAnswerLeavesTheLastSuccessfulCheckInTheFile() async throws {
        let bench = try await workstation()
        defer { bench.remove() }
        bench.reports.outlets.beforeOpening(now)
        try await bench.settle()
        let saved = try Data(contentsOf: file(bench))
        bench.release = nil
        bench.failure = UpdateCheckError.limited(until: now.addingTimeInterval(91_800))
        bench.reports.outlets.beforeOpening(now.addingTimeInterval(90_000))
        try await bench.settle()
        try await bench.call("update.check")
        try await bench.settle()
        XCTAssertEqual(bench.fetches, 3)
        XCTAssertEqual(try Data(contentsOf: file(bench)), saved)
        XCTAssertEqual(WindowsUpdateHistory(host: bench.host).lastUpdateCheck, now)
    }

    func testStoppingWritesAfterInspectionCannotUpdateAnExistingFile() async throws {
        let bench = try await workstation()
        defer { bench.remove() }
        let history = WindowsUpdateHistory(host: bench.host)
        history.lastUpdateCheck = now
        let previous = try Data(contentsOf: file(bench))
        bench.host.state.storageAvailable = false
        onlyInMemory(history)
        XCTAssertEqual(try Data(contentsOf: file(bench)), previous)
    }

    func testUnrecognizedAndFutureFilesAreReadOnlyToTheReminder() async throws {
        let bench = try await workstation()
        defer { bench.remove() }
        let url = file(bench)
        let state = try Data(contentsOf: bench.root.appendingPathComponent("state.aesgcm"))
        for bytes in [Data(), state, Data(repeating: 65, count: 4097),
                      Data(#"{"format":"AIROOM-updates-2"}"#.utf8),
                      Data(#"{"checked":0,"extra":true,"format":"AIROOM-updates-1"}"#.utf8)] {
            try bytes.write(to: url)
            let history = WindowsUpdateHistory(host: bench.host)
            XCTAssertNil(history.lastUpdateCheck)
            onlyInMemory(history)
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
    }

    func testAFileWhichAppearsAfterInspectionIsNotOurs() async throws {
        let bench = try await workstation()
        defer { bench.remove() }
        let history = WindowsUpdateHistory(host: bench.host)
        XCTAssertNil(history.lastUpdateCheck)
        let bytes = Data("unrelated".utf8)
        try bytes.write(to: file(bench))
        let entries = try names(bench)
        onlyInMemory(history)
        XCTAssertEqual(try Data(contentsOf: file(bench)), bytes)
        XCTAssertEqual(try names(bench), entries)
    }

    func testAReplacementWithIdenticalBytesKeepsItsIdentityAndContents() async throws {
        let bench = try await workstation()
        defer { bench.remove() }
        let history = WindowsUpdateHistory(host: bench.host)
        history.lastUpdateCheck = now
        let path = file(bench), previous = try Data(contentsOf: path)
        try FileManager.default.moveItem(at: path, to: bench.root.appendingPathComponent("held"))
        try previous.write(to: path)
        let entries = try names(bench)
        onlyInMemory(history)
        XCTAssertEqual(try Data(contentsOf: path), previous)
        XCTAssertEqual(try names(bench), entries)
    }

    private func native(_ url: URL) -> String { url.path.replacingOccurrences(of: "/", with: "\\") }

    func testDeniedDeletionAndReadOnlyFilePreserveTheLastSuccessfulSave() async throws {
        let bench = try await workstation()
        defer { bench.remove() }
        let first = WindowsUpdateHistory(host: bench.host)
        first.lastUpdateCheck = now
        let path = file(bench), original = try Data(contentsOf: path), entries = try names(bench)
        let lock = native(path).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        guard let lock, lock != INVALID_HANDLE_VALUE else { return XCTFail("Test lock") }
        onlyInMemory(first)
        CloseHandle(lock)
        XCTAssertEqual(try Data(contentsOf: path), original)
        let second = WindowsUpdateHistory(host: bench.host)
        XCTAssertEqual(second.lastUpdateCheck, now)
        let attributes = native(path).withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        guard attributes != INVALID_FILE_ATTRIBUTES else { return XCTFail("Reading attributes") }
        guard native(path).withCString(encodedAs: UTF16.self, { SetFileAttributesW($0, attributes | DWORD(FILE_ATTRIBUTE_READONLY)) })
        else { return XCTFail("Making the synthetic file read only") }
        defer { XCTAssertTrue(native(path).withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, attributes) }) }
        onlyInMemory(second)
        XCTAssertEqual(try Data(contentsOf: path), original)
        XCTAssertEqual(try names(bench), entries)
    }

    func testHardLinkCreatedAfterInspectionCannotBeReadOrReplaced() async throws {
        let a = try await workstation()
        defer { a.remove() }
        let b = try await workstation()
        defer { b.remove() }
        let history = WindowsUpdateHistory(host: a.host)
        history.lastUpdateCheck = now
        let original = try Data(contentsOf: file(a))
        let linked = native(file(b)).withCString(encodedAs: UTF16.self) { target in
            native(file(a)).withCString(encodedAs: UTF16.self) { source in CreateHardLinkW(target, source, nil) }
        }
        guard linked else { return XCTFail("Creating the synthetic hard link") }
        let other = WindowsUpdateHistory(host: b.host)
        XCTAssertNil(other.lastUpdateCheck)
        onlyInMemory(other)
        onlyInMemory(history)
        XCTAssertEqual(try Data(contentsOf: file(a)), original)
        XCTAssertEqual(try Data(contentsOf: file(b)), original)
    }

    func testAdditionalStreamArrivingAfterTheInitialReadSurvives() async throws {
        let bench = try await workstation()
        defer { bench.remove() }
        let history = WindowsUpdateHistory(host: bench.host)
        history.lastUpdateCheck = now
        let path = file(bench), original = try Data(contentsOf: path)
        let stream = native(path) + ":fixture"
        let opened = stream.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(CREATE_NEW), 0, nil)
        }
        guard let opened, opened != INVALID_HANDLE_VALUE else { return XCTFail("Creating a test stream") }
        CloseHandle(opened)
        onlyInMemory(history)
        XCTAssertEqual(try Data(contentsOf: path), original)
        let retained = stream.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        guard let retained, retained != INVALID_HANDLE_VALUE else { return XCTFail("Lost an additional stream") }
        CloseHandle(retained)
    }

    func testReplacingTheDataFolderWithAJunctionCannotRedirectAWrite() async throws {
        let a = try await workstation()
        defer { a.remove() }
        let b = try await workstation()
        defer { b.remove() }
        let history = WindowsUpdateHistory(host: a.host)
        XCTAssertNil(history.lastUpdateCheck)
        let held = a.root.deletingLastPathComponent().appendingPathComponent("held-\(Foundation.UUID())", isDirectory: true)
        try FileManager.default.moveItem(at: a.root, to: held)
        defer { XCTAssertNoThrow(try FileManager.default.moveItem(at: held, to: a.root)) }
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "C:/Windows/System32/cmd.exe")
        command.arguments = ["/d", "/c", "mklink", "/J", native(a.root), native(b.root)]
        command.standardOutput = Pipe()
        command.standardError = Pipe()
        try command.run()
        command.waitUntilExit()
        guard command.terminationStatus == 0 else { return XCTFail("Creating a synthetic junction") }
        defer { XCTAssertTrue(native(a.root).withCString(encodedAs: UTF16.self) { RemoveDirectoryW($0) }) }
        let state = b.root.appendingPathComponent("state.aesgcm")
        let before = try Data(contentsOf: state)
        onlyInMemory(history)
        XCTAssertEqual(try Data(contentsOf: state), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file(b).path))
    }

    func testUnknownVersionTextIsNeverWrittenToDisk() async throws {
        let bench = try await workstation()
        defer { bench.remove() }
        let history = WindowsUpdateHistory(host: bench.host)
        history.lastUpdateCheck = now
        let before = try Data(contentsOf: file(bench))
        history.skippedUpdateVersion = "a free-form message"
        XCTAssertEqual(try Data(contentsOf: file(bench)), before)
    }
}
#endif
