#if os(Windows)
import Foundation
import AIROOMFiles
import XCTest
@testable import AIROOMCore

enum WindowsRecycleFixture {
    static let payload = Data("unaccepted work 🍵".utf8)

    static func path(_ url: URL) -> String { PathRules.windows.native(url.path) }

    static func makeLongFile(in root: URL, length: Int = 300) throws -> URL {
        let units = length - root.path.utf16.count - 1
        guard (4...255).contains(units) else { throw CocoaError(.fileWriteInvalidFileName) }
        let name = String(repeating: "a", count: units - 2) + "🍵"
        let seed = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try payload.write(to: seed)
        defer { try? FileManager.default.removeItem(at: seed) }
        try WorkspaceRoot(root).replace(name, expected: nil, with: seed, checkPermissions: false)
        let item = root.appendingPathComponent(name, isDirectory: false)
        XCTAssertEqual(item.path.utf16.count, length)
        XCTAssertEqual(try read(item), payload)
        return item
    }

    static func read(_ item: URL) throws -> Data { try WorkspaceRoot.readRegularFile(item).data }

    static func remove(_ item: URL) throws {
        XCTAssertEqual(try read(item), payload)
        try WorkspaceCopies().remove(item)
    }
}

final class WindowsRecycleTests: XCTestCase {
    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("w471-\(UUID())", isDirectory: true)

