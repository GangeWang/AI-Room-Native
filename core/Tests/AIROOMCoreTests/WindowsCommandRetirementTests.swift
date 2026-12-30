#if os(Windows)
import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

/// A real local clone, real NTFS handles and the production retirement path.
/// Nothing goes to the shell, a network remote or the owner's checkout.
final class WindowsCommandRetirementTests: XCTestCase {
    private let fm = FileManager.default
    private let files = TransactionFiles()
    private let tree = CommandWorktree()
    private var sandbox: URL!
    private var repository: URL { sandbox.appendingPathComponent("project", isDirectory: true) }
    private var data: URL { sandbox.appendingPathComponent("data", isDirectory: true) }
    private var catalog: WorkspaceRecycleCatalog { WorkspaceRecycleCatalog(root: data) }
    private let original = Data("owner's document\n".utf8)

    override func setUp() async throws {
        try XCTSkipUnless(fm.isExecutableFile(atPath: GitProcessRunner.installed.path), "git is not installed")
        let folder = fm.temporaryDirectory.appendingPathComponent("room501-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        sandbox = URL(fileURLWithPath: try XCTUnwrap(WorktreePath.resolve(folder.path, hops: 0)), isDirectory: true)
        try fm.createDirectory(at: repository, withIntermediateDirectories: false)
        try original.write(to: repository.appendingPathComponent("notes.md"))
        try await tree.ownerRepository.initializeRepository(at: repository, excluding: [])
    }

    override func tearDown() async throws {
        if let sandbox { try WorkspaceCopies().remove(sandbox) }
    }

    private struct Fixture {
        var room: CommandRoom
        let workspace: RoomWorkspace
        let workFile: URL
        let gitFile: URL
    }

    private func fixture(_ length: Int, legacy: Bool = false, from selected: URL? = nil) async throws -> Fixture {
        let repository = selected ?? self.repository
        var room = CommandRoom(title: "Notes", goal: "Extend", folder: repository.path, commander: .claude, members: [.claude])
        room.branch = "command-room/room501"
        let gitParent = legacy ? data : data.appendingPathComponent("command-rooms", isDirectory: true)
        let workspace = try XCTUnwrap(RoomWorkspace(room: room, dataFolder: gitParent))
        let head = try await tree.createWorkspace(workspace, from: repository, branch: room.branch, workerExecutors: [.claude])
        let file = try WindowsRecycleFixture.makeLongFile(in: workspace.work, length: length)
        let name = file.lastPathComponent
        let message = CommandCommitMessage.make(summary: "Keep tracked file", path: name, room: room.id, task: UUID(), member: "Tess")
        room.head = try await tree.commit(path: name, message: message, in: workspace,
                                          expectedHead: head.trimmingCharacters(in: .whitespacesAndNewlines))
        let metadata = try WindowsRecycleFixture.makeLongFile(in: workspace.gitDirectory, length: length)
        for folder in [workspace.work, workspace.gitDirectory] {
            XCTAssertThrowsError(try SystemTrash().checkForRecycle(folder)) {
                XCTAssertEqual(($0 as? RecycleFailure)?.reason, .pathTooLong)
            }
        }
        return Fixture(room: room, workspace: workspace, workFile: file, gitFile: metadata)
    }

    private func verifyOwner() throws {
        XCTAssertEqual(try Data(contentsOf: repository.appendingPathComponent("notes.md")), original)
        XCTAssertNotNil(try files.entry(at: repository.appendingPathComponent(".git/HEAD")))
    }

    func testBoth262UnitItemsRoundTripUsingTheApplicationAndWorktreeBins() async throws {
        try await checkRoundTrip(262, legacy: false)
    }

    func testBoth300UnitItemsRoundTripWithTheOlderGitLocation() async throws {
        try await checkRoundTrip(300, legacy: true)
    }

    func testCommandHandBackBelowADirectorySymlinkRecyclesBothRootsAndRestores() async throws {
        let f = try await fixture(262)
        let alias = sandbox.appendingPathComponent("project-link", isDirectory: true)
        try RecycleLinkFixture.link(alias, to: repository.path)
        try await verifyHandBack(f, through: alias)
    }

    func testCommandHandBackBelowAVolumeGUIDJunctionRestoresWorkAndGitData() async throws {
        let f = try await fixture(262)
        let alias = sandbox.appendingPathComponent("project-volume", isDirectory: true)
        try RecycleVolumeFixture.junction(alias, to: repository)
        try await verifyHandBack(f, through: alias)
    }

    func testDriveRootRepositoryClonesCommitsDeliversAndRestoresBothDirectories() async throws {
        let original = try XCTUnwrap(files.entry(at: repository.appendingPathComponent("notes.md")))
        try await WindowsFileFixture.withDriveRoot(of: repository) { root in
            guard root.path.utf16.count == 3, root.path.hasSuffix(":/"),
                  try self.files.entry(at: root.appendingPathComponent("notes.md")) == original else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            let f = try await self.fixture(262, from: root)
            try await self.verifyHandBack(f, through: root)
            let restored = try await self.tree.head(of: f.workspace)
            XCTAssertEqual(restored, f.room.head)
        }
        try verifyOwner()
    }

    private func verifyHandBack(_ f: Fixture, through alias: URL) async throws {
        var room = f.room
        room.folder = alias.path
        let work = RoomWorkspace.workFolder(in: alias, branch: room.branch)
        let workspace = RoomWorkspace(work: work, gitDirectory: f.workspace.gitDirectory)
        let prior = try XCTUnwrap(files.entry(at: work))
        let sender = CommandRoomDelivery(worktree: tree, pullRequests: CommandRoomDeliveryTests.StandInPullRequests())
        let plan = try await sender.plan(for: room, workspace: workspace)
        let outcome = try await sender.deliver(room, workspace: workspace, approved: plan, push: false,
                                               openPullRequest: false, title: "", body: "")
        XCTAssertTrue(outcome.retired && outcome.problems.isEmpty, "\(outcome.problems)")
        XCTAssertNil(try files.entry(at: f.workspace.work))
        XCTAssertNil(try files.entry(at: workspace.gitDirectory))
        let items = try catalog.contents()
        XCTAssertEqual(Set(items.map(\.original.path)), Set([work.path, workspace.gitDirectory.path]))
        for item in items { try catalog.restore(item.id) }
        XCTAssertEqual(try files.entry(at: work), prior)
        XCTAssertEqual(try WindowsRecycleFixture.read(f.workFile), WindowsRecycleFixture.payload)
        XCTAssertEqual(try WindowsRecycleFixture.read(f.gitFile), WindowsRecycleFixture.payload)
        try await tree.verifyLink(workspace)
        try verifyOwner()
    }

    func testCommandWorktreeBelowASelectedJunctionRetiresAndRestoresBothDirectories() async throws {
        let f = try await fixture(262)
        let alias = sandbox.appendingPathComponent("linked-project", isDirectory: true)
        try WindowsFileFixture.junction(at: alias, to: repository)
        let work = RoomWorkspace.workFolder(in: alias, branch: f.room.branch)
        let workspace = RoomWorkspace(work: work, gitDirectory: f.workspace.gitDirectory)
        let identity = try XCTUnwrap(files.entry(at: work))
        try await tree.retireWorkspace(workspace, expectedHead: f.room.head)
        let items = try catalog.contents()
        XCTAssertEqual(Set(items.map(\.original.path)), Set([work.path, workspace.gitDirectory.path]))
        XCTAssertNil(try files.entry(at: f.workspace.work))
        for item in items { try catalog.restore(item.id) }
        XCTAssertEqual(try files.entry(at: work), identity)
        XCTAssertEqual(try WindowsRecycleFixture.read(f.workFile), WindowsRecycleFixture.payload)
        XCTAssertEqual(try WindowsRecycleFixture.read(f.gitFile), WindowsRecycleFixture.payload)
        try await tree.verifyLink(workspace)
        try verifyOwner()
    }

    func testAValidExternalReceiptUnderAReplacementWIPParentCannotAuthorizeRemoval() async throws {
        let f = try await fixture(262)
        try await tree.retireWorkspace(f.workspace, expectedHead: f.room.head)
        let work = try XCTUnwrap(catalog.contents().first { $0.original.path == f.workspace.work.path })
        let payload = try XCTUnwrap(files.entry(at: work.location))
        let area = f.workspace.work.deletingLastPathComponent()
        let old = sandbox.appendingPathComponent("original-parent", isDirectory: true)
        let bin = area.appendingPathComponent(".recycle", isDirectory: true)
        let kept = old.appendingPathComponent(".recycle", isDirectory: true)
        // Leave the exact on-disk receipt, slot and stored tree at the original
        // path. Only the WIP parent differs. A restore also checks the parent in
        // the bin receipt, but a purge relies on the catalog's registered link.
        try fm.moveItem(at: area, to: old)
        try fm.createDirectory(at: area, withIntermediateDirectories: false)
        try fm.moveItem(at: kept, to: bin)
        XCTAssertEqual(try files.entry(at: work.location), payload)
        let direct = WorkspaceRecycleBin(commandArea: area, worktree: work.original)
        XCTAssertEqual(try direct.contents().map(\.id), [work.id])
        XCTAssertFalse(try catalog.contents().contains { $0.id == work.id })
        XCTAssertThrowsError(try catalog.remove(work.id)) {
            XCTAssertEqual($0 as? WindowsRecycleFiles.Failure, .unsafe)
        }
        XCTAssertEqual(try files.entry(at: work.location), payload)
        try fm.moveItem(at: bin, to: kept)
        try fm.moveItem(at: area, to: sandbox.appendingPathComponent("replacement-parent"))
        try fm.moveItem(at: old, to: area)
        try catalog.restore(work.id)
        XCTAssertEqual(try files.entry(at: f.workspace.work), payload)
        XCTAssertEqual(try WindowsRecycleFixture.read(f.workFile), WindowsRecycleFixture.payload)
        try verifyOwner()
    }

    func testThePrivateWIPAreaItselfCannotBeAJunction() async throws {
        let f = try await fixture(262)
        let area = f.workspace.work.deletingLastPathComponent()
        let old = sandbox.appendingPathComponent("private-moved", isDirectory: true)
        try fm.moveItem(at: area, to: old)
        try WindowsFileFixture.junction(at: area, to: old)
        let bin = WorkspaceRecycleBin(commandArea: area, worktree: f.workspace.work)
        XCTAssertThrowsError(try bin.checkMove(f.workspace.work))
        XCTAssertThrowsError(try bin.move(f.workspace.work))
        XCTAssertNil(try files.entry(at: old.appendingPathComponent(".recycle")))
        XCTAssertEqual(try WindowsRecycleFixture.read(f.workFile), WindowsRecycleFixture.payload)
        try verifyOwner()
    }

    private func checkRoundTrip(_ length: Int, legacy: Bool) async throws {
        let fixture = try await fixture(length, legacy: legacy)
        let workspace = fixture.workspace
        let workID = try XCTUnwrap(files.entry(at: workspace.work))
        let gitID = try XCTUnwrap(files.entry(at: workspace.gitDirectory))
        let sender = CommandRoomDelivery(worktree: tree, pullRequests: CommandRoomDeliveryTests.StandInPullRequests())
        let plan = try await sender.plan(for: fixture.room, workspace: workspace)
        let outcome = try await sender.deliver(fixture.room, workspace: workspace, approved: plan, push: false,
                                               openPullRequest: false, title: "", body: "")
        XCTAssertTrue(outcome.retired && outcome.problems.isEmpty, "\(outcome.problems)")
        XCTAssertNil(outcome.recyclePending)
        XCTAssertNil(outcome.worktreeMove)
        XCTAssertNil(try files.entry(at: workspace.work))
        XCTAssertNil(try files.entry(at: workspace.gitDirectory))
        try verifyOwner()

        let items = try catalog.contents()
        XCTAssertEqual(items.count, 2)
        let work = try XCTUnwrap(items.first { $0.original.path == workspace.work.path })
        let git = try XCTUnwrap(items.first { $0.original.path == workspace.gitDirectory.path })
        let area = workspace.work.deletingLastPathComponent()
        XCTAssertEqual(work.location.deletingLastPathComponent().deletingLastPathComponent().path,
                       area.appendingPathComponent(".recycle").path)
        XCTAssertEqual(git.location.deletingLastPathComponent().deletingLastPathComponent().path,
                       data.appendingPathComponent(legacy ? ".recycle" : "r").path)
        for (item, identity, source) in [(work, workID, fixture.workFile), (git, gitID, fixture.gitFile)] {
            XCTAssertEqual(try files.entry(at: item.location), identity)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(item.sizeBytes), Int64(WindowsRecycleFixture.payload.count))
            let saved = item.location.appendingPathComponent(source.lastPathComponent)
            XCTAssertEqual(try WindowsRecycleFixture.read(saved), WindowsRecycleFixture.payload)
        }
        // An unrelated receipt in the same WIP area is not a trusted registration.
        let foreign = area.appendingPathComponent("other", isDirectory: true)
        try fm.createDirectory(at: foreign, withIntermediateDirectories: false)
        let unregistered = WorkspaceRecycleBin(commandArea: area, worktree: foreign)
        try unregistered.move(foreign)
        let unlisted = try XCTUnwrap(unregistered.contents().first)
        XCTAssertEqual(Set(try catalog.contents(includeSizes: false).map(\.id)), Set([git.id, work.id]))
        XCTAssertThrowsError(try catalog.restore(unlisted.id))
        XCTAssertThrowsError(try catalog.remove(unlisted.id))
        XCTAssertNotNil(try files.entry(at: unlisted.location))

        try catalog.restore(git.id)
        try catalog.restore(work.id)
        XCTAssertTrue(try catalog.contents().isEmpty)
        XCTAssertEqual(try files.entry(at: workspace.work), workID)
        XCTAssertEqual(try files.entry(at: workspace.gitDirectory), gitID)
        for file in [fixture.workFile, fixture.gitFile] {
            XCTAssertEqual(try WindowsRecycleFixture.read(file), WindowsRecycleFixture.payload)
        }
        try await tree.verifyLink(workspace)
        let head = try await tree.head(of: workspace)
        XCTAssertEqual(head, fixture.room.head)
        try verifyOwner()
    }

