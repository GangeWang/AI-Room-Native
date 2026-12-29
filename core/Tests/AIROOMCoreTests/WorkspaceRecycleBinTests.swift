#if os(Windows)
import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

/// All handles, links and files in these cases belong to a fresh NTFS fixture.
final class WorkspaceRecycleBinTests: XCTestCase {
    private let fm = FileManager.default
    private let files = TransactionFiles()
    private let base = FileManager.default.temporaryDirectory.appendingPathComponent("bin501-\(UUID())", isDirectory: true)
    private var root: URL { base.appendingPathComponent("data", isDirectory: true) }
    private var bin: WorkspaceRecycleBin { WorkspaceRecycleBin(root: root) }
    private let bytes = Data("unsaved edits 🍵".utf8)

    override func setUpWithError() throws { try fm.createDirectory(at: root, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try WorkspaceCopies().remove(base) }

    private func makeCopy(_ parent: String = "desk/copies") throws -> URL {
        let url = root.appendingPathComponent("\(parent)/\(UUID())", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        try bytes.write(to: url.appendingPathComponent("note.txt"))
        return url
    }

    private func onlyItem() throws -> WorkspaceRecycleBin.Item {
        let list = try bin.contents()
        XCTAssertEqual(list.count, 1)
        return try XCTUnwrap(list.first)
    }

    private func expect(_ reason: WorkspaceRecycleBin.Failure, _ action: () throws -> Void, line: UInt = #line) {
        XCTAssertThrowsError(try action(), line: line) {
            XCTAssertEqual($0 as? WorkspaceRecycleBin.Failure, reason, "\($0)", line: line)
        }
    }

    func testLongWorkspaceReturnsToItsExactNameWithItsContentsAndIdentity() throws {
        let folder = try makeCopy()
        let long = try WindowsRecycleFixture.makeLongFile(in: folder, length: 300)
        let original = try XCTUnwrap(files.entry(at: folder))
        let child = try XCTUnwrap(files.entry(at: long))
        XCTAssertThrowsError(try SystemTrash().checkForRecycle(folder))
        let moved = try bin.move(folder)
        XCTAssertNil(try files.entry(at: folder))
        let item = try onlyItem()
        XCTAssertTrue(item.canRestore)
        XCTAssertEqual(item.sizeBytes, Int64(bytes.count + WindowsRecycleFixture.payload.count))
        XCTAssertNil(try bin.contents(includeSizes: false).first?.sizeBytes)
        XCTAssertEqual(item.original.path, folder.path)
        XCTAssertEqual(item.location.path, moved.path)
        XCTAssertEqual(try files.entry(at: moved), original)
        XCTAssertEqual(try files.entry(at: moved.appendingPathComponent(long.lastPathComponent)), child)
        XCTAssertEqual(try onlyItem(), item)

        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let other = folder.appendingPathComponent("owner.txt")
        try bytes.write(to: other)
        expect(.occupied) { try bin.restore(item.id) }
        XCTAssertEqual(try Data(contentsOf: other), bytes)
        XCTAssertEqual(try onlyItem(), item)
        try fm.moveItem(at: folder, to: base.appendingPathComponent("new work"))
        try bin.restore(item.id)
        XCTAssertTrue(try bin.contents().isEmpty)
        XCTAssertEqual(try files.entry(at: folder), original)
        XCTAssertEqual(try files.entry(at: long), child)
        XCTAssertEqual(try WindowsRecycleFixture.read(long), WindowsRecycleFixture.payload)
    }

    func testLongNamesCannotHideAReaderThatBlocksACommandMove() throws {
        let area = base.appendingPathComponent(".airoom-wip", isDirectory: true)
        let work = area.appendingPathComponent("branch", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let long = try WindowsRecycleFixture.makeLongFile(in: work, length: 300)
        let other = work.appendingPathComponent("z-pack.idx")
        try bytes.write(to: other)
        let bin = WorkspaceRecycleBin(commandArea: area, worktree: work)
        let identity = try bin.checkMove(work)
        XCTAssertTrue(try bin.contents().isEmpty)
        do {
            let release = try WindowsFileFixture.sharingReader(of: other)
            defer { release() }
            expect(.busy) { _ = try bin.checkMove(work) }
            expect(.busy) { try bin.move(work, matching: identity) }
            XCTAssertEqual(try files.entry(at: work), identity)
            XCTAssertTrue(try bin.contents().isEmpty)
        }
        try bin.move(work, matching: identity)
        let item = try XCTUnwrap(bin.contents().first)
        try bin.restore(item.id)
        XCTAssertEqual(try WindowsRecycleFixture.read(long), WindowsRecycleFixture.payload)
        XCTAssertEqual(try Data(contentsOf: other), bytes)
    }

    func testWorktreesSharingOneBinAreIsolatedByNameAndRegistration() throws {
        let area = base.appendingPathComponent(".airoom-wip", isDirectory: true)
        let a = area.appendingPathComponent("A", isDirectory: true)
        let b = area.appendingPathComponent("B", isDirectory: true)
        for work in [a, b] {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            try bytes.write(to: work.appendingPathComponent("note"))
        }
        let first = WorkspaceRecycleBin(commandArea: area, worktree: a)
        let second = WorkspaceRecycleBin(commandArea: area, worktree: b)
        expect(.unsafe) { try first.move(b) }
        expect(.unsafe) { try WorkspaceRecycleBin(commandArea: base, worktree: root).move(root) }
        expect(.unsafe) { try WorkspaceRecycleBin(commandArea: area, worktree: root).move(root) }

        let identity = try first.checkMove(a)
        var rejected: UUID?
        XCTAssertThrowsError(try first.move(a, matching: identity) { id in
            rejected = id
            throw CocoaError(.fileWriteUnknown)
        })
        XCTAssertNotNil(rejected)
        XCTAssertEqual(try files.entry(at: a), identity)
        XCTAssertTrue(try first.contents().isEmpty)
        XCTAssertTrue(try files.children(of: area.appendingPathComponent(".recycle", isDirectory: true)).isEmpty)
        var accepted: UUID?
        let location = try first.move(a, matching: identity) { id in
            XCTAssertEqual(try files.entry(at: a), identity)
            let slot = area.appendingPathComponent(".recycle/\(id.uuidString)")
            XCTAssertNotNil(try files.entry(at: slot.appendingPathComponent("receipt.json")))
            XCTAssertNil(try files.entry(at: slot.appendingPathComponent("item")))
            accepted = id
        }
        let id = try XCTUnwrap(accepted)
        XCTAssertEqual(location.deletingLastPathComponent().lastPathComponent, id.uuidString)
        XCTAssertEqual(try files.entry(at: location), identity)
        try second.move(b)
        let other = try XCTUnwrap(second.contents().first)
        XCTAssertEqual(try first.contents().map(\.id), [id])
        XCTAssertEqual(try second.contents().map(\.original.path), [b.path])
        XCTAssertTrue(try first.contents(ids: [other.id, try XCTUnwrap(rejected)]).isEmpty)
        XCTAssertEqual(try first.contents(ids: [id, UUID()], includeSizes: false).map(\.id), [id])
        expect(.unsafe) { try second.remove(id) }
        expect(.unsafe) { try first.restore(other.id) }
        try first.restore(id)
        try second.restore(other.id)
        XCTAssertEqual(try files.entry(at: a), identity)
        XCTAssertEqual(try Data(contentsOf: b.appendingPathComponent("note")), bytes)
    }

    func testPrivateGitDataMustMatchTheExactPreflightDirectory() throws {
        let data = base.appendingPathComponent("legacy", isDirectory: true)
        let git = data.appendingPathComponent("\(UUID()).git", isDirectory: true)
        let unowned = data.appendingPathComponent("repository.git", isDirectory: true)
        for folder in [git, unowned] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try bytes.write(to: folder.appendingPathComponent("HEAD"))
        }
        let legacy = WorkspaceRecycleBin(commandData: data, gitDirectory: git)
        expect(.unsafe) { try WorkspaceRecycleBin(commandData: data, gitDirectory: unowned).move(unowned) }
        let identity = try legacy.checkMove(git)
        let previous = base.appendingPathComponent("old", isDirectory: true)
        try fm.moveItem(at: git, to: previous)
        try fm.createDirectory(at: git, withIntermediateDirectories: false)
        expect(.unsafe) { try legacy.move(git, matching: identity) }
        XCTAssertTrue(try legacy.contents().isEmpty)
        try fm.moveItem(at: git, to: base.appendingPathComponent("new", isDirectory: true))
        try fm.moveItem(at: previous, to: git)
        try legacy.move(git, matching: identity)
        let item = try XCTUnwrap(legacy.contents().first)
        try legacy.restore(item.id)
        XCTAssertEqual(try files.entry(at: git), identity)
        XCTAssertEqual(try Data(contentsOf: git.appendingPathComponent("HEAD")), bytes)
        XCTAssertEqual(try Data(contentsOf: unowned.appendingPathComponent("HEAD")), bytes)
    }

    func testSizeSkipsJunctionsAndNeedsNoAccessToFileContents() throws {
        let folder = try makeCopy()
        let child = folder.appendingPathComponent("more", isDirectory: true)
        let other = base.appendingPathComponent("outside", isDirectory: true)
        for path in [child, other] {
            try fm.createDirectory(at: path, withIntermediateDirectories: false)
            try bytes.write(to: path.appendingPathComponent("note"))
        }
        try WindowsFileFixture.junction(at: child.appendingPathComponent("link"), to: other)
        let location = try bin.move(folder)
        let nested = location.appendingPathComponent("more", isDirectory: true)
        do {
            let release = try WindowsFileFixture.denyReading(of: nested.appendingPathComponent("note"))
            defer { release() }
            XCTAssertEqual(try onlyItem().sizeBytes, Int64(bytes.count * 2))
        }
        let original = try WindowsFileFixture.rules(of: nested)
        do {
            try WindowsFileFixture.setRules("D:P(D;;0x1;;;WD)(A;;FA;;;OW)", on: nested)
            defer { try? WindowsFileFixture.setRules(original, on: nested) }
            XCTAssertNil(try onlyItem().sizeBytes)
        }
        let measured = try onlyItem()
        XCTAssertEqual(measured.sizeBytes, Int64(bytes.count * 2))
        try bin.restore(measured.id)
        XCTAssertEqual(try Data(contentsOf: other.appendingPathComponent("note")), bytes)
    }

    func testAnOldButtonCannotRestoreOrEraseASecondTripToTheBin() throws {
        let folder = try makeCopy("flows")
        try bin.move(folder)
        let first = try onlyItem()
        try bin.restore(first.id)
        try bin.move(folder)
        let second = try onlyItem()
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertThrowsError(try bin.restore(first.id))
        XCTAssertThrowsError(try bin.remove(first.id))
        XCTAssertEqual(try onlyItem(), second)
        try bin.restore(second.id)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("note.txt")), bytes)
    }

