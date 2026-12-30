import Foundation
import XCTest
import AIROOMFiles

final class TransactionFilesTests: XCTestCase {
    private let files = TransactionFiles()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("交易 🍵 \(UUID())")
    private var source: URL { root.appendingPathComponent("資料 %00") }
    private var target: URL { root.appendingPathComponent("目的") }

    override func setUpWithError() throws { try files.createPrivateDirectory(root) }
    override func tearDownWithError() throws { try files.removeDirectory(root) }

    func testEntryEqualityRequiresKindVolumeAndNumber() {
        typealias Entry = TransactionFiles.Entry
        let original = Entry(kind: .regular, volume: 1, number: 2)
        XCTAssertNotEqual(original, Entry(kind: .regular, volume: 2, number: 2))
        XCTAssertNotEqual(original, Entry(kind: .regular, volume: 1, number: 3))
        XCTAssertNotEqual(original, Entry(kind: .other, volume: 1, number: 2))
    }

    func testPrivateStageAndWriteNewPreserveExistingMarker() throws {
        XCTAssertEqual(try files.entry(at: root)?.kind, .directory)
        #if !os(Windows)
        let mode = try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o700)
        #endif
        try files.writeNew(Data([1]), to: source)
        XCTAssertThrowsError(try files.writeNew(Data([2]), to: source))
        XCTAssertEqual(try files.read(source), Data([1]))
        XCTAssertEqual(try files.children(of: root).map(\.lastPathComponent), [source.lastPathComponent])
    }

    func testExclusiveHardLinkHasSameIdentityAndUnlinkIsIdempotent() throws {
        XCTAssertNil(try files.entry(at: source))
        try files.writeNew(Data([1]), to: source)
        let original = try XCTUnwrap(files.entry(at: source))
        XCTAssertEqual(original.kind, .regular)
        try files.linkExclusive(from: source, to: target)
        XCTAssertEqual(try files.entry(at: target), original)
        XCTAssertThrowsError(try files.linkExclusive(from: source, to: target))
        try files.unlinkIfPresent(target)
        try files.unlinkIfPresent(target)
        XCTAssertNil(try files.entry(at: target))
        XCTAssertEqual(try files.entry(at: source), original)
        XCTAssertEqual(try files.read(source), Data([1]))
    }

    func testDroppingOneLinkRequiresTwoDifferentNamesForTheExpectedFile() throws {
        let bytes = Data([1, 2, 3])
        try files.writeNew(bytes, to: source)
        let original = try XCTUnwrap(files.entry(at: source))
        try files.linkExclusive(from: source, to: target)
        let unrelated = root.appendingPathComponent("different")
        try files.writeNew(bytes, to: unrelated)
        try files.linkExclusive(from: unrelated, to: root.appendingPathComponent("third"))
        XCTAssertThrowsError(try files.unlinkDuplicate(target, keeping: target, matching: original))
        XCTAssertThrowsError(try files.unlinkDuplicate(target, keeping: unrelated, matching: original))
        XCTAssertThrowsError(try files.unlinkDuplicate(unrelated, keeping: source, matching: original))
        for wrong in [
            TransactionFiles.Entry(kind: .other, volume: original.volume, number: original.number, upperNumber: original.upperNumber),
            .init(kind: .regular, volume: original.volume ^ 1, number: original.number, upperNumber: original.upperNumber),
            .init(kind: .regular, volume: original.volume, number: original.number ^ 1, upperNumber: original.upperNumber),
            .init(kind: .regular, volume: original.volume, number: original.number, upperNumber: original.upperNumber ^ 1)
        ] {
            XCTAssertThrowsError(try files.unlinkDuplicate(target, keeping: source, matching: wrong))
        }
        XCTAssertEqual(try files.entry(at: target), original)
        XCTAssertEqual(try files.read(unrelated), bytes)
        try files.unlinkDuplicate(target, keeping: source, matching: original)
        XCTAssertNil(try files.entry(at: target))
        XCTAssertThrowsError(try files.unlinkDuplicate(source, keeping: target, matching: original))
        XCTAssertEqual(try files.entry(at: source), original)
        XCTAssertEqual(try files.read(source), bytes)
    }

    #if os(Windows)
    func testAnotherSpellingOfTheSameLinkCannotStandInForTheRetainedName() throws {
        let item = root.appendingPathComponent("item")
        try files.writeNew(Data([3]), to: item)
        let original = try XCTUnwrap(files.entry(at: item))
        try files.linkExclusive(from: item, to: target)
        for alias in ["ITEM", "item::$DATA", "item:stream"] {
            XCTAssertThrowsError(try files.unlinkDuplicate(item, keeping: root.appendingPathComponent(alias), matching: original))
        }
        XCTAssertEqual(try files.entry(at: item), original)
        XCTAssertEqual(try files.entry(at: target), original)
    }
    #endif

    func testDoesNotFollowFinalSymlinkEvenWhenDangling() throws {
        try files.writeNew(Data([3]), to: source)
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: source)
        XCTAssertEqual(try files.entry(at: target)?.kind, .other)
        try files.unlinkIfPresent(source)
        XCTAssertEqual(try files.entry(at: target)?.kind, .other)
    }

    func testInvalidPathCannotRemoveLiteralPercentZero() throws {
        // Some Foundation implementations strip a trailing NUL when appending a component.
        // Construct an encoded URL so the operation really receives the invalid path.
        let bad = try XCTUnwrap(URL(string: root.appendingPathComponent("資料 ").absoluteString + "%00"))
        XCTAssertTrue(bad.path(percentEncoded: true).hasSuffix("%00"))
        try files.writeNew(Data([4]), to: source)
        XCTAssertThrowsError(try files.unlinkIfPresent(bad))
        XCTAssertThrowsError(try files.entry(at: bad))
        XCTAssertThrowsError(try files.linkExclusive(from: source, to: bad))
        XCTAssertEqual(try files.read(source), Data([4]))
    }

    func testLockPropagatesBodyFailureAndDoesNotFollowWindowsLockLink() throws {
        enum Stop: Error { case requested }
        XCTAssertThrowsError(try files.withExclusiveAccess(to: root) { throw Stop.requested }) {
            XCTAssertTrue($0 is Stop)
        }
        #if os(Windows)
        let lock = root.appendingPathComponent(".airoom-material.lock")
        try files.unlinkIfPresent(lock)
        try files.writeNew(Data([8]), to: source)
        try FileManager.default.createSymbolicLink(at: lock, withDestinationURL: source)
        XCTAssertThrowsError(try files.withExclusiveAccess(to: root) { XCTFail("locked a reparse point") })
        XCTAssertEqual(try files.read(source), Data([8]))
        #endif
    }
}