    func testEitherBusyRootBlocksBothMovesUntilReleasedEvenWithLongChildren() async throws {
        let fixture = try await fixture(300)
        let workspace = fixture.workspace
        let workID = try XCTUnwrap(files.entry(at: workspace.work))
        let gitID = try XCTUnwrap(files.entry(at: workspace.gitDirectory))
        for (root, file) in [(workspace.work, "notes.md"), (workspace.gitDirectory, "HEAD")] {
            let release = try WindowsFileFixture.denyDeletion(of: root.appendingPathComponent(file))
            defer { release() }
            do {
                try await tree.retireWorkspace(workspace, expectedHead: fixture.room.head)
                XCTFail("A lock in either tree must stop both moves.")
            } catch let refusal as RecycleFailure {
                XCTAssertEqual(refusal.reason, .inUse)
                XCTAssertEqual(refusal.path, WindowsRecycleFixture.path(root))
            }
            XCTAssertTrue(try catalog.contents().isEmpty)
            XCTAssertEqual(try files.entry(at: workspace.work), workID)
            XCTAssertEqual(try files.entry(at: workspace.gitDirectory), gitID)
            XCTAssertEqual(try WindowsRecycleFixture.read(fixture.workFile), WindowsRecycleFixture.payload)
            XCTAssertEqual(try WindowsRecycleFixture.read(fixture.gitFile), WindowsRecycleFixture.payload)
        }
        try await tree.retireWorkspace(workspace, expectedHead: fixture.room.head)
        let both = try catalog.contents()
        XCTAssertEqual(Set(both.map(\.original.path)), Set([workspace.work.path, workspace.gitDirectory.path]))
        for item in both {
            try catalog.remove(item.id)
            XCTAssertNil(try files.entry(at: item.location))
        }
        XCTAssertTrue(try catalog.contents().isEmpty)
        try verifyOwner()
    }

