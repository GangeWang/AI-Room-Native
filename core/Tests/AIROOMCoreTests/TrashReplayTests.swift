import Foundation
import XCTest
@testable import AIROOMCore

/// Exercises the real journal on a temporary volume. The reversible move and
/// device key are local test doubles. No user project or desktop trash is used.
final class TrashReplayTests: XCTestCase {
    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("回復 🍵 \(UUID())")
    private var aside: URL { root.appendingPathComponent("retained", isDirectory: true) }
    private struct TestKey: StateProtector {
        func seal(_ data: Data) throws -> Data { Data([0xAD]) + Data(data.map { $0 ^ 0x42 }) }
        func open(_ data: Data) throws -> Data {
            guard data.first == 0xAD else { throw StateProtectionError.invalidCiphertext }
            return Data(data.dropFirst().map { $0 ^ 0x42 })
        }
    }
    private var journal: ProjectDeletionJournal {
        ProjectDeletionJournal(root: root, protector: TestKey(), write: { try $0.write(to: $1, options: .withoutOverwriting) })
    }

    override func setUpWithError() throws { try fm.createDirectory(at: aside, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    private func receipt(_ id: UUID) -> URL { root.appendingPathComponent(".pending-project-\(id)") }

    private func makeFlow() throws -> ProjectFlow {
        let id = UUID()
        var flow = ProjectFlow(id: id, title: "same title", folder: root.appendingPathComponent("source-\(id)").path, members: [])
        flow.roomID = UUID()
        flow.paused = false
        let room = TeamRoom(id: try XCTUnwrap(flow.roomID), title: "room", projectID: id)
        let folder = try WorkspacePaths.project(root, id, create: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([0, 42, 255]).write(to: folder.appendingPathComponent("未接受.txt"))
        XCTAssertTrue(try journal.begin(flow, room: room))
        return flow
    }

    private func move(_ file: URL) throws -> URL {
        let destination = aside.appendingPathComponent(UUID().uuidString)
        try fm.moveItem(at: file, to: destination)
        return destination
    }

    func testOriginalFolderMustReturnBeforeRestoring() throws {
        let flow = try makeFlow()
        let folder = try journal.verifiedCopies(flow.id)
        let moved = try move(folder)
        let missing = try XCTUnwrap(journal.pending(in: SavedState()).first)
        XCTAssertTrue(missing.canDismiss)
        XCTAssertNil(missing.copies)
        XCTAssertThrowsError(try journal.restoring(flow.id, into: SavedState()))
        try fm.copyItem(at: moved, to: folder)
        let replacement = try XCTUnwrap(journal.pending(in: SavedState()).first)
        XCTAssertNil(replacement.copies)
        XCTAssertFalse(replacement.canDismiss)
        XCTAssertThrowsError(try journal.verifiedCopies(flow.id))
        XCTAssertThrowsError(try journal.restoring(flow.id, into: SavedState()))
        XCTAssertThrowsError(try journal.dismiss(missing, in: SavedState()))
        _ = try move(folder)
        try fm.moveItem(at: moved, to: folder)
        XCTAssertEqual(try journal.verifiedCopies(flow.id), folder)
        let restored = try journal.restoring(flow.id, into: SavedState())
        XCTAssertEqual(restored.projectFlows.map(\.id), [flow.id])
        XCTAssertEqual(restored.projectFlows.first?.paused, true)
        XCTAssertEqual(restored.rooms.first(where: { $0.projectID == flow.id })?.id, flow.roomID)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("未接受.txt")), Data([0, 42, 255]))
        XCTAssertTrue(try journal.pending(in: restored).isEmpty)
        XCTAssertThrowsError(try journal.restoring(flow.id, into: restored))
    }

    func testMultipleReceiptsOnlyClearTheReviewedOne() throws {
        let first = try makeFlow(), second = try makeFlow()
        let moved = try move(journal.copies(first.id))
        let otherBytes = try Data(contentsOf: receipt(second.id))
        let pending = try journal.pending(in: SavedState())
        XCTAssertEqual(pending.map(\.id), [first.id, second.id].sorted { $0.uuidString < $1.uuidString })
        let item = try XCTUnwrap(pending.first { $0.id == first.id })
        try journal.dismiss(item, in: SavedState())
        try journal.dismiss(item, in: SavedState())
        XCTAssertFalse(fm.fileExists(atPath: receipt(first.id).path))
        XCTAssertEqual(try journal.pending(in: SavedState()).map(\.id), [second.id])
        XCTAssertEqual(try Data(contentsOf: receipt(second.id)), otherBytes)
        XCTAssertEqual(try journal.verifiedCopies(second.id), journal.copies(second.id))
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent("未接受.txt")), Data([0, 42, 255]))
    }

    func testStaleConfirmationCannotClearDifferentSealedBytes() throws {
        var flow = try makeFlow()
        let folder = journal.copies(flow.id)
        let moved = try move(folder)
        let item = try XCTUnwrap(journal.pending(in: SavedState()).first)
        try fm.moveItem(at: moved, to: folder)
        flow.paused.toggle()
        XCTAssertTrue(try journal.begin(flow, room: nil))
        let changed = try Data(contentsOf: receipt(flow.id))
        _ = try move(folder)
        XCTAssertThrowsError(try journal.dismiss(item, in: SavedState()))
        XCTAssertEqual(try Data(contentsOf: receipt(flow.id)), changed)
        let current = try XCTUnwrap(journal.pending(in: SavedState()).first)
        try journal.dismiss(current, in: SavedState())
        XCTAssertFalse(fm.fileExists(atPath: receipt(flow.id).path))
    }

    func testUnreadableAndCrossProjectReceiptsRemainUntouched() throws {
        let first = try makeFlow(), second = try makeFlow()
        let file = receipt(first.id)
        let secondBytes = try Data(contentsOf: receipt(second.id))
        for bytes in [Data([4, 5]), secondBytes] {
            try bytes.write(to: file)
            XCTAssertThrowsError(try journal.begin(first, room: nil))
            XCTAssertThrowsError(try journal.verifiedCopies(first.id))
            XCTAssertEqual(try Data(contentsOf: file), bytes)
            XCTAssertEqual(try journal.pending(in: SavedState()).map(\.id), [second.id])
        }
    }

    func testSymlinksCannotProveAbsenceOrOwnership() throws {
        let flow = try makeFlow()
        let folder = journal.copies(flow.id)
        let moved = try move(folder)
        let item = try XCTUnwrap(journal.pending(in: SavedState()).first)
        try fm.createSymbolicLink(at: folder, withDestinationURL: moved)
        XCTAssertThrowsError(try journal.verifiedCopies(flow.id))
        XCTAssertThrowsError(try journal.dismiss(item, in: SavedState()))
        XCTAssertFalse(try XCTUnwrap(journal.pending(in: SavedState()).first).canDismiss)
        try fm.removeItem(at: folder)
        try fm.moveItem(at: moved, to: folder)
        let flows = folder.deletingLastPathComponent()
        let retained = try move(flows)
        try fm.createSymbolicLink(at: flows, withDestinationURL: retained)
        XCTAssertThrowsError(try journal.restoring(flow.id, into: SavedState()))
        XCTAssertThrowsError(try journal.verifiedCopies(flow.id))
        XCTAssertTrue(fm.fileExists(atPath: receipt(flow.id).path))
    }

    func testInspectionErrorNeverAuthorizesDismissal() throws {
        let flow = try makeFlow()
        let original = try Data(contentsOf: receipt(flow.id))
        let moved = try move(journal.copies(flow.id))
        let item = try XCTUnwrap(journal.pending(in: SavedState()).first)
        XCTAssertTrue(item.canDismiss)
        let unavailable = ProjectDeletionJournal(root: root, protector: TestKey(), identify: { _ in
            throw CocoaError(.fileReadNoPermission)
        }, write: { _, _ in XCTFail("No write is allowed during inspection") })
        let blocked = try XCTUnwrap(unavailable.pending(in: SavedState()).first)
        XCTAssertNil(blocked.copies)
        XCTAssertFalse(blocked.canDismiss)
        XCTAssertThrowsError(try unavailable.dismiss(item, in: SavedState()))
        XCTAssertEqual(try Data(contentsOf: receipt(flow.id)), original)
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent("未接受.txt")), Data([0, 42, 255]))
    }

    func testMissingCopiesDoNotCreateAReceipt() throws {
        let flow = ProjectFlow(id: UUID(), title: "missing", folder: root.path, members: [])
        XCTAssertFalse(try journal.begin(flow, room: nil))
        XCTAssertFalse(fm.fileExists(atPath: receipt(flow.id).path))
    }

    func testReceiptPreservesFourIdentityFieldsAndRejectsChangedBirthTime() throws {
        let flow = try makeFlow()
        let file = receipt(flow.id)
        let sealed = try Data(contentsOf: file)
        XCTAssertEqual(sealed.first, 0xAD)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: TestKey().open(sealed)) as? [String: Any])
        var identity = try XCTUnwrap(object["identity"] as? [String: Any])
        XCTAssertEqual(Set(identity.keys), ["device", "inode", "birthSeconds", "birthNanoseconds"])
        let original = try XCTUnwrap(identity["birthNanoseconds"] as? Int)
        identity["birthNanoseconds"] = (original + 1) % 1_000_000_000
        object["identity"] = identity
        try TestKey().seal(JSONSerialization.data(withJSONObject: object)).write(to: file)
        XCTAssertThrowsError(try journal.verifiedCopies(flow.id))
        XCTAssertThrowsError(try journal.restoring(flow.id, into: SavedState()))
    }

    func testManualRecoveryStopsWhenJournalChangesBetweenMoves() throws {
        let file = root.appendingPathComponent("write-back.json")
        let data = Data(#"{"destination":"fixture","edits":[]}"#.utf8)
        try data.write(to: file)
        let first = root.appendingPathComponent("baseline-previous", isDirectory: true)
        let second = root.appendingPathComponent("baseline-next", isDirectory: true)
        for url in [first, second] { try fm.createDirectory(at: url, withIntermediateDirectories: false) }
        let revision = try DeskRecovery.journalSnapshot(file).revision
        var moved: [URL] = []
        let result = try DeskRecovery.archiveManualRecovery(journal: file, revision: revision, incompleteStage: nil) { url in
            moved.append(url)
            let destination = try self.move(url)
            if moved.count == 1 {
                _ = try self.move(file)
                try data.write(to: file)
            }
            return destination
        }
        XCTAssertEqual(moved, [first])
        XCTAssertEqual(result.remainingSnapshots, [second, file])
        XCTAssertTrue(fm.fileExists(atPath: second.path))
        XCTAssertEqual(try Data(contentsOf: file), data)
    }

    func testManualRecoveryRetriesRemainingItemsWithJournalLast() throws {
        let file = root.appendingPathComponent("write-back.json")
        try Data(#"{"destination":"fixture","edits":[]}"#.utf8).write(to: file)
        let revision = try DeskRecovery.journalSnapshot(file).revision
        let first = root.appendingPathComponent("baseline-previous", isDirectory: true)
        let second = root.appendingPathComponent("baseline-next", isDirectory: true)
        for url in [first, second] { try fm.createDirectory(at: url, withIntermediateDirectories: false) }
        var attempts: [URL] = []
        let failure = try DeskRecovery.archiveManualRecovery(journal: file, revision: revision, incompleteStage: nil) { url in
            attempts.append(url)
            if url == second { throw CocoaError(.fileWriteNoPermission) }
            return try self.move(url)
        }
        XCTAssertEqual(attempts, [first, second])
        XCTAssertEqual(failure.remainingSnapshots, [second, file])
        let ok = try DeskRecovery.archiveManualRecovery(journal: file, revision: revision, incompleteStage: nil) { url in
            attempts.append(url)
            return try self.move(url)
        }
        XCTAssertEqual(attempts, [first, second, second, file])
        XCTAssertEqual(ok.trashedSnapshots.count, 2)
        XCTAssertTrue(ok.remainingSnapshots.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: file.path))
    }
}