    func testOnlyPrivateWorkspaceRootsCanBeMoved() throws {
        let desk = try makeCopy()
        let outside = base.appendingPathComponent("project", isDirectory: true)
        let command = root.appendingPathComponent(".airoom-wip/branch", isDirectory: true)
        let nested = desk.appendingPathComponent("work", isDirectory: true)
        for path in [outside, command, nested] {
            try fm.createDirectory(at: path, withIntermediateDirectories: true)
            try bytes.write(to: path.appendingPathComponent("safe"))
            XCTAssertThrowsError(try bin.move(path))
            XCTAssertEqual(try Data(contentsOf: path.appendingPathComponent("safe")), bytes)
        }
        XCTAssertThrowsError(try bin.move(root))
        XCTAssertThrowsError(try bin.move(desk.deletingLastPathComponent()))
        XCTAssertTrue(try bin.contents().isEmpty)
    }

    func testLegacyAndShortNamesCannotBothReceiveTheSameWorkspaceAfterRestore() throws {
        for parent in ["desk/copies", "desk/rounds", "flows"] {
            try checkAlias(parent, recycleLegacy: true)
            try checkAlias(parent, recycleLegacy: false)
        }
    }

    private func checkAlias(_ parent: String, recycleLegacy: Bool) throws {
        let directory = root.appendingPathComponent(parent, isDirectory: true)
        let id = UUID()
        let legacy = directory.appendingPathComponent(id.uuidString, isDirectory: true)
        let old = recycleLegacy ? legacy : try WorkspacePaths.resolve(directory, id, reserve: true)
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        try bytes.write(to: old.appendingPathComponent("pending"))
        let identity = try XCTUnwrap(files.entry(at: old))
        try bin.move(old)
        let item = try onlyItem()
        // A legacy receipt has no short-name reservation or stored short owner.
        let current = recycleLegacy ? try WorkspacePaths.resolve(directory, id, reserve: true) : legacy
        XCTAssertNotEqual(old.path, current.path)
        try fm.createDirectory(at: current, withIntermediateDirectories: false)
        let edit = current.appendingPathComponent("new")
        try Data("new edit".utf8).write(to: edit)
        expect(.occupied) { try bin.restore(item.id) }
        XCTAssertEqual(try WorkspacePaths.resolve(directory, id).path, current.path)
        XCTAssertEqual(try Data(contentsOf: edit), Data("new edit".utf8))
        XCTAssertNil(try files.entry(at: old))
        XCTAssertEqual(try onlyItem(), item)
        XCTAssertEqual(try files.entry(at: item.location), identity)
        try fm.moveItem(at: current, to: base.appendingPathComponent(UUID().uuidString))
        // Moving the new copy aside leaves a reservation, not an occupied slot.
        try bin.restore(item.id)
        XCTAssertEqual(try WorkspacePaths.resolve(directory, id).path, old.path)
        XCTAssertEqual(try files.entry(at: old), identity)
        XCTAssertEqual(try Data(contentsOf: old.appendingPathComponent("pending")), bytes)
        XCTAssertTrue(try bin.contents().isEmpty)
    }