    func testBusyGitAfterBothChecksReturnsTheExactWorktreeBeforeRetry() async throws {
        let fixture = try await fixture(262)
        let workspace = fixture.workspace
        let workID = try XCTUnwrap(files.entry(at: workspace.work))
        let gitID = try XCTUnwrap(files.entry(at: workspace.gitDirectory))
        let retirement = WindowsRoomRetirement(workspace)
        var release: (() -> Void)?
        do {
            defer { release?() }
            try retirement.retire {
                release = try WindowsFileFixture.denyDeletion(of: workspace.gitDirectory.appendingPathComponent("HEAD"))
            }
            XCTFail("The second move must refuse a new reader.")
        } catch let refusal as RecycleFailure {
            XCTAssertEqual(refusal.reason, .inUse)
            XCTAssertEqual(refusal.path, WindowsRecycleFixture.path(workspace.gitDirectory))
        }
        XCTAssertNotNil(release)
        XCTAssertTrue(try catalog.contents().isEmpty)
        XCTAssertEqual(try files.entry(at: workspace.work), workID)
        XCTAssertEqual(try files.entry(at: workspace.gitDirectory), gitID)
        XCTAssertEqual(try WindowsRecycleFixture.read(fixture.workFile), WindowsRecycleFixture.payload)
        XCTAssertEqual(try WindowsRecycleFixture.read(fixture.gitFile), WindowsRecycleFixture.payload)
        try await tree.retireWorkspace(workspace, expectedHead: fixture.room.head)
        XCTAssertEqual(try catalog.contents(includeSizes: false).count, 2)
        try verifyOwner()
    }