    override func setUpWithError() throws { try fm.createDirectory(at: root, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try WorkspaceCopies().remove(root) }

    func testRecycleDoesNotCheckFilesBeyondAJunction() throws {
        let stage = root.appendingPathComponent("stage", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        for folder in [stage, outside] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let held = outside.appendingPathComponent("busy.txt")
        try WindowsRecycleFixture.payload.write(to: held)
        let release = try WindowsFileFixture.denyDeletion(of: held)
        defer { release() }
        try WindowsFileFixture.junction(at: stage.appendingPathComponent("link"), to: outside)
        XCTAssertThrowsError(try SystemTrash().checkForRecycle(outside))
        XCTAssertNoThrow(try SystemTrash().checkForRecycle(stage))
        XCTAssertEqual(try Data(contentsOf: held), WindowsRecycleFixture.payload)
    }

    func testDiscardChecksTheActiveCopyFirstThenReportsBothLongSnapshotsForRetry() throws {
        let topic = UUID()
        let disk = root.appendingPathComponent("desk")
        let original = root.appendingPathComponent("original")
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        let originalFile = original.appendingPathComponent("a.txt")
        try Data("original".utf8).write(to: originalFile)
        let workspace = try DeskWorkspace(root: disk)
        let work = try workspace.workingFolder(topic: topic, agent: .codex, original: original.path)
        let stage = workspace.staging.stageDirectory(topic)
        let edited = work.appendingPathComponent("a.txt")
        try WindowsRecycleFixture.payload.write(to: edited)
        let round = disk.appendingPathComponent("rounds/\(topic)", isDirectory: true)
        let old = disk.appendingPathComponent("rounds/retained-\(topic)-\(UUID())", isDirectory: true)
        for folder in [old, round] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let long = try WindowsRecycleFixture.makeLongFile(in: work, length: 262)
        let earlier = try WindowsRecycleFixture.makeLongFile(in: old, length: 300)
        let current = try WindowsRecycleFixture.makeLongFile(in: round, length: 260)
        let reopened = try DeskWorkspace(root: disk)
        XCTAssertThrowsError(try reopened.discard(topic: topic)) { error in
            let failure = error as? RecycleFailure
            XCTAssertEqual(failure?.path, WindowsRecycleFixture.path(stage))
            XCTAssertEqual(failure?.reason, .pathTooLong)
        }
        for item in [stage, old, round] { XCTAssertTrue(fm.fileExists(atPath: item.path)) }
        XCTAssertTrue(reopened.hasCopy(topic: topic))
        XCTAssertEqual(try Data(contentsOf: edited), WindowsRecycleFixture.payload)
        try WindowsRecycleFixture.remove(long)

        var moved: [URL] = []
        let retry = try DeskWorkspace(root: disk, copies: WorkspaceCopies(), checkTrash: SystemTrash().checkForRecycle) { item in
            try SystemTrash().checkForRecycle(item)
            let destination = self.root.appendingPathComponent(UUID().uuidString)
            try self.fm.moveItem(at: item, to: destination)
            moved.append(item)
            return destination
        }
        let first = try retry.discard(topic: topic)
        XCTAssertEqual(first.remainingSnapshots.map(\.path), [round.path, old.path])
        XCTAssertEqual(moved.map(\.path), [stage.path])
        try WindowsRecycleFixture.remove(earlier)
        try WindowsRecycleFixture.remove(current)
        XCTAssertTrue(try retry.discard(topic: topic).remainingSnapshots.isEmpty)
        XCTAssertEqual(moved.map(\.path), [stage, round, old].map(\.path))
        XCTAssertFalse(retry.hasCopy(topic: topic))
        XCTAssertEqual(try Data(contentsOf: originalFile), Data("original".utf8))
    }

    func testRetainedSnapshotRecycleFailureReachesCallerAfterStageMovesAndCanRetry() throws {
        let topic = UUID()
        let old = root.appendingPathComponent("rounds/retained-\(topic)-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        let locked = old.appendingPathComponent("open")
        try WindowsRecycleFixture.payload.write(to: locked)
        var moves: [URL] = []
        let desk = try DeskWorkspace(root: root) { item in
            try SystemTrash().checkForRecycle(item)
            let kept = self.root.appendingPathComponent(UUID().uuidString)
            try self.fm.moveItem(at: item, to: kept)
            moves.append(item)
            return kept
        }
        let stage = try WorkspacePaths.resolve(desk.staging.storage, topic, reserve: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        let release = try WindowsFileFixture.denyDeletion(of: locked)
        let result: DeskWorkspace.DiscardResult
        do {
            defer { release() }
            result = try desk.discard(topic: topic)
        }
        XCTAssertEqual(result.remainingSnapshots.map(\.path), [old.path])
        XCTAssertEqual(result.refusals.values.first?.reason, .inUse)
        XCTAssertEqual(moves.map(\.path), [stage.path])
        XCTAssertEqual(try Data(contentsOf: locked), WindowsRecycleFixture.payload)
        try desk.discard(topic: topic)
        XCTAssertEqual(moves.map(\.path), [stage.path, old.path])
    }

    func testARecycledSnapshotWhoseMoveCannotBeVerifiedIsNotCalledRetained() throws {
        let topic = UUID()
        let old = root.appendingPathComponent("rounds/retained-\(topic)-\(UUID())", isDirectory: true)
        let destination = root.appendingPathComponent("moved")
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        let desk = try DeskWorkspace(root: root) { item in
            try self.fm.moveItem(at: item, to: destination)
            try SystemTrash().checkForRecycle(item)
            return destination
        }
        let result = try desk.discard(topic: topic)
        XCTAssertTrue(result.trashedSnapshots.isEmpty)
        XCTAssertTrue(result.remainingSnapshots.isEmpty)
        XCTAssertTrue(result.hasReport)
        XCTAssertEqual(result.refusals.values.first?.reason, .unconfirmed)
        XCTAssertEqual(result.refusals.values.first?.path, WindowsRecycleFixture.path(old))
        XCTAssertTrue(fm.fileExists(atPath: destination.path))
    }

    func testRefusedDeskMoveNeverFallsBackToInternalStagingRemoval() throws {
        let topic = UUID()
        var attempted: [String] = []
        let desk = try DeskWorkspace(root: root) { url in
            attempted.append(url.path)
            throw CocoaError(.featureUnsupported)
        }
        let stage = try WorkspacePaths.resolve(desk.staging.storage, topic, reserve: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        let note = stage.appendingPathComponent("changes")
        try WindowsRecycleFixture.payload.write(to: note)
        for _ in 0..<2 {
            XCTAssertThrowsError(try desk.discard(topic: topic))
            XCTAssertEqual(try Data(contentsOf: note), WindowsRecycleFixture.payload)
        }
        XCTAssertEqual(attempted, [stage.path, stage.path])
    }

    @MainActor func testRefusalKeepsProjectAndRoomOnDiskAndAllowsDeletionAfterRestart() throws {
        let state = try SealedState(SavedState(), root: root.appendingPathComponent("data"))
        let store = try XCTUnwrap(state.persistence)
        let runner = ScriptedRunner()
        var reports: [ProjectReport?] = []
        let flows = ProjectFlowCoordinator(state: state, services: ProjectFlowServices(
            runner: runner, workspace: root, quotaWaits: RecordingQuotaWaits(), activity: ActivityState(),
            report: { reports.append($0) }))
        let source = root.appendingPathComponent("source")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        let id = try XCTUnwrap(flows.create(title: "Recycle", folder: source.path, members: [.claude, .codex], reviewLevel: .standard))
        let copies = try WorkspacePaths.project(store.root, id, create: true)
        try fm.createDirectory(at: copies, withIntermediateDirectories: true)
        let long = try WindowsRecycleFixture.makeLongFile(in: copies, length: 300)
        try store.save(state.archive)
        let original = state.archive
        XCTAssertFalse(flows.delete(id))
        guard case .movingCopiesFailed(let error) = reports.last ?? nil else { return XCTFail("Expected a move refusal") }
        let failure = try XCTUnwrap(error as? RecycleFailure)
        XCTAssertEqual(failure.path, WindowsRecycleFixture.path(copies))
        XCTAssertEqual(failure.reason, .pathTooLong)
        XCTAssertEqual(state.archive, original)
        let saved = try store.load()
        XCTAssertEqual(saved.projectFlows.map(\.id), [id])
        XCTAssertEqual(saved.rooms.map(\.id), original.rooms.map(\.id))
        XCTAssertEqual(saved.rooms.compactMap(\.projectID), [id])
        XCTAssertTrue(try store.projectJournal.pending(in: saved).isEmpty)
        XCTAssertEqual(try WindowsRecycleFixture.read(long), WindowsRecycleFixture.payload)
        try WindowsRecycleFixture.remove(long)
        let restarted = try SealedState(saved, root: store.root)
        let destination = root.appendingPathComponent("reversible")
        let retry = ProjectFlowCoordinator(state: restarted, services: ProjectFlowServices(
            runner: runner, workspace: root, quotaWaits: RecordingQuotaWaits(), activity: ActivityState(),
            moveToTrash: { try self.fm.moveItem(at: $0, to: destination) }))
        XCTAssertTrue(retry.delete(id))
        XCTAssertTrue(fm.fileExists(atPath: destination.path))
        XCTAssertTrue(try store.load().projectFlows.isEmpty)
        // A fresh archive also has the general room. Only this project's room may disappear.
        let remaining = try store.load().rooms
        XCTAssertEqual(remaining.map(\.id), original.rooms.filter { $0.projectID != id }.map(\.id))
        XCTAssertFalse(remaining.contains { $0.projectID == id })
    }
}
#endif
