// Run from a disposable Mac test copy only. Never enumerate or empty the Trash.
import Foundation
import XCTest
import AIROOMFiles
@testable import AIROOMCore

final class MacTrashRoundTrip: XCTestCase {
    func testTrashAndReturnOriginalCopies() throws {
        let fm = FileManager.default
        let id = UUID()
        let root = fm.temporaryDirectory.appendingPathComponent("airoom-trash-\(id)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        let journal = store.projectJournal
        let copies = journal.copies(id)
        let original = root.appendingPathComponent("user-source")
        let bytes = Data(UUID().uuidString.utf8)
        try bytes.write(to: original)
        try fm.createDirectory(at: copies, withIntermediateDirectories: true)
        let name = "draft-\(id).txt"
        try bytes.write(to: copies.appendingPathComponent(name))
        var flow = ProjectFlow(id: id, title: "Trash QA", folder: original.path, members: [])
        flow.paused = false
        XCTAssertTrue(try journal.begin(flow, room: nil))
        let identity = try XCTUnwrap(DirectoryIdentity.read(copies))
        let moved = try SystemTrash().move(journal.verifiedCopies(id))
        // Only the path returned by macOS, with both the same directory identity
        // and our own unique marker, is eligible to be moved back.
        guard try DirectoryIdentity.read(moved) == identity,
              try Data(contentsOf: moved.appendingPathComponent(name)) == bytes else {
            return XCTFail("Could not verify QA destination")
        }
        do {
            let missing = try XCTUnwrap(journal.pending(in: SavedState()).first)
            XCTAssertTrue(missing.canDismiss)
            XCTAssertNil(missing.copies)
            XCTAssertThrowsError(try journal.verifiedCopies(id))
            XCTAssertEqual(try Data(contentsOf: original), bytes)
        } catch {
            try fm.moveItem(at: moved, to: copies)
            throw error
        }
        try fm.moveItem(at: moved, to: copies)
        XCTAssertFalse(fm.fileExists(atPath: moved.path))
        XCTAssertEqual(try journal.verifiedCopies(id), copies)
        let restored = try journal.restoring(id, into: SavedState())
        XCTAssertEqual(restored.projectFlows.map(\.id), [id])
        XCTAssertEqual(restored.projectFlows.first?.paused, true)
        XCTAssertEqual(try Data(contentsOf: copies.appendingPathComponent(name)), bytes)
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        try journal.clear(id)
        XCTAssertTrue(try journal.pending(in: SavedState()).isEmpty)
    }
}