    func testLegacyRestoreDistinguishesAnUnrelatedSuffixFromAnOccupiedExtendedName() throws {
        let owner = try XCTUnwrap(UUID(uuidString: "20000000-0000-4000-A000-20001234ABCD"))
        let other = try XCTUnwrap(UUID(uuidString: "10000000-0000-4000-A000-10001234ABCD"))
        let parent = root.appendingPathComponent("desk/copies", isDirectory: true)
        let legacy = parent.appendingPathComponent(owner.uuidString, isDirectory: true)
        try fm.createDirectory(at: legacy, withIntermediateDirectories: true)
        try bytes.write(to: legacy.appendingPathComponent("draft"))
        try bin.move(legacy)
        let unrelated = try WorkspacePaths.resolve(parent, other, reserve: true)
        try fm.createDirectory(at: unrelated, withIntermediateDirectories: false)
        let first = try onlyItem()
        try bin.restore(first.id)
        XCTAssertEqual(try WorkspacePaths.resolve(parent, owner).path, legacy.path)
        try bin.move(legacy)
        let extended = try WorkspacePaths.resolve(parent, owner, reserve: true)
        XCTAssertEqual(extended.lastPathComponent, "20001234ABCD")
        try fm.createDirectory(at: extended, withIntermediateDirectories: false)
        let second = try onlyItem()
        expect(.occupied) { try bin.restore(second.id) }
        XCTAssertEqual(try onlyItem(), second)
        XCTAssertEqual(try Data(contentsOf: second.location.appendingPathComponent("draft")), bytes)
        XCTAssertEqual(try WorkspacePaths.resolve(parent, owner).path, extended.path)
        XCTAssertEqual(try WorkspacePaths.resolve(parent, other).path, unrelated.path)
    }

