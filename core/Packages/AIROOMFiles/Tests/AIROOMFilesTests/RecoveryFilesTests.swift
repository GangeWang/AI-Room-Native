import AIROOMFiles
import Foundation
import XCTest

final class RecoveryFilesTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("recovery-🍵-\(UUID())")
    private let fm = FileManager.default
    private let copies = WorkspaceCopies()

    override func setUpWithError() throws { try copies.create(root, privateRoot: true) }
    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    func testIdentityFollowsOriginalAcrossMovesButNeverItsCopy() throws {
        let original = root.appendingPathComponent("原本 %00", isDirectory: true)
        let moved = root.appendingPathComponent("retained", isDirectory: true)
        XCTAssertNil(try DirectoryIdentity.read(original))
        try copies.snapshots.createPrivateTransaction(original)
        let identity = try XCTUnwrap(DirectoryIdentity.read(original))
        try copies.snapshots.write(Data([1]), to: original.appendingPathComponent("one"), atomic: true)
        XCTAssertEqual(try DirectoryIdentity.read(original), identity)
        try copies.move(original, to: moved)
        XCTAssertNil(try DirectoryIdentity.read(original))
        XCTAssertEqual(try DirectoryIdentity.read(moved), identity)
        try copies.copy(moved, to: original)
        XCTAssertNotEqual(try DirectoryIdentity.read(original), identity)
        XCTAssertEqual(try DirectoryIdentity.read(moved), identity)
    }

    func testLinkFileAndDanglingLinkCannotProveMissingDirectory() throws {
        let folder = root.appendingPathComponent("folder")
        let link = root.appendingPathComponent("link")
        try copies.create(folder)
        try fm.createSymbolicLink(at: link, withDestinationURL: folder)
        XCTAssertThrowsError(try DirectoryIdentity.read(link))
        try fm.removeItem(at: folder)
        XCTAssertThrowsError(try DirectoryIdentity.read(link))
        try Data([1]).write(to: folder)
        XCTAssertThrowsError(try DirectoryIdentity.read(folder))
    }

    func testSnapshotInventorySkipsLinkedTreeAndComparesLinkTargets() throws {
        let a = root.appendingPathComponent("a")
        let b = root.appendingPathComponent("b")
        let outside = root.appendingPathComponent("retained")
        for folder in [a, b, outside] {
            try copies.create(folder)
            try copies.snapshots.write(Data([1]), to: folder.appendingPathComponent("item"), atomic: false)
        }
        for tree in [a, b] {
            try fm.createSymbolicLink(at: tree.appendingPathComponent("alias"), withDestinationURL: outside)
            XCTAssertEqual(try copies.snapshots.files(in: tree).keys.sorted(), ["item"])
        }
        XCTAssertTrue(try copies.snapshots.sameTree(a, b))
        let alias = b.appendingPathComponent("alias")
        try fm.removeItem(at: alias)
        try fm.createSymbolicLink(at: alias, withDestinationURL: a)
        XCTAssertFalse(try copies.snapshots.sameTree(a, b))
    }

    func testSnapshotComparisonChecksNameAndBytes() throws {
        let a = root.appendingPathComponent("first")
        let b = root.appendingPathComponent("second")
        try copies.create(a)
        try Data([1]).write(to: a.appendingPathComponent("f"))
        try copies.copy(a, to: b)
        XCTAssertTrue(try copies.snapshots.sameTree(a, b))
        try Data([2]).write(to: b.appendingPathComponent("f"))
        XCTAssertFalse(try copies.snapshots.sameTree(a, b))
        try copies.move(b.appendingPathComponent("f"), to: b.appendingPathComponent("g"))
        XCTAssertFalse(try copies.snapshots.sameTree(a, b))
    }

    func testNativeTrashFailureNeverDeletesAnItem() throws {
        let file = root.appendingPathComponent("original")
        try Data([42]).write(to: file)
        #if os(macOS) || os(Windows)
        // Both have a trash. RecycleBinTests covers a Windows drive without one.
        let invalid = try XCTUnwrap(URL(string: "https://example.invalid/file"))
        XCTAssertThrowsError(try SystemTrash().move(invalid)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteUnsupportedScheme)
        }
        #else
        XCTAssertThrowsError(try SystemTrash().move(file)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .featureUnsupported)
        }
        #endif
        XCTAssertEqual(try Data(contentsOf: file), Data([42]))
    }
}