    func testReplacedGitAfterBothChecksLeavesARecoverableWorktreeAndDoesNotTouchReplacement() async throws {
        let fixture = try await fixture(262)
        let workspace = fixture.workspace
        let workID = try XCTUnwrap(files.entry(at: workspace.work))
        let previous = sandbox.appendingPathComponent("previous.git", isDirectory: true)
        let other = workspace.gitDirectory.appendingPathComponent("unrelated")
        do {
            try WindowsRoomRetirement(workspace).retire {
                try fm.moveItem(at: workspace.gitDirectory, to: previous)
                try fm.createDirectory(at: workspace.gitDirectory, withIntermediateDirectories: false)
                try original.write(to: other)
            }
            XCTFail("A replacement under the same Git name must not be accepted.")
        } catch let partial as PartialRetirement {
            XCTAssertEqual(partial.refusal.reason, .unconfirmed)
            XCTAssertEqual(partial.work, WindowsRecycleFixture.path(workspace.work))
        }
        let pending = try catalog.contents()
        XCTAssertEqual(pending.map(\.original.path), [workspace.work.path])
        XCTAssertNil(try files.entry(at: workspace.work))
        XCTAssertEqual(try Data(contentsOf: other), original)
        XCTAssertEqual(try WindowsRecycleFixture.read(previous.appendingPathComponent(fixture.gitFile.lastPathComponent)),
                       WindowsRecycleFixture.payload)
        try catalog.restore(XCTUnwrap(pending.first).id)
        XCTAssertEqual(try files.entry(at: workspace.work), workID)
        XCTAssertEqual(try Data(contentsOf: other), original)
        try verifyOwner()
    }

