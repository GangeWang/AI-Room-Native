import Foundation
import XCTest
@testable import AIROOMFiles

/// The on-disk binding is portable. Win32 tests exercise these same records
/// with real volume IDs, descriptors, streams and exclusive handles.
final class OriginalRetentionTests: XCTestCase {
    private let id = UUID()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("retain-\(UUID())")
    private var directory: URL { root.appendingPathComponent("transaction-\(id)") }
    private let slots = ["before-0": "a.txt", "before-1": "sub/b.txt", "before-2": "c.txt", "after-2": "c.txt"]
    private let files = TransactionFiles()

    override func setUpWithError() throws {
        try files.createPrivateDirectory(root)
        try files.createPrivateDirectory(directory)
    }

    override func tearDownWithError() throws { try files.removeDirectory(root) }

    private func ledger(_ paths: [String: String]? = nil) throws -> OriginalRetention {
        try WorkspacePreparation(directory: directory, transaction: id, destinations: paths ?? slots).originals
    }

    private func file(_ byte: UInt8 = 1, cross: Bool = false) throws -> WindowsFileID {
        let volume = try XCTUnwrap(files.entry(at: directory)).volume
        return try WindowsFileID(volume: cross ? volume ^ 1 : volume,
                                 bytes: [UInt8](repeating: 7, count: 8) + [UInt8](repeating: byte, count: 8))
    }

    private func proof(cross: Bool = false) throws -> OriginalRetention.Proof {
        try .init(id: file(cross: cross), created: 123, modified: 456, attributes: 32,
                  access: Data([5]), streams: [Data([1]): Data(), Data([2]): Data([42])])
    }

    func testSeveralDeletionsAndReverseExchangeSurviveReopenInTheirOwnLocations() throws {
        let first = try ledger().begin(proof(), path: "a.txt", snapshot: directory.appendingPathComponent("before-0"))
        let second = try ledger().begin(proof(cross: true), path: "sub/b.txt", snapshot: directory.appendingPathComponent("before-1"))
        let exchange = try ledger().begin(proof(), path: "c.txt", snapshot: directory.appendingPathComponent("after-2"),
                                          installed: file(2))
        let reopened = try ledger().pending()
        XCTAssertEqual(Set(reopened.map(\.path)), Set(slots.values))
        let home = root.appendingPathComponent("project")
        for item in [first, second, exchange] {
            let saved = try XCTUnwrap(reopened.first { $0.path == item.path })
            XCTAssertEqual(saved.receipt, item.receipt)
            let file = home.appendingPathComponent(item.path)
            let expected = item.path == "a.txt" ? directory : file.deletingLastPathComponent()
            XCTAssertEqual(saved.location(for: file).deletingLastPathComponent().path, expected.path)
            XCTAssertEqual(saved.replacement?.lastPathComponent, item.path == "c.txt" ? "before-2" : nil)
            XCTAssertThrowsError(try WorkspacePreparation.requireNoOriginals(in: directory))
            try ledger().finish(saved)
            XCTAssertThrowsError(try ledger().finish(saved))
        }
        XCTAssertTrue(try ledger().pending().isEmpty)
        try WorkspacePreparation.requireNoOriginals(in: directory)
    }

    func testUnknownSlotForeignSnapshotAndMismatchedTargetNeverCreateEvidence() throws {
        let current = try ledger(), prior = try proof()
        XCTAssertThrowsError(try current.begin(prior, path: "a.txt", snapshot: root.appendingPathComponent("before-0")))
        XCTAssertThrowsError(try current.begin(prior, path: "wrong", snapshot: directory.appendingPathComponent("before-0")))
        XCTAssertThrowsError(try current.begin(prior, path: "a.txt", snapshot: directory.appendingPathComponent("before-4")))
        XCTAssertThrowsError(try current.begin(prior, path: "c.txt", snapshot: directory.appendingPathComponent("before-2")))
        for bad in [try file(), try file(2, cross: true)] {
            XCTAssertThrowsError(try current.begin(prior, path: "c.txt", snapshot: directory.appendingPathComponent("before-2"),
                                                    installed: bad))
        }
        XCTAssertTrue(try current.pending().isEmpty)
    }

    func testUntrustedReceiptCannotSelectAnotherTargetOrReplaceTheProofBeingRetired() throws {
        let current = try ledger(), frozen = directory.appendingPathComponent("before-2")
        let original = try current.begin(proof(), path: "c.txt", snapshot: frozen, installed: file(2))
        let record = directory.appendingPathComponent(original.receipt.record)
        let bytes = try Data(contentsOf: record)
        XCTAssertThrowsError(try ledger(["before-2": "c.txt", "after-2": "other.txt"]).pending())
        XCTAssertThrowsError(try ledger(["before-2": original.receipt.name, "after-2": original.receipt.name]).pending())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        for key in ["transaction", "token"] {
            let saved = object[key]
            object[key] = UUID().uuidString
            try JSONSerialization.data(withJSONObject: object).write(to: record)
            XCTAssertThrowsError(try current.pending())
            object[key] = saved
        }
        var detail = try XCTUnwrap(object["original"] as? [String: Any])
        detail["modified"] = 789
        object["original"] = detail
        try JSONSerialization.data(withJSONObject: object).write(to: record)
        XCTAssertThrowsError(try current.finish(original))
        XCTAssertNotNil(try files.entry(at: record))
        try bytes.write(to: record)
        try current.finish(original)
    }

    func testReplacedTransactionDirectoryCannotBeUsedThroughOldHandle() throws {
        let old = try ledger()
        let item = try old.begin(proof(), path: "a.txt", snapshot: directory.appendingPathComponent("before-0"))
        let moved = root.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: directory, to: moved)
        try files.createPrivateDirectory(directory)
        try FileManager.default.copyItem(at: moved.appendingPathComponent(item.receipt.record),
                                         to: directory.appendingPathComponent(item.receipt.record))
        XCTAssertThrowsError(try old.pending())
        XCTAssertThrowsError(try old.finish(item))
        XCTAssertThrowsError(try old.begin(proof(), path: "a.txt", snapshot: directory.appendingPathComponent("before-0")))
        XCTAssertTrue(try files.entry(at: directory.appendingPathComponent(item.receipt.record)) != nil)
    }
}