    func testAnUnownedShortFolderCannotBeHiddenByRestoringALegacyCopy() throws {
        let old = try makeCopy()
        let parent = old.deletingLastPathComponent()
        let id = try XCTUnwrap(UUID(uuidString: old.lastPathComponent))
        try bin.move(old)
        let item = try onlyItem()
        let unowned = try WorkspacePaths.resolve(parent, id)
        try fm.createDirectory(at: unowned, withIntermediateDirectories: false)
        let edit = unowned.appendingPathComponent("do-not-touch")
        try bytes.write(to: edit)
        expect(.unsafe) { try bin.restore(item.id) }
        XCTAssertNil(try files.entry(at: old))
        XCTAssertEqual(try Data(contentsOf: edit), bytes)
        XCTAssertEqual(try onlyItem(), item)
    }

    func testReplacingTheOriginalParentBlocksRestoreButAllowsConfirmedCleanup() throws {
        let folder = try makeCopy("desk/rounds")
        let parent = folder.deletingLastPathComponent()
        try bin.move(folder)
        let item = try onlyItem()
        try fm.moveItem(at: parent, to: base.appendingPathComponent("previous"))
        XCTAssertThrowsError(try bin.restore(item.id))
        XCTAssertNil(try files.entry(at: parent))
        try fm.createDirectory(at: parent, withIntermediateDirectories: false)
        expect(.unsafe) { try bin.restore(item.id) }
        XCTAssertNil(try files.entry(at: folder))
        XCTAssertEqual(try Data(contentsOf: item.location.appendingPathComponent("note.txt")), bytes)
        try bin.remove(item.id)
        XCTAssertNil(try files.entry(at: item.location))
        XCTAssertTrue(try files.children(of: parent).isEmpty)
        XCTAssertTrue(try bin.contents().isEmpty)
    }

