#if os(Windows)
import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

/// Real directory junctions and receipts, created in an isolated NTFS tree.
final class WindowsRecycleRootTests: XCTestCase {
    private let base = FileManager.default.temporaryDirectory.appendingPathComponent("junction-\(UUID())", isDirectory: true)
    private let fm = FileManager.default
    private let files = TransactionFiles()
    private let edit = Data("keep this edit 🍵".utf8)
    private var data: URL { base.appendingPathComponent("data", isDirectory: true) }
    private var source: URL { base.appendingPathComponent("owner/project", isDirectory: true) }

    override func setUpWithError() throws {
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: data, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws { try WorkspaceCopies().remove(base) }

    private func owner(_ topic: Conversation) -> DeskWorkspace.RecycleOwner {
        .init(id: topic.id, agent: topic.agent, workFolder: topic.workFolder, lastMessage: topic.messages.last?.id)
    }

    private func exerciseDesk(root: URL, source: URL, beforeRestore: (WorkspaceRecycleBin.Item, SavedState) throws -> Void) throws {
        let topic = Conversation(agent: .claude, workFolder: source.path)
        let archive = SavedState(conversations: [topic])
        let desk = try WorkspaceRecyclePolicy.desk(in: root)
        try desk.beginRound(topic: topic.id, agent: topic.agent, original: source.path)
        let work = try desk.workingFolder(topic: topic.id, agent: topic.agent, original: source.path)
        let pending = work.appendingPathComponent("pending.txt")
        try edit.write(to: pending)
        let identity = try XCTUnwrap(files.entry(at: work))
        let stage = work.deletingLastPathComponent()
        let round = desk.roundDirectory(topic.id)
        _ = try desk.discard(topic: topic.id, owner: owner(topic))
        XCTAssertNil(try files.entry(at: stage))
        XCTAssertNil(try files.entry(at: round))
        let reopened = WorkspaceRecycleCatalog(root: root)
        XCTAssertTrue(try reopened.retainedOnOpen().isEmpty)
        let items = try reopened.contents()
        XCTAssertEqual(items.count, 2)
        let copy = try XCTUnwrap(items.first { $0.original.path == stage.path })
        let snapshot = try XCTUnwrap(items.first { $0.original.path == round.path })
        XCTAssertNotNil(copy.deskContext)
        XCTAssertNotNil(snapshot.deskContext)
        try beforeRestore(copy, archive)
        for item in [copy, snapshot] {
            let restored = try WindowsDeskRecycleContext.restoring(item, root: root, archive: archive) {
                try reopened.restore(item.id)
            }
            XCTAssertEqual(restored, topic.id)
        }
        XCTAssertTrue(try reopened.contents().isEmpty)
        XCTAssertEqual(try files.entry(at: work), identity)
        XCTAssertEqual(try Data(contentsOf: pending), edit)
        XCTAssertNil(try files.entry(at: source.appendingPathComponent("pending.txt")))
        XCTAssertTrue(desk.canUndo(topic: topic.id))
    }

    func testSourceJunctionCanRestoreOnlyToTheApprovedFolder() throws {
        let alias = base.appendingPathComponent("owner-link", isDirectory: true)
        let elsewhere = base.appendingPathComponent("other", isDirectory: true)
        try fm.createDirectory(at: elsewhere.appendingPathComponent("project"), withIntermediateDirectories: true)
        try WindowsFileFixture.junction(at: alias, to: source.deletingLastPathComponent())
        try exerciseDesk(root: data, source: alias.appendingPathComponent("project", isDirectory: true)) { item, archive in
            try WorkspaceCopies().remove(alias)
            try WindowsFileFixture.junction(at: alias, to: elsewhere)
            XCTAssertThrowsError(try WindowsDeskRecycleContext.restoring(item, root: data, archive: archive) {
                XCTFail("The selected name points to another folder now")
            })
            XCTAssertNotNil(try files.entry(at: item.location))
            XCTAssertNil(try files.entry(at: item.original))
            try WorkspaceCopies().remove(alias)
            try WindowsFileFixture.junction(at: alias, to: source.deletingLastPathComponent())
        }
    }

    func testSelectedAppRootJunctionCanMoveListAndRestoreWithoutLosingTheChosenName() throws {
        let alias = base.appendingPathComponent("data-link", isDirectory: true)
        try WindowsFileFixture.junction(at: alias, to: data)
        try exerciseDesk(root: alias, source: source) { item, _ in
            XCTAssertTrue(item.original.path.hasPrefix(alias.path))
            let physical = try XCTUnwrap(WorkspaceRecycleBin(root: data).contents().first { $0.id == item.id })
            XCTAssertEqual(try files.entry(at: physical.location), try files.entry(at: item.location))
        }
    }

    func testExplicitDiscardOfAnEditedCopyWithMissingSourcePermitsOnlyManualRecovery() throws {
        let topic = Conversation(agent: .claude, workFolder: source.path)
        let desk = try WorkspaceRecyclePolicy.desk(in: data)
        try desk.beginRound(topic: topic.id, agent: topic.agent, original: source.path)
        let work = desk.staging.workingDirectory(topic.id)
        let pending = work.appendingPathComponent("pending.txt")
        try edit.write(to: pending)
        let previous = base.appendingPathComponent("away", isDirectory: true)
        try fm.moveItem(at: source, to: previous)
        guard case .unappliedChanges = try desk.leaveFolder(topic: topic.id, changesListed: true, owner: owner(topic)) else {
            return XCTFail("Changing folders must not discard edits")
        }
        XCTAssertEqual(try Data(contentsOf: pending), edit)
        XCTAssertTrue(desk.canUndo(topic: topic.id))
        XCTAssertTrue(try WorkspaceRecycleCatalog(root: data).contents().isEmpty)
        _ = try desk.discard(topic: topic.id, owner: owner(topic))
        XCTAssertFalse(desk.hasCopy(topic: topic.id))
        XCTAssertFalse(desk.canUndo(topic: topic.id))
        XCTAssertNil(try files.entry(at: source))
        try fm.moveItem(at: previous, to: source)
        let bin = WorkspaceRecycleCatalog(root: data)
        let both = try bin.contents()
        XCTAssertEqual(both.count, 2)
        for item in both {
            XCTAssertEqual(item.manualReason, .missingSource)
            XCTAssertFalse(item.canRestore)
            XCTAssertThrowsError(try bin.restore(item.id))
            XCTAssertNil(try files.entry(at: item.original))
        }
        let saved = try XCTUnwrap(both.first { $0.original.path == work.deletingLastPathComponent().path })
        XCTAssertEqual(try Data(contentsOf: saved.location.appendingPathComponent("work/pending.txt")), edit)
        try bin.remove(saved.id)
        XCTAssertEqual(try bin.contents().count, 1)
        XCTAssertTrue(try files.children(of: source).isEmpty)
    }

    func testMissingBaselineIsNotAnImplicitDiscardOrARestorablePair() throws {
        let topic = Conversation(agent: .claude, workFolder: source.path)
        let desk = try WorkspaceRecyclePolicy.desk(in: data)
        try desk.beginRound(topic: topic.id, agent: .claude, original: source.path)
        let stage = desk.staging.stageDirectory(topic.id)
        let file = stage.appendingPathComponent("work/private.txt")
        try edit.write(to: file)
        try fm.moveItem(at: desk.staging.baselineDirectory(topic.id), to: base.appendingPathComponent("saved-baseline"))
        guard case .unappliedChanges = try desk.leaveFolder(topic: topic.id, changesListed: true, owner: owner(topic)) else {
            return XCTFail("A displayed change still requires an explicit decision")
        }
        XCTAssertEqual(try Data(contentsOf: file), edit)
        _ = try desk.discard(topic: topic.id, owner: owner(topic))
        let bin = WorkspaceRecycleCatalog(root: data)
        let both = try bin.contents()
        XCTAssertEqual(both.count, 2)
        XCTAssertTrue(both.allSatisfy { !$0.canRestore && $0.manualReason == .incompleteCopy })
        let saved = try XCTUnwrap(both.first { $0.original.path == stage.path })
        XCTAssertEqual(try Data(contentsOf: saved.location.appendingPathComponent("work/private.txt")), edit)
        XCTAssertThrowsError(try bin.restore(saved.id))
    }

    func testMissingSourceDoesNotAllowAutomaticRetirementOrBypassAJournal() throws {
        let topic = Conversation(agent: .claude, workFolder: source.path)
        let desk = try WorkspaceRecyclePolicy.desk(in: data)
        try desk.beginRound(topic: topic.id, agent: .claude, original: source.path)
        let stage = desk.staging.stageDirectory(topic.id)
        let file = stage.appendingPathComponent("work/only-copy.txt")
        try edit.write(to: file)
        try fm.removeItem(at: source)
        try fm.moveItem(at: desk.staging.baselineDirectory(topic.id), to: base.appendingPathComponent("baseline"))
        XCTAssertThrowsError(try desk.leaveFolder(topic: topic.id, changesListed: false, owner: owner(topic)))
        try edit.write(to: stage.appendingPathComponent("write-back.json"))
        XCTAssertThrowsError(try desk.discard(topic: topic.id, owner: owner(topic)))
        XCTAssertEqual(try Data(contentsOf: file), edit)
        XCTAssertTrue(try WorkspaceRecycleCatalog(root: data).contents().isEmpty)
    }

    func testMissingSourceDoesNotBlockLeavingAVerifiedCleanOrEmptyTopic() throws {
        let topic = Conversation(agent: .claude, workFolder: source.path)
        let desk = try WorkspaceRecyclePolicy.desk(in: data)
        try desk.beginRound(topic: topic.id, agent: topic.agent, original: source.path)
        try fm.moveItem(at: source, to: base.appendingPathComponent("away"))
        guard case .cleared = try desk.leaveFolder(topic: topic.id, changesListed: false, owner: owner(topic)) else {
            return XCTFail("A verified clean copy can still be cleared")
        }
        XCTAssertFalse(desk.hasCopy(topic: topic.id))
        XCTAssertFalse(desk.canUndo(topic: topic.id))
        let empty = Conversation(agent: .claude, workFolder: source.path)
        guard case .cleared = try desk.leaveFolder(topic: empty.id, changesListed: false, owner: owner(empty)) else {
            return XCTFail("An empty topic has nothing to recycle")
        }
    }

    func testSelectedRootDoesNotAuthorizeJunctionsInsidePrivateStorage() throws {
        let alias = base.appendingPathComponent("data-link", isDirectory: true)
        try WindowsFileFixture.junction(at: alias, to: data)
        let desk = alias.appendingPathComponent("desk", isDirectory: true)
        let copies = desk.appendingPathComponent("copies", isDirectory: true)
        let falseCopy = source.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let note = falseCopy.appendingPathComponent("note")
        try fm.createDirectory(at: desk, withIntermediateDirectories: false)
        try fm.createDirectory(at: falseCopy, withIntermediateDirectories: false)
        try edit.write(to: note)
        let bin = WorkspaceRecycleBin(root: alias)
        let item = copies.appendingPathComponent(falseCopy.lastPathComponent, isDirectory: true)
        try WindowsFileFixture.junction(at: copies, to: source)
        XCTAssertThrowsError(try bin.move(item))
        XCTAssertEqual(try Data(contentsOf: note), edit)
        try WorkspaceCopies().remove(copies)
        try fm.createDirectory(at: item, withIntermediateDirectories: true)
        let localNote = item.appendingPathComponent("note")
        try edit.write(to: localNote)
        try WindowsFileFixture.junction(at: alias.appendingPathComponent("r", isDirectory: true), to: source)
        XCTAssertThrowsError(try bin.move(item))
        XCTAssertEqual(try Data(contentsOf: localNote), edit)
        XCTAssertEqual(try Data(contentsOf: note), edit)
        XCTAssertEqual(try files.children(of: source).map(\.lastPathComponent), [falseCopy.lastPathComponent])
    }

    func testBlockedRestoreAndConfirmedRemovalReportBusyUntilTheFileCloses() throws {
        let bin = WorkspaceRecycleBin(root: data)
        let folder = data.appendingPathComponent("desk/copies/\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try edit.write(to: folder.appendingPathComponent("held"))
        for restore in [true, false] {
            let stored = try bin.move(folder)
            let item = try XCTUnwrap(bin.contents().first)
            let file = stored.appendingPathComponent("held")
            func perform() throws {
                if restore { try bin.restore(item.id) }
                else { try bin.remove(item.id) }
            }
            do {
                let release = try WindowsFileFixture.denyDeletion(of: file)
                defer { release() }
                XCTAssertThrowsError(try perform()) {
                    XCTAssertEqual($0 as? WindowsRecycleFiles.Failure, .busy, "\($0)")
                }
                XCTAssertEqual(try bin.contents(), [item])
                XCTAssertNil(try files.entry(at: folder))
                XCTAssertEqual(try Data(contentsOf: file), edit)
            }
            try perform()
            XCTAssertTrue(try bin.contents().isEmpty)
            if restore { XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("held")), edit) }
            else { XCTAssertNil(try files.entry(at: stored)) }
        }
    }
}
#endif
