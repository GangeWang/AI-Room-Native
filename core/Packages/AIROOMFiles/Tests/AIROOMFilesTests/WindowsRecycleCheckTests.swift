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
        let failure = WindowsRecycleFailure(reason: refusal, path: PathRules.windows.native(folder.path))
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
            XCTAssertNil(WindowsDiscardReview(folder, after: failure))
        }
        XCTAssertFalse(files.hasSharingConflict(at: folder, matching: identity))
        expect(refusal, at: folder) { try bin.checkForRecycle(folder) }
        XCTAssertNotNil(WindowsDiscardReview(folder, after: failure))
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

    func testConfirmedDiscardCanRemoveTheExactRawNulNameAfterShellRefusal() throws {
        let copy = root.appendingPathComponent("task", isDirectory: true)
        let aside = root.appendingPathComponent("discarded", isDirectory: true)
        try fm.createDirectory(at: copy, withIntermediateDirectories: true)
        let raw = try XCTUnwrap(WindowsLandingPath.extended(copy)) + "\\nul"
        guard seed.path.withCString(encodedAs: UTF16.self, { source in
            raw.withCString(encodedAs: UTF16.self) { CopyFileW(source, $0, true) }
        }) else { throw WindowsFileCalls.failure() }
        let refusal: WindowsRecycleFailure
        do { try SystemTrash().checkForRecycle(copy); return XCTFail("NUL must not go to the shell") }
        catch let issue as WindowsRecycleFailure { refusal = issue }
        XCTAssertEqual(refusal.reason, .unsafeName)
        let approved = try XCTUnwrap(WindowsDiscardReview(copy, after: refusal))
        XCTAssertFalse(try approved.discard(root, settingAsideAt: aside))
        XCTAssertTrue(raw.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) != INVALID_FILE_ATTRIBUTES })
        XCTAssertTrue(try approved.discard(copy, settingAsideAt: aside))
        XCTAssertFalse(fm.fileExists(atPath: copy.path))
        XCTAssertFalse(fm.fileExists(atPath: aside.path))
        XCTAssertEqual(try Data(contentsOf: seed), bytes)
    }

    func testDiscardRejectsBusyUnknownDeniedAndMismatchedItemsEvenWithAValidPath() throws {
        let copy = root.appendingPathComponent("review", isDirectory: true)
        try fm.createDirectory(at: copy, withIntermediateDirectories: true)
        let path = PathRules.windows.native(copy.path)
        for reason in [WindowsRecycleFailure.Reason.inUse, .unconfirmed, .accessDenied] {
            XCTAssertNil(WindowsDiscardReview(copy, after: .init(reason: reason, path: path)))
        }
        XCTAssertNil(WindowsDiscardReview(copy, after: .init(reason: .unavailable, path: path + "2")))
        let refusal = WindowsRecycleFailure(reason: .unavailable, path: path)
        let note = copy.appendingPathComponent("shared")
        try bytes.write(to: note)
        let review = try XCTUnwrap(WindowsDiscardReview(copy, after: refusal))
        let aside = root.appendingPathComponent("aside", isDirectory: true)
        // Link the existing file to a sibling outside the reviewed tree.
        // Its directory listing stays unchanged. Verify this is a real NTFS
        // hard link and not a reparse point rejected by another safeguard.
        let sibling = root.appendingPathComponent("outside")
        let native = PathRules.windows.native(note.path)
        let linked = PathRules.windows.native(sibling.path).withCString(encodedAs: UTF16.self) { name in
            native.withCString(encodedAs: UTF16.self) { CreateHardLinkW(name, $0, nil) }
        }
        guard linked else { throw WindowsFileCalls.failure() }
        do {
            let handle = native.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(FILE_READ_ATTRIBUTES), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING),
                            DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
            defer { CloseHandle(handle) }
            var info = BY_HANDLE_FILE_INFORMATION()
            guard GetFileInformationByHandle(handle, &info) else { throw WindowsFileCalls.failure() }
            XCTAssertEqual(info.nNumberOfLinks, 2)
            XCTAssertEqual(info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_READONLY), 0)
        }
        // Creating a new name while the question is open invalidates the old consent.
        XCTAssertFalse(try review.discard(copy, settingAsideAt: aside))
        XCTAssertEqual(try Data(contentsOf: sibling), bytes)
        XCTAssertEqual(try Data(contentsOf: note), bytes)
        let confirmed = try XCTUnwrap(WindowsDiscardReview(copy, after: refusal))
        XCTAssertTrue(try confirmed.discard(copy, settingAsideAt: aside))
        XCTAssertFalse(fm.fileExists(atPath: copy.path))
        XCTAssertEqual(try Data(contentsOf: sibling), bytes)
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

    func testReadOnlyFileInACopyIsNotMadeWritableForPermanentDiscard() throws {
        let copy = root.appendingPathComponent("task", isDirectory: true)
        try fm.createDirectory(at: copy, withIntermediateDirectories: true)
        let item = copy.appendingPathComponent("readonly.txt")
        try bytes.write(to: item)
        let path = PathRules.windows.native(item.path)
        let refusal = WindowsRecycleFailure(reason: .unavailable, path: PathRules.windows.native(copy.path))
        let approved = try XCTUnwrap(WindowsDiscardReview(copy, after: refusal))
        guard path.withCString(encodedAs: UTF16.self, { SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_READONLY)) }) else {
            throw WindowsFileCalls.failure()
        }
        defer { _ = path.withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_NORMAL)) } }
        let aside = root.appendingPathComponent("aside")
        XCTAssertFalse(try approved.discard(copy, settingAsideAt: aside))
        XCTAssertNotEqual(path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) } & DWORD(FILE_ATTRIBUTE_READONLY), 0)
        XCTAssertEqual(try Data(contentsOf: item), bytes)
        let current = try XCTUnwrap(WindowsDiscardReview(copy, after: refusal))
        XCTAssertTrue(try current.discard(copy, settingAsideAt: aside))
        XCTAssertFalse(fm.fileExists(atPath: copy.path))
        XCTAssertFalse(fm.fileExists(atPath: aside.path))
    }

    func testReviewedDiscardUnlinksOnlyTheApprovedReadOnlyHardLinkNames() throws {
        let copy = root.appendingPathComponent("links", isDirectory: true)
        try fm.createDirectory(at: copy, withIntermediateDirectories: true)
        let original = PathRules.windows.native(seed.path)
        for name in ["one", "two"] {
            let link = PathRules.windows.native(copy.appendingPathComponent(name).path)
            guard link.withCString(encodedAs: UTF16.self, { path in
                original.withCString(encodedAs: UTF16.self) { CreateHardLinkW(path, $0, nil) }
            }) else { throw WindowsFileCalls.failure() }
        }
        let flags = DWORD(FILE_ATTRIBUTE_READONLY | FILE_ATTRIBUTE_HIDDEN)
        guard original.withCString(encodedAs: UTF16.self, { SetFileAttributesW($0, flags) }) else { throw WindowsFileCalls.failure() }
        defer { _ = original.withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_NORMAL)) } }
        let identity = try XCTUnwrap(files.entry(at: seed))
        let refusal = WindowsRecycleFailure(reason: .pathTooLong, path: PathRules.windows.native(copy.path))
        let approved = try XCTUnwrap(WindowsDiscardReview(copy, after: refusal))
        XCTAssertTrue(try approved.discard(copy, settingAsideAt: root.appendingPathComponent("aside")))
        XCTAssertFalse(fm.fileExists(atPath: copy.path))
        XCTAssertEqual(try files.entry(at: seed), identity)
        XCTAssertEqual(try Data(contentsOf: seed), bytes)
        XCTAssertEqual(original.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) } & flags, flags)

        // Switching a clean copy uses ordinary staging cleanup.
        try fm.createDirectory(at: copy, withIntermediateDirectories: false)
        let alias = PathRules.windows.native(copy.appendingPathComponent("alias").path)
        guard alias.withCString(encodedAs: UTF16.self, { newName in
            original.withCString(encodedAs: UTF16.self) { CreateHardLinkW(newName, $0, nil) }
        }) else { throw WindowsFileCalls.failure() }
        try WorkspaceCopies().remove(copy)
        XCTAssertFalse(fm.fileExists(atPath: copy.path))
        XCTAssertEqual(original.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) } & flags, flags)
        XCTAssertEqual(try Data(contentsOf: seed), bytes)
    }

    func testReplacedChildAfterTheFirstUnlinkIsKeptWithTheReportedRemainder() throws {
        let copy = root.appendingPathComponent("copy", isDirectory: true)
        let aside = root.appendingPathComponent("reviewed", isDirectory: true)
        try fm.createDirectory(at: copy, withIntermediateDirectories: false)
        for name in ["one", "two"] { try bytes.write(to: copy.appendingPathComponent(name)) }
        let refusal = WindowsRecycleFailure(reason: .unsafeName, path: PathRules.windows.native(copy.path))
        let approved = try XCTUnwrap(WindowsDiscardReview(copy, after: refusal))
        let names = try WindowsTree.names(in: Array(try XCTUnwrap(WindowsLandingPath.extended(copy)).utf16))
        let next = aside.appendingPathComponent(String(decoding: try XCTUnwrap(names.last), as: UTF16.self))
        var removed = 0
        var replacement: TransactionFiles.Entry?
        XCTAssertThrowsError(try approved.discard(copy, settingAsideAt: aside) { handle in
            try WindowsRemoval.unlinkCopy(handle)
            removed += 1
            if removed == 1 {
                try self.fm.moveItem(at: next, to: self.root.appendingPathComponent("previous"))
                try self.bytes.write(to: next)
                replacement = try self.files.entry(at: next)
            }
        }) { error in
            XCTAssertEqual((error as? WindowsDiscardReview.Incomplete)?.path, PathRules.windows.native(aside.path))
        }
        XCTAssertEqual(removed, 1)
        XCTAssertFalse(fm.fileExists(atPath: copy.path))
        XCTAssertNotNil(replacement)
        XCTAssertEqual(try files.entry(at: next), replacement)
        XCTAssertEqual(try Data(contentsOf: next), bytes)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: aside.path), [next.lastPathComponent])
    }

    func testReplacingAnEmptyRootAfterReviewInvalidatesTheDecision() throws {
        let copy = root.appendingPathComponent("root", isDirectory: true)
        try fm.createDirectory(at: copy, withIntermediateDirectories: true)
        let refusal = WindowsRecycleFailure(reason: .pathTooLong, path: PathRules.windows.native(copy.path))
        let approved = try XCTUnwrap(WindowsDiscardReview(copy, after: refusal))
        try fm.moveItem(at: copy, to: root.appendingPathComponent("saved"))
        try fm.createDirectory(at: copy, withIntermediateDirectories: false)
        let other = try XCTUnwrap(files.entry(at: copy))
        XCTAssertFalse(try approved.discard(copy, settingAsideAt: root.appendingPathComponent("aside")))
        XCTAssertEqual(try files.entry(at: copy), other)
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