    func testAnInjectedDestinationDoesNotAlsoSendItemsToThePrivateBin() async throws {
        let fixture = try await fixture(262)
        let workspace = fixture.workspace
        let moved = CommandRoomDeliveryTests.Moved()
        try await tree.retireWorkspace(workspace, expectedHead: fixture.room.head, moveAside: { moved.urls.append($0) })
        XCTAssertEqual(moved.urls, [workspace.work, workspace.gitDirectory])
        XCTAssertTrue(try catalog.contents().isEmpty)
        XCTAssertNotNil(try files.entry(at: workspace.work))
        XCTAssertNotNil(try files.entry(at: workspace.gitDirectory))
    }

    func testSavedLegacyReceiptMovesOnlyReviewedGitDataToTheNewBin() async throws {
        let fixture = try await fixture(262)
        let workspace = fixture.workspace
        var room = fixture.room
        let sender = CommandRoomDelivery(worktree: tree, pullRequests: CommandRoomDeliveryTests.StandInPullRequests())
        let first = try await sender.plan(for: room, workspace: workspace)
        let refusal = try await sender.deliver(room, workspace: workspace, approved: first, push: false,
                                               openPullRequest: false, title: "", body: "", moveAside: { item in
            try SystemTrash().checkForRecycle(item)
            XCTFail("Expected the #487 Explorer refusal.")
        })
        XCTAssertNotNil(refusal.worktreeMove)
        room.delivery = try JSONDecoder().decode(CommandDeliveryOutcome.self, from: JSONEncoder().encode(refusal))
        room.status = .finished
        let kept = sandbox.appendingPathComponent("kept", isDirectory: true)
        try fm.moveItem(at: workspace.work, to: kept)
        let next = try await sender.plan(for: room, workspace: workspace)
        XCTAssertTrue(next.gitDataOnly && next.cleanupOnly)
        let done = try await sender.deliver(room, workspace: workspace, approved: next, push: false,
                                            openPullRequest: false, title: "", body: "")
        XCTAssertTrue(done.retired && done.problems.isEmpty, "\(done.problems)")
        let items = try catalog.contents()
        XCTAssertEqual(items.map(\.original.path), [workspace.gitDirectory.path])
        XCTAssertNil(try files.entry(at: workspace.work))
        XCTAssertEqual(try WindowsRecycleFixture.read(kept.appendingPathComponent(fixture.workFile.lastPathComponent)),
                       WindowsRecycleFixture.payload)
        try catalog.restore(XCTUnwrap(items.first).id)
        XCTAssertEqual(try WindowsRecycleFixture.read(fixture.gitFile), WindowsRecycleFixture.payload)
        try verifyOwner()
    }
}
#endif
