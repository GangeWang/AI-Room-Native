#if os(Windows)
import Foundation
import WinSDK
import XCTest
@testable import AIROOMFiles

/// Exercise real NTFS names but never try to recycle an item the shell cannot
/// safely put back. RecycleBinTests covers the actual shell operation.
final class WindowsRecycleCheckTests: XCTestCase {
    private let fm = FileManager.default
    private let files = TransactionFiles()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("bin-\(UUID())", isDirectory: true)
    private var seed: URL { root.appendingPathComponent("seed") }
    private let bytes = Data("original 👋".utf8)

    override func setUpWithError() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try bytes.write(to: seed)
    }

    override func tearDownWithError() throws { try WorkspaceCopies().remove(root) }

    private func fixture(_ folderLength: Int, _ length: Int) throws -> (URL, URL) {
        let parent = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let count = folderLength - parent.path.utf16.count - 1
        guard (1...255).contains(count) else { throw CocoaError(.fileWriteInvalidFileName) }
        let folder = parent.appendingPathComponent(String(repeating: "a", count: count), isDirectory: true)
        let name = "茶🍵" + String(repeating: "b", count: length - folderLength - 4)
        let file = folder.appendingPathComponent(name, isDirectory: false)
        XCTAssertEqual(folder.path.utf16.count, folderLength)
        XCTAssertEqual(file.path.utf16.count, length)
        let location = try XCTUnwrap(WindowsLandingPath.extended(folder))
        guard location.withCString(encodedAs: UTF16.self, { CreateDirectoryW($0, nil) }) else { throw WindowsFileCalls.failure() }
        let from = try XCTUnwrap(WindowsLandingPath.extended(seed)), to = try XCTUnwrap(WindowsLandingPath.extended(file))
        let copied = from.withCString(encodedAs: UTF16.self) { old in
            to.withCString(encodedAs: UTF16.self) { CopyFileW(old, $0, true) }
        }
        guard copied else { throw WindowsFileCalls.failure() }
        return (folder, file)
    }

    private func expect(_ reason: WindowsRecycleFailure.Reason, at url: URL, _ action: () throws -> Void,
                        line: UInt = #line) {
        XCTAssertThrowsError(try action(), line: line) {
            XCTAssertEqual(($0 as? WindowsRecycleFailure)?.reason, reason, "\($0)", line: line)
            XCTAssertEqual(($0 as? WindowsRecycleFailure)?.path, PathRules.windows.native(url.path), line: line)
        }
    }

    func testBothShellLimitsCountUTF16UnitsAndKeepTheOriginalNames() throws {
        let bin = SystemTrash()
        for (directory, end) in [(180, 258), (246, 258), (247, 259), (180, 259)] {
            let (folder, _) = try fixture(directory, end)
            XCTAssertNoThrow(try bin.checkForRecycle(folder), "\(directory)/\(end)")
        }
        for (directory, end) in [(248, 258), (248, 260), (250, 259), (180, 260), (180, 262), (180, 300), (262, 280), (300, 320)] {
            let (folder, child) = try fixture(directory, end)
            let prior = try XCTUnwrap(files.entry(at: folder))
            for _ in 0..<2 {
                expect(.pathTooLong, at: folder) { try bin.checkForRecycle(folder) }
                XCTAssertEqual(try files.entry(at: folder), prior)
                XCTAssertEqual(try WorkspaceRoot.readRegularFile(child).data, bytes)
                XCTAssertEqual(try files.children(of: folder).map(\.lastPathComponent), [child.lastPathComponent])
            }
        }
    }

    private func checkSharingReader(in folder: URL, path: String, refusal: WindowsRecycleFailure.Reason) throws {
        let bin = SystemTrash()
        let identity = try XCTUnwrap(files.entry(at: folder))
        do {
            let handle = path.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                            nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
            defer { CloseHandle(handle) }
            // The shell still has to refuse this path. The subsequent
            // diagnostic must reach the reader even at that exact spelling.
            expect(refusal, at: folder) { try bin.checkForRecycle(folder) }
            XCTAssertTrue(files.hasSharingConflict(at: folder, matching: identity))
        }
        XCTAssertFalse(files.hasSharingConflict(at: folder, matching: identity))
        expect(refusal, at: folder) { try bin.checkForRecycle(folder) }
        XCTAssertEqual(try files.entry(at: folder), identity)
    }

    func testSharingReaderAtTheFileLimitOrBelowALongDirectoryIsDetected() throws {
        for (directory, end) in [(180, 260), (180, 300), (248, 258), (262, 280)] {
            let (folder, file) = try fixture(directory, end)
            let path = try XCTUnwrap(WindowsLandingPath.extended(file))
            try checkSharingReader(in: folder.deletingLastPathComponent(), path: path, refusal: .pathTooLong)
            XCTAssertEqual(try WorkspaceRoot.readRegularFile(file).data, bytes)
        }
    }

    func testSharingReaderOfARawNameDoesNotMakeItSafeToRecycle() throws {
        let directory = root.appendingPathComponent("copy", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        let raw = try XCTUnwrap(WindowsLandingPath.extended(directory)) + "\\trailing."
        let source = try XCTUnwrap(WindowsLandingPath.extended(seed))
        guard source.withCString(encodedAs: UTF16.self, { file in
            raw.withCString(encodedAs: UTF16.self) { CopyFileW(file, $0, true) }
        }) else { throw WindowsFileCalls.failure() }
        try checkSharingReader(in: directory, path: raw, refusal: .unsafeName)
        XCTAssertTrue(raw.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) != INVALID_FILE_ATTRIBUTES })
    }

    func testTooLongFileBelowShortRootRefusesBeforeCallingTheShell() throws {
        let (folder, file) = try fixture(183, 300)
        let parent = folder.deletingLastPathComponent()
        expect(.pathTooLong, at: parent) {
            let check = try WindowsRecycleCheck(parent, files: files)
            _ = try check.move { XCTFail("Must reject the entire tree before moving"); return parent }
        }
        XCTAssertEqual(try WorkspaceRoot.readRegularFile(file).data, bytes)
    }

    func testSharingViolationKeepsTheWholeFolderAndCanRetryAfterUnlock() throws {
        let (folder, file) = try fixture(180, 205)
        let name = try XCTUnwrap(WindowsLandingPath.extended(file))
        let handle = name.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
        let bin = SystemTrash()
        expect(.inUse, at: folder) { try bin.checkForRecycle(folder) }
        CloseHandle(handle)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertNoThrow(try bin.checkForRecycle(folder))
    }

    func testOnlyVerifiedSharingConflictExplainsAnOtherwiseGenericShellRefusal() throws {
        let folder = root.appendingPathComponent("copy", isDirectory: true)
        let child = folder.appendingPathComponent("work", isDirectory: true)
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        let check = try WindowsRecycleCheck(folder, files: files)
        let other = try XCTUnwrap(files.entry(at: root))
        let path = PathRules.windows.native(child.path)
        do {
            let handle = path.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(FILE_LIST_DIRECTORY), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                            nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
            defer { CloseHandle(handle) }
            XCTAssertNoThrow(try SystemTrash().checkForRecycle(folder))
            XCTAssertFalse(files.hasSharingConflict(at: folder, matching: other))
            expect(.inUse, at: folder) { _ = try check.move { throw CocoaError(.featureUnsupported) } }
            expect(.unconfirmed, at: folder) { _ = try check.move { folder } }
        }
        expect(.unavailable, at: folder) { _ = try check.move { throw CocoaError(.featureUnsupported) } }
    }

    func testRecycleUsesTheShellSpellingForExistingDeviceLikeNamesOnly() throws {
        let bin = SystemTrash()
        for component in ["aux.txt", "con.log", "nul", "trailing.", "trailing "] {
            let parent = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: parent, withIntermediateDirectories: false)
            let native = PathRules.windows.native(parent.path) + "\\" + component
            let path = "\\\\?\\" + native
            let created = PathRules.windows.native(seed.path).withCString(encodedAs: UTF16.self) { source in
                path.withCString(encodedAs: UTF16.self) { CopyFileW(source, $0, true) }
            }
            guard created else { throw WindowsFileCalls.failure() }
            var ordinary = [WCHAR](repeating: 0, count: 512)
            let count = native.withCString(encodedAs: UTF16.self) { GetFullPathNameW($0, 512, &ordinary, nil) }
            XCTAssertTrue(count > 0 && count < 512)
            let same = native.utf16.elementsEqual(ordinary.prefix(Int(count)))
            if ["aux.txt", "con.log"].contains(component), same {
                XCTAssertNoThrow(try bin.checkForRecycle(parent), component)
            } else {
                expect(.unsafeName, at: parent) { try bin.checkForRecycle(parent) }
            }
            XCTAssertFalse(PathRules.windows.isPlainName(component), "Write rules must remain strict")
            XCTAssertTrue(path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) != INVALID_FILE_ATTRIBUTES })
        }
    }

    func testReadOnlyNameDisappearsImmediatelyButTheReaderAndOutsideHardLinkSurvive() throws {
        let folder = root.appendingPathComponent("work", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let link = folder.appendingPathComponent("pack")
        let original = PathRules.windows.native(seed.path)
        let name = PathRules.windows.native(link.path)
        guard name.withCString(encodedAs: UTF16.self, { to in
            original.withCString(encodedAs: UTF16.self) { CreateHardLinkW(to, $0, nil) }
        }) else { throw WindowsFileCalls.failure() }
        let flags = DWORD(FILE_ATTRIBUTE_READONLY | FILE_ATTRIBUTE_HIDDEN)
        guard original.withCString(encodedAs: UTF16.self, { SetFileAttributesW($0, flags) }) else { throw WindowsFileCalls.failure() }
        defer { _ = original.withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_NORMAL)) } }
        let reader = name.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                        nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let reader, reader != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
        defer { CloseHandle(reader) }
        let earlier = try XCTUnwrap(files.entry(at: seed))
        try WorkspaceCopies().remove(folder)
        XCTAssertNil(try files.entry(at: folder), "Must not wait for the reader to close")
        var count: DWORD = 0
        var read = Data(count: bytes.count)
        let length = DWORD(bytes.count)
        guard read.withUnsafeMutableBytes({ buffer in ReadFile(reader, buffer.baseAddress, length, &count, nil) }) else {
            throw WindowsFileCalls.failure()
        }
        XCTAssertEqual(count, length)
        XCTAssertEqual(read, bytes)
        XCTAssertEqual(try files.entry(at: seed), earlier)
        XCTAssertEqual(try Data(contentsOf: seed), bytes)
        XCTAssertEqual(original.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) } & flags, flags)
    }

    func testRefusalAndUnverifiedMoveAreNotReportedAsSuccess() throws {
        let check = try WindowsRecycleCheck(seed, files: files)
        for (code, reason) in [(0x8007_0005, WindowsRecycleFailure.Reason.accessDenied),
                               (0x8007_0020, .inUse), (0x8007_00CE, .pathTooLong), (0x8000_4004, .unavailable)] {
            expect(reason, at: seed) {
                _ = try check.move { throw NSError(domain: "HRESULT", code: Int(Int32(truncatingIfNeeded: code))) }
            }
        }
        expect(.unavailable, at: seed) { _ = try check.move { throw CocoaError(.featureUnsupported) } }
        expect(.unconfirmed, at: seed) { _ = try check.move { self.seed } }
        let other = root.appendingPathComponent("other")
        try bytes.write(to: other)
        let moved = root.appendingPathComponent("moved")
        expect(.unconfirmed, at: seed) {
            _ = try check.move { try self.fm.moveItem(at: self.seed, to: moved); return other }
        }
        XCTAssertEqual(try Data(contentsOf: moved), bytes)
        XCTAssertEqual(try Data(contentsOf: other), bytes)
    }

    func testInterruptedOrReplacedSourceNeverMovesItsReplacement() throws {
        let check = try WindowsRecycleCheck(seed, files: files)
        let aside = root.appendingPathComponent("aside")
        expect(.unconfirmed, at: seed) {
            _ = try check.move {
                try self.fm.moveItem(at: self.seed, to: aside)
                throw CocoaError(.featureUnsupported)
            }
        }
        try Data("replacement".utf8).write(to: seed)
        expect(.unconfirmed, at: seed) {
            _ = try check.move { XCTFail("The path now belongs to a different file"); return aside }
        }
        XCTAssertEqual(try Data(contentsOf: aside), bytes)
        XCTAssertEqual(try String(contentsOf: seed, encoding: .utf8), "replacement")
    }
}
#endif