    func testAnotherDirectoryAtTheSameBinPathCannotBeRestoredOrErased() throws {
        let folder = try makeCopy()
        let location = try bin.move(folder)
        let item = try onlyItem()
        let saved = base.appendingPathComponent("saved")
        try fm.moveItem(at: location, to: saved)
        try fm.createDirectory(at: location, withIntermediateDirectories: false)
        let unrelated = location.appendingPathComponent("other")
        try bytes.write(to: unrelated)
        expect(.unsafe) { try bin.restore(item.id) }
        expect(.unsafe) { try bin.remove(item.id) }
        XCTAssertNil(try files.entry(at: folder))
        XCTAssertEqual(try Data(contentsOf: unrelated), bytes)
        XCTAssertEqual(try Data(contentsOf: saved.appendingPathComponent("note.txt")), bytes)
    }

    func testEditingTheReceiptCannotRedirectARestoreToAnotherValidName() throws {
        let folder = try makeCopy()
        let location = try bin.move(folder)
        let item = try onlyItem()
        let ticket = location.deletingLastPathComponent().appendingPathComponent("receipt.json")
        let previous = try String(contentsOf: ticket, encoding: .utf8)
        let other = folder.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let edited = previous.replacingOccurrences(of: folder.lastPathComponent, with: other.lastPathComponent)
        XCTAssertNotEqual(edited, previous)
        try Data(edited.utf8).write(to: ticket)
        expect(.unsafe) { try bin.restore(item.id) }
        expect(.unsafe) { try bin.remove(item.id) }
        XCTAssertNil(try files.entry(at: other))
        XCTAssertNil(try files.entry(at: folder))
        XCTAssertEqual(try Data(contentsOf: location.appendingPathComponent("note.txt")), bytes)
    }

