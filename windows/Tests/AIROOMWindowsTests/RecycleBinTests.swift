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
