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