    func testTicketWithoutItsPayloadCannotActOnTheOriginalAfterAnInterruption() throws {
        let folder = try makeCopy()
        let location = try bin.move(folder)
        let item = try onlyItem()
        // Same durable state as an interruption after flushing the ticket
        // but before the move, or after restoring before retiring metadata.
        try fm.moveItem(at: location, to: folder)
        XCTAssertTrue(try bin.contents().isEmpty)
        expect(.missing) { try bin.remove(item.id) }
        expect(.missing) { try bin.restore(item.id) }
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("note.txt")), bytes)
    }

    func testInterruptedPermanentCleanupCannotRestoreAnIncompleteWorkspace() throws {
        let folder = try makeCopy()
        let location = try bin.move(folder)
        let item = try onlyItem()
        let interrupted = location.deletingLastPathComponent().appendingPathComponent("removing", isDirectory: true)
        try fm.moveItem(at: location, to: interrupted)
        let pending = try onlyItem()
        XCTAssertEqual(pending.id, item.id)
        XCTAssertFalse(pending.canRestore)
        XCTAssertEqual(pending.location.path, interrupted.path)
        expect(.incomplete) { try bin.restore(pending.id) }
        XCTAssertNil(try files.entry(at: folder))
        XCTAssertEqual(try Data(contentsOf: interrupted.appendingPathComponent("note.txt")), bytes)
        try bin.remove(pending.id)
        XCTAssertNil(try files.entry(at: interrupted))
        XCTAssertTrue(try bin.contents().isEmpty)
    }

    func testAReservationWithTheSameSuffixButAnotherOwnerCannotReceiveTheCopy() throws {
        let first = try XCTUnwrap(UUID(uuidString: "F1000000-0000-4000-A000-0000CCDDEEFF"))
        let other = try XCTUnwrap(UUID(uuidString: "F2000000-0000-4000-A000-0000CCDDEEFF"))
        let parent = root.appendingPathComponent("desk/copies", isDirectory: true)
        let folder = try WorkspacePaths.resolve(parent, first, reserve: true)
        let marker = parent.appendingPathComponent(".id-" + folder.lastPathComponent)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try bytes.write(to: folder.appendingPathComponent("note.txt"))
        try bin.move(folder)
        let item = try onlyItem()
        try Data(other.uuidString.utf8).write(to: marker)
        XCTAssertEqual(try WorkspacePaths.identifier(of: folder), other)
        expect(.unsafe) { try bin.restore(item.id) }
        XCTAssertNil(try files.entry(at: folder))
        XCTAssertEqual(try onlyItem(), item)
        try Data(first.uuidString.utf8).write(to: marker)
        try bin.restore(item.id)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("note.txt")), bytes)
    }

    func testProjectJournalChecksBothReservationsAndRefusesExternalHardLinks() throws {
        let projectID = try XCTUnwrap(UUID(uuidString: "F1000000-0000-4000-A000-00001234ABCD"))
        let roundID = try XCTUnwrap(UUID(uuidString: "F1000000-0000-4000-A000-0000CCDDEEFF"))
        let project = try WorkspacePaths.project(root, projectID, create: true)
        let rounds = WorkspacePaths.stages(in: project, tasks: false)
        let round = try WorkspacePaths.resolve(rounds, roundID, reserve: true)
        try fm.createDirectory(at: round, withIntermediateDirectories: false)
        let journal = round.appendingPathComponent("write-back.json")
        let shared = base.appendingPathComponent("shared")
        try bytes.write(to: journal)
        try files.linkExclusive(from: journal, to: shared)
        expect(.unsafe) { try bin.move(journal) }
        XCTAssertEqual(try Data(contentsOf: shared), bytes)
        try fm.removeItem(at: shared)
        try bin.move(journal)
        let item = try onlyItem()
        XCTAssertEqual(item.sizeBytes, Int64(bytes.count))
        for (name, owner) in [(project, projectID), (round, roundID)] {
            let marker = name.deletingLastPathComponent().appendingPathComponent(".id-" + name.lastPathComponent)
            let other = owner.uuidString.replacingOccurrences(of: "F1000000-", with: "F2000000-")
            try Data(other.utf8).write(to: marker)
            expect(.unsafe) { try bin.restore(item.id) }
            XCTAssertNil(try files.entry(at: journal))
            XCTAssertEqual(try Data(contentsOf: item.location), bytes)
            try Data(owner.uuidString.utf8).write(to: marker)
        }
        try bin.restore(item.id)
        XCTAssertEqual(try Data(contentsOf: journal), bytes)
    }

    func testRetainedSnapshotKeepsTheOriginalRoundOwner() throws {
        let owner = try XCTUnwrap(UUID(uuidString: "F1000000-0000-4000-A000-0000CCDDEEFF"))
        let rounds = root.appendingPathComponent("desk/rounds", isDirectory: true)
        let round = try WorkspacePaths.resolve(rounds, owner, reserve: true)
        let retained = rounds.appendingPathComponent("keep-\(round.lastPathComponent)-012345ABCDEF", isDirectory: true)
        try fm.createDirectory(at: retained, withIntermediateDirectories: false)
        try bin.move(retained)
        let item = try onlyItem()
        XCTAssertEqual(item.sizeBytes, 0)
        let marker = rounds.appendingPathComponent(".id-" + round.lastPathComponent)
        try Data("F2000000-0000-4000-A000-0000CCDDEEFF".utf8).write(to: marker)
        expect(.unsafe) { try bin.restore(item.id) }
        XCTAssertNil(try files.entry(at: retained))
        try Data(owner.uuidString.utf8).write(to: marker)
        try bin.restore(item.id)
        XCTAssertNotNil(try files.entry(at: retained))
    }

    func testJunctionAtAnAncestorCannotRedirectTheMoveOrRestore() throws {
        let folder = try makeCopy()
        let parent = folder.deletingLastPathComponent()
        let moved = base.appendingPathComponent("parent", isDirectory: true)
        try fm.moveItem(at: parent, to: moved)
        try WindowsFileFixture.junction(at: parent, to: moved)
        XCTAssertThrowsError(try bin.move(folder))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("note.txt")), bytes)
        try WorkspaceCopies().remove(parent)
        try fm.moveItem(at: moved, to: parent)
        try bin.move(folder)
        let item = try onlyItem()
        try fm.moveItem(at: parent, to: moved)
        try WindowsFileFixture.junction(at: parent, to: moved)
        XCTAssertThrowsError(try bin.restore(item.id))
        XCTAssertTrue(try files.children(of: moved).isEmpty)
        XCTAssertEqual(try onlyItem(), item)
        try bin.remove(item.id)
        XCTAssertTrue(try files.children(of: moved).isEmpty)
    }

    func testAJunctionCannotReplaceTheStoredDirectoryOrItsSlot() throws {
        let folder = try makeCopy()
        let location = try bin.move(folder)
        let item = try onlyItem()
        let target = base.appendingPathComponent("target", isDirectory: true)
        try fm.moveItem(at: location, to: target)
        // Even a junction to the original object must not be followed.
        try WindowsFileFixture.junction(at: location, to: target)
        XCTAssertThrowsError(try bin.restore(item.id))
        XCTAssertThrowsError(try bin.remove(item.id))
        try WorkspaceCopies().remove(location)
        try fm.moveItem(at: target, to: location)
        let slot = location.deletingLastPathComponent()
        try fm.moveItem(at: slot, to: target)
        try WindowsFileFixture.junction(at: slot, to: target)
        XCTAssertThrowsError(try bin.restore(item.id))
        XCTAssertThrowsError(try bin.remove(item.id))
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("item/note.txt")), bytes)
    }

    func testConfirmedRemovalDoesNotTouchExternalHardLinksOrJunctionTargets() throws {
        let folder = try makeCopy()
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        let shared = outside.appendingPathComponent("pack")
        try bytes.write(to: shared)
        let identity = try XCTUnwrap(files.entry(at: shared))
        try files.linkExclusive(from: shared, to: folder.appendingPathComponent("alias"))
        try WindowsFileFixture.setAttributes(shared, readOnly: true, hidden: true)
        defer { try? WindowsFileFixture.setAttributes(shared, readOnly: false, hidden: false) }
        try WindowsFileFixture.junction(at: folder.appendingPathComponent("attached"), to: outside)
        let location = try bin.move(folder)
        let item = try onlyItem()
        try bin.remove(item.id)
        XCTAssertNil(try files.entry(at: location))
        XCTAssertEqual(try files.entry(at: shared), identity)
        XCTAssertEqual(try Data(contentsOf: shared), bytes)
        XCTAssertTrue(try WindowsFileFixture.isHidden(shared))
        XCTAssertThrowsError(try Data("change".utf8).write(to: shared))
        XCTAssertEqual(try Data(contentsOf: shared), bytes)
    }
}
#endif
