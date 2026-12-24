@testable import AIROOMFiles
import Foundation
import WinSDK
import XCTest

/// Uses the real Recycle Bin of the drive with the temporary folder. Every test
/// takes exactly its own items out again.
final class RecycleBinTests: XCTestCase {
    private let fm = FileManager.default
    private var base: URL!

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("airoom-bin-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try WorkspaceCopies().remove(base) }

    /// `$Rname` holds the item and `$Iname`, beside it, where it came from.
    private func takeOut(_ item: URL) throws {
        XCTAssertTrue(item.path.lowercased().contains("$recycle.bin"), item.path)
        XCTAssertTrue(item.lastPathComponent.hasPrefix("$R"), item.path)
        let record = item.deletingLastPathComponent().appendingPathComponent("$I" + item.lastPathComponent.dropFirst(2))
        XCTAssertTrue(fm.fileExists(atPath: record.path), "Windows can put it back.")
        try WorkspaceCopies().remove(item)
        try fm.removeItem(at: record)
    }

    func testAFolderAndAFileGoToTheBinWhole() throws {
        let folder = base.appendingPathComponent("專案 🍵"), file = folder.appendingPathComponent("deep/note.txt")
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("content".utf8).write(to: file)
        let single = base.appendingPathComponent("single.txt")
        try Data("one".utf8).write(to: single)
        let moved = try SystemTrash().move(folder), movedFile = try SystemTrash().move(single)
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        XCTAssertFalse(fm.fileExists(atPath: single.path))
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent("deep/note.txt")), Data("content".utf8))
        XCTAssertEqual(try Data(contentsOf: movedFile), Data("one".utf8))
        try takeOut(moved)
        try takeOut(movedFile)
    }

    /// Windows says beforehand that it would delete the item for good, as with a
    /// bin that is turned off or a drive without one. The item must stay.
    func testNothingIsDeletedWhenThereIsNoBin() throws {
        let folder = base.appendingPathComponent("keep")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("content".utf8).write(to: folder.appendingPathComponent("a.txt"))
        for item in [folder.appendingPathComponent("a.txt"), folder] {
            XCTAssertThrowsError(try SystemTrash().move(item, recycle: false)) { XCTAssertEqual(($0 as? CocoaError)?.code, .featureUnsupported) }
        }
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("a.txt")), Data("content".utf8))
        XCTAssertThrowsError(try SystemTrash().move(base.appendingPathComponent("not there")))
    }

    func testAnItemInUseStays() throws {
        let file = base.appendingPathComponent("open.txt")
        try Data("content".utf8).write(to: file)
        let handle = PathRules.windows.native(file.path).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        defer { CloseHandle(handle) }
        XCTAssertThrowsError(try SystemTrash().move(file))
        XCTAssertEqual(try Data(contentsOf: file), Data("content".utf8))
    }
}

enum RecycleBin {
    /// Removes the items that came from below `folder`, which must be a test's own.
    static func takeOut(from folder: URL) throws {
        precondition(folder.lastPathComponent.hasPrefix("airoom-"))
        var token: HANDLE?, size: DWORD = 0
        guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token) else { return }
        defer { CloseHandle(token) }
        GetTokenInformation(token, TokenUser, nil, 0, &size)
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { memory.deallocate() }
        guard GetTokenInformation(token, TokenUser, memory, size, &size) else { return }
        var text: LPWSTR?
        guard ConvertSidToStringSidW(memory.assumingMemoryBound(to: TOKEN_USER.self).pointee.User.Sid, &text), let text else { return }
        defer { LocalFree(text) }
        let bin = URL(fileURLWithPath: String(folder.path.prefix(2)) + "/$Recycle.Bin/" + String(decodingCString: text, as: UTF16.self), isDirectory: true)
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: bin.path)) ?? [] where name.hasPrefix("$I") {
            // Version, size and time, then the length of the path and the path itself.
            guard let record = try? Data(contentsOf: bin.appendingPathComponent(name)), record.count > 28 else { continue }
            let origin = String(decoding: record.dropFirst(28).withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }.prefix { $0 != 0 }, as: UTF16.self)
            guard origin.contains("\\" + folder.lastPathComponent + "\\") else { continue }
            let item = bin.appendingPathComponent("$R" + name.dropFirst(2))
            if files.fileExists(atPath: item.path) { try WorkspaceCopies().remove(item) }
            try files.removeItem(at: bin.appendingPathComponent(name))
        }
    }
}
