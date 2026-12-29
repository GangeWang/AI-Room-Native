@testable import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

/// Changing a topic's folder drops its task copy and undo snapshot, so it must first be sure
/// that the folder really changes and that nothing unapplied is left in the copy.
@MainActor
final class DeskFolderSwitchTests: XCTestCase {
    private var root: URL!
    private var trash: URL!
    private var source: URL!
    private var reports: [DeskReport] = []
    private var trashFails = false
    private var checkTrash: ((URL) throws -> Void)?
    private var beforeMove: ((URL) throws -> Void)?
    private let files = RoundRemovalFailure()

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-desk-folder-\(UUID())", isDirectory: true)
        trash = root.appendingPathComponent("trash", isDirectory: true)
        source = root.appendingPathComponent("original", isDirectory: true)
        for folder in [trash!, source!] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try write("Original", to: source.appendingPathComponent("note.txt"))
    }

    override func tearDown() async throws { try WorkspaceCopies().remove(root) }

    private struct Bench {
        let topic: UUID
        let state: SealedState
        let desk: DeskWorkspace
        let engine: DeskEngine
    }

    private func engine(_ state: SealedState, runner: ScriptedRunner, desk: DeskWorkspace, activity: ActivityState) -> DeskEngine {
        DeskEngine(state: state, services: DeskServices(
            runner: runner, workspace: root, activity: activity,
            report: { [unowned self] in reports.append($0) }, notify: { _ in }), deskWorkspace: desk)
    }

    private func write(_ text: String, to file: URL) throws { try Data(text.utf8).write(to: file) }
    private func read(_ file: URL) throws -> String { String(decoding: try Data(contentsOf: file), as: UTF8.self) }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// A topic after one round in `folder` (nil = personal folder) that ran `edit` on the working folder.
    private func bench(in folder: URL?, edit: @escaping (URL) throws -> Void) async throws -> Bench {
        var topic = Conversation(agent: .claude)
        topic.workFolder = folder?.standardizedFileURL.path ?? ""
        let state = try SealedState(SavedState(conversations: [topic]), root: root.appendingPathComponent("state"))
        let runner = ScriptedRunner()
        runner.script = { request in
            try edit(URL(fileURLWithPath: request.settings.workspacePath))
            return "Done"
        }
        let desk = try DeskWorkspace(root: root.appendingPathComponent("desk", isDirectory: true),
                                     copies: WorkspaceCopies(manager: files), checkTrash: checkTrash) { [unowned self] snapshot in
            if trashFails { throw CocoaError(.fileWriteNoPermission) }
            try beforeMove?(snapshot)
            let bin: URL
            #if os(Windows)
            // Check at each individual move, so we can exercise a refusal
            // *after* the copy has gone. Two different roots share the topic UUID.
            try SystemTrash().checkForRecycle(snapshot)
            if snapshot.deletingLastPathComponent().lastPathComponent == "rounds" {
                bin = trash.appendingPathComponent("rounds", isDirectory: true)
                try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            } else { bin = trash }
            #else
            bin = trash
            #endif
            let destination = bin.appendingPathComponent(snapshot.lastPathComponent)
            try FileManager.default.moveItem(at: snapshot, to: destination)
            return destination
        }
        let activity = ActivityState()
        let engine = engine(state, runner: runner, desk: desk, activity: activity)
        XCTAssertTrue(engine.submit("Work", attachments: [], to: .claude))
        for _ in 0..<500 where !activity.busyAgents.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(activity.busyAgents.isEmpty)
        // The round's own refresh runs just after the member stops being busy.
        engine.refresh(topic.id)
        state.archive.conversations[0].sessionID = "fixture-session"
        reports = []
        return Bench(topic: topic.id, state: state, desk: desk, engine: engine)
    }

    #if os(Windows)
    private func refuse(_ reason: RecycleFailure.Reason, preflight: Bool = false, includingStage: Bool = false) {
        let refuse: (URL) throws -> Void = { url in
            if includingStage || url.deletingLastPathComponent().lastPathComponent == "rounds" {
                throw RecycleFailure(reason: reason, path: WindowsRecycleFixture.path(url))
            }
        }
        if preflight { checkTrash = refuse }
        beforeMove = refuse
    }

    private func checkInactive(_ b: Bench, _ reason: RecycleFailure.Reason) throws {
        let round = b.desk.root.appendingPathComponent("rounds/\(b.topic)", isDirectory: true)
        guard case .snapshots(_, let result)? = reports.last else { return XCTFail("Expected a location instead of a failed operation: \(reports)") }
        XCTAssertEqual(result.remainingSnapshots.map(\.path), [round.path])
        XCTAssertEqual(result.refusals[round]?.reason, reason)
        XCTAssertEqual(result.refusals[round]?.path, WindowsRecycleFixture.path(round))
        XCTAssertTrue(exists(round.appendingPathComponent("retained")))
        XCTAssertFalse(b.desk.canUndo(topic: b.topic))
        XCTAssertFalse(b.engine.undoable.contains(b.topic))
        let reopened = try DeskWorkspace(root: b.desk.root)
        XCTAssertFalse(reopened.canUndo(topic: b.topic))
        _ = try reopened.workingFolder(topic: b.topic, agent: .claude, original: source.path)
        XCTAssertFalse(reopened.canUndo(topic: b.topic), "Rebuilding a stage must not reactivate the old undo.")
    }

    func testUnavailableBinDoesNotBlockSwitchingAfterACleanTurnOrOnRestart() async throws {
        refuse(.unavailable)
        let b = try await bench(in: source) { _ in }
        let copy = b.desk.staging.stageDirectory(b.topic)
        XCTAssertTrue(b.desk.canUndo(topic: b.topic))
        b.engine.setTopicFolder(.claude, to: nil)
        XCTAssertEqual(b.state.archive.conversations.first?.workFolder, "")
        XCTAssertFalse(exists(copy))
        XCTAssertEqual(try read(source.appendingPathComponent("note.txt")), "Original")
        try checkInactive(b, .unavailable)
        reports = []
        b.engine.setTopicFolder(.claude, to: source)
        XCTAssertEqual(b.state.archive.conversations.first?.workFolder, source.standardizedFileURL.path)
        XCTAssertFalse(b.desk.canUndo(topic: b.topic))
    }

    func testUnavailableBinDoesNotStrandAPersonalFolderDuringPreflight() async throws {
        refuse(.unavailable, preflight: true)
        let b = try await bench(in: nil) { try self.write("Keep me", to: $0.appendingPathComponent("personal.txt")) }
        let note = try b.desk.personalFolder(.claude).appendingPathComponent("personal.txt")
        XCTAssertTrue(b.desk.canUndo(topic: b.topic))
        b.engine.setTopicFolder(.claude, to: source)
        XCTAssertEqual(b.state.archive.conversations.first?.workFolder, source.standardizedFileURL.path)
        XCTAssertEqual(try read(note), "Keep me")
        try checkInactive(b, .unavailable)
    }

    func testUnavailableBinStillRequiresConfirmationForTheCopyButKeepsItsSnapshot() async throws {
        refuse(.unavailable, includingStage: true)
        let b = try await bench(in: source) { try self.write("Not applied", to: $0.appendingPathComponent("note.txt")) }
        let work = b.desk.staging.workingDirectory(b.topic).appendingPathComponent("note.txt")
        let old = b.desk.root.appendingPathComponent("rounds/\(b.topic)/work/note.txt")
        let answer = try XCTUnwrap(b.engine.discardReviewedCopy(.claude, topic: b.topic, answer: nil))
        XCTAssertEqual(answer.refusal.reason, .unavailable)
        XCTAssertEqual(try read(work), "Not applied")
        XCTAssertTrue(b.desk.canUndo(topic: b.topic))
        XCTAssertNil(b.engine.discardReviewedCopy(.claude, topic: b.topic, answer: answer))
        XCTAssertFalse(exists(work))
        XCTAssertEqual(try read(old), "Original")
        XCTAssertEqual(try read(source.appendingPathComponent("note.txt")), "Original")
        try checkInactive(b, .unavailable)
    }

    func testDeniedSnapshotCanStayButDeniedStageCannotBeDeleted() async throws {
        refuse(.accessDenied, preflight: true, includingStage: true)
        let b = try await bench(in: source) { _ in }
        let stage = b.desk.staging.stageDirectory(b.topic)
        XCTAssertNil(b.engine.discardReviewedCopy(.claude, topic: b.topic, answer: nil))
        guard case .failure(let refusal as RecycleFailure)? = reports.last else { return XCTFail("Stage denial must reach the owner") }
        XCTAssertEqual(refusal.reason, .accessDenied)
        XCTAssertTrue(exists(stage))
        XCTAssertTrue(b.desk.canUndo(topic: b.topic))
        reports = []
        b.engine.setTopicFolder(.claude, to: nil)
        XCTAssertEqual(b.state.archive.conversations.first?.workFolder, "")
        XCTAssertFalse(exists(stage))
        try checkInactive(b, .accessDenied)
    }

    func testAnOccupiedSnapshotStillStopsPreflightBeforeTheCleanStageMoves() async throws {
        refuse(.inUse, preflight: true)
        let b = try await bench(in: source) { _ in }
        b.engine.setTopicFolder(.claude, to: nil)
        guard case .failure(let failure as RecycleFailure)? = reports.last else { return XCTFail("A sharing violation should remain retryable") }
        XCTAssertEqual(failure.reason, .inUse)
        XCTAssertTrue(exists(b.desk.staging.stageDirectory(b.topic)))
        XCTAssertEqual(b.state.archive.conversations.first?.workFolder, source.standardizedFileURL.path)
        XCTAssertTrue(b.desk.canUndo(topic: b.topic))
    }

    func testUnverifiedMoveDoesNotMarkAReplacementSnapshotAsRetained() async throws {
        beforeMove = { [unowned self] item in
            try FileManager.default.moveItem(at: item, to: self.trash.appendingPathComponent("saved"))
            try FileManager.default.createDirectory(at: item, withIntermediateDirectories: false)
            throw RecycleFailure(reason: .unavailable, path: WindowsRecycleFixture.path(item))
        }
        let b = try await bench(in: source) { _ in }
        b.engine.setTopicFolder(.claude, to: nil)
        guard case .failure? = reports.last else { return XCTFail("A different directory must never be adopted") }
        XCTAssertFalse(exists(b.desk.root.appendingPathComponent("rounds/\(b.topic)/retained")))
        XCTAssertEqual(b.state.archive.conversations.first?.workFolder, source.standardizedFileURL.path)
    }

    func testAnUnconfirmedSnapshotCannotBeSilentlyRetired() async throws {
        refuse(.unconfirmed)
        let b = try await bench(in: source) { _ in }
        b.engine.setTopicFolder(.claude, to: nil)
        guard case .failure(let refusal as RecycleFailure)? = reports.last else { return XCTFail("The move was not verified.") }
        XCTAssertEqual(refusal.reason, .unconfirmed)
        XCTAssertFalse(exists(b.desk.root.appendingPathComponent("rounds/\(b.topic)/retained")))
    }

    func testAReappearingStagePreventsDeactivatingTheUndoPoint() async throws {
        beforeMove = { [unowned self] item in
            let stage = self.root.appendingPathComponent("desk/copies/\(item.lastPathComponent)")
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
            try self.write("different", to: stage.appendingPathComponent("later"))
            throw RecycleFailure(reason: .unavailable, path: WindowsRecycleFixture.path(item))
        }
        let b = try await bench(in: source) { _ in }
        b.engine.setTopicFolder(.claude, to: nil)
        guard case .failure? = reports.last else { return XCTFail("Do not attach another copy to this cleanup.") }
        XCTAssertEqual(try read(b.desk.staging.stageDirectory(b.topic).appendingPathComponent("later")), "different")
        XCTAssertFalse(exists(b.desk.root.appendingPathComponent("rounds/\(b.topic)/retained")))
    }

    func testARefusalForADifferentPathCannotBeUsedToRetainTheRound() async throws {
        beforeMove = { item in
            throw RecycleFailure(reason: .unavailable, path: WindowsRecycleFixture.path(item.appendingPathComponent("another")))
        }
        let b = try await bench(in: source) { _ in }
        b.engine.setTopicFolder(.claude, to: nil)
        guard case .failure? = reports.last else { return XCTFail("A different refusal cannot authorize a marker.") }
        XCTAssertFalse(exists(b.desk.root.appendingPathComponent("rounds/\(b.topic)/retained")))
    }

    func testThreeUnrecyclableTurnsStayIntactUntilTheBinIsUsableAgain() throws {
        let topic = UUID(), disk = root.appendingPathComponent("desk")
        let desk = try DeskWorkspace(root: disk) { item in
            throw RecycleFailure(reason: .unavailable, path: WindowsRecycleFixture.path(item))
        }
        for count in 1...3 {
            try desk.beginRound(topic: topic, agent: .claude, original: source.path)
            try desk.finishRound(topic: topic, agent: .claude, original: source.path)
            XCTAssertTrue(desk.canUndo(topic: topic))
            guard case .cleared(let result) = try desk.leaveFolder(topic: topic, changesListed: false) else {
                return XCTFail("A clean copy may be put aside.")
            }
            XCTAssertFalse(desk.canUndo(topic: topic))
            XCTAssertEqual(result.remainingSnapshots.count, count)
            XCTAssertEqual(result.refusals.count, count)
            for folder in result.remainingSnapshots {
                XCTAssertEqual(try read(folder.appendingPathComponent("work/note.txt")), "Original")
            }
        }
        let bin = try XCTUnwrap(trash)
        let reopened = try DeskWorkspace(root: disk) { item in
            let moved = bin.appendingPathComponent(item.lastPathComponent)
            try FileManager.default.moveItem(at: item, to: moved)
            return moved
        }
        let retried = try reopened.discard(topic: topic)
        XCTAssertTrue(retried.remainingSnapshots.isEmpty && retried.refusals.isEmpty)
        let saved = try FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)
        XCTAssertEqual(saved.count, 3)
        for folder in saved { XCTAssertEqual(try read(folder.appendingPathComponent("work/note.txt")), "Original") }
        XCTAssertEqual(try read(source.appendingPathComponent("note.txt")), "Original")
    }

    func testUndoRemovesReadOnlySnapshotWhileASharingReaderStaysOpen() async throws {
        let b = try await bench(in: source) { try self.write("Edited", to: $0.appendingPathComponent("note.txt")) }
        b.engine.applyChanges(.claude)
        let note = source.appendingPathComponent("note.txt")
        XCTAssertEqual(try read(note), "Edited")
        let round = b.desk.root.appendingPathComponent("rounds/\(b.topic)")
        let pack = round.appendingPathComponent("work/note.txt")
        try WindowsFileFixture.setAttributes(pack, readOnly: true, hidden: false)
        let close = try WindowsFileFixture.sharingReader(of: pack)
        defer { close() }
        reports = []
        b.engine.undoRound(.claude, topicID: b.topic)
        XCTAssertEqual(try read(note), "Original")
        XCTAssertFalse(exists(round))
        XCTAssertFalse(b.engine.undoable.contains(b.topic))
        guard case .revertedRound? = reports.last else { return XCTFail("Restored files must be reported as restored: \(reports)") }
    }

    func testWatchedCopyRefusingDiscardPreservesRealUndo() async throws {
        try await checkWatcher(switching: false)
    }

    func testWatchedCopyRefusingFolderSwitchPreservesRealUndo() async throws {
        try await checkWatcher(switching: true)
    }

    private func checkWatcher(switching: Bool) async throws {
        let b = try await bench(in: source) { try self.write("Edited", to: $0.appendingPathComponent("note.txt")) }
        b.engine.applyChanges(.claude)
        let work = b.desk.staging.workingDirectory(b.topic)
        let stage = b.desk.staging.stageDirectory(b.topic)
        let note = source.appendingPathComponent("note.txt")
        XCTAssertTrue(b.desk.canUndo(topic: b.topic))
        XCTAssertEqual(try read(note), "Edited")
        let release = try WindowsFileFixture.watchFolder(work)
        XCTAssertNoThrow(try SystemTrash().checkForRecycle(stage))
        if switching { b.engine.setTopicFolder(.claude, to: nil) }
        else { b.engine.discardCopy(.claude) }
        release()
        if switching {
            guard case .failure(let busy as DeskWorkspace.BusyCopy)? = reports.last else {
                return XCTFail("A watcher needs a close-and-retry message, got \(reports)")
            }
            XCTAssertEqual(busy.path, WindowsRecycleFixture.path(stage))
        }
        XCTAssertEqual(b.state.archive.conversations.first?.workFolder, source.standardizedFileURL.path)
        XCTAssertTrue(exists(work))
        XCTAssertTrue(b.desk.canUndo(topic: b.topic))
        XCTAssertTrue(b.engine.undoable.contains(b.topic))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
        b.engine.undoRound(.claude, topicID: b.topic)
        XCTAssertEqual(try read(note), "Original")
    }

    func testFolderSwitchWithIgnoredLongBuildOutputRequiresACleanComparison() async throws {
        let b = try await bench(in: source) { try self.write("Edited", to: $0.appendingPathComponent("note.txt")) }
        let work = b.desk.staging.workingDirectory(b.topic)
        let build = work.appendingPathComponent(".build", isDirectory: true)
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        let long = try WindowsRecycleFixture.makeLongFile(in: build)
        b.engine.setTopicFolder(.claude, to: nil)
        XCTAssertTrue(exists(work))
        XCTAssertEqual(b.engine.changes[b.topic]?.map(\.path), ["note.txt"])
        XCTAssertEqual(try WindowsRecycleFixture.read(long), WindowsRecycleFixture.payload)
        b.engine.applyChanges(.claude)
        XCTAssertEqual(b.engine.changes[b.topic], [])
        XCTAssertTrue(b.desk.canUndo(topic: b.topic))
        XCTAssertThrowsError(try SystemTrash().checkForRecycle(b.desk.staging.stageDirectory(b.topic)))
        b.engine.setTopicFolder(.claude, to: nil)
        XCTAssertEqual(b.state.archive.conversations.first?.workFolder, "")
        XCTAssertFalse(exists(work))
        XCTAssertFalse(b.desk.canUndo(topic: b.topic))
        XCTAssertEqual(try read(source.appendingPathComponent("note.txt")), "Edited")
    }

    /// An ignored build folder is copied into the undo point on the *next* turn.
    private func secondTurnWithBuildOutput() async throws -> (Bench, URL, URL) {
        let b = try await bench(in: source) { _ in }
        let work = b.desk.staging.workingDirectory(b.topic)
        let build = work.appendingPathComponent(".build", isDirectory: true)
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        let file = try WindowsRecycleFixture.makeLongFile(in: build, length: 300)
        try b.desk.beginRound(topic: b.topic, agent: .claude, original: source.path)
        try b.desk.finishRound(topic: b.topic, agent: .claude, original: source.path)
        let undo = b.desk.root.appendingPathComponent("rounds/\(b.topic)", isDirectory: true)
        let saved = undo.appendingPathComponent("work/.build").appendingPathComponent(file.lastPathComponent)
        XCTAssertEqual(try WindowsRecycleFixture.read(saved), WindowsRecycleFixture.payload)
        XCTAssertThrowsError(try SystemTrash().checkForRecycle(undo))
        XCTAssertTrue(b.desk.canUndo(topic: b.topic))
        reports.removeAll()
        return (b, work, saved)
    }

    func testSwitchAfterAnotherTurnDoesNotGetStuckOnAnIgnoredBuildSnapshot() async throws {
        let (b, work, saved) = try await secondTurnWithBuildOutput()
        XCTAssertEqual(try b.desk.changes(topic: b.topic), [])
        b.engine.setTopicFolder(.claude, to: nil)
        XCTAssertEqual(b.state.archive.conversations.first?.workFolder, "")
        XCTAssertFalse(exists(work))
        XCTAssertFalse(b.desk.canUndo(topic: b.topic))
        XCTAssertEqual(try read(source.appendingPathComponent("note.txt")), "Original")
        try checkKeptSnapshot(b, saved)
    }

    func testDiscardAfterAnotherTurnCanBeConfirmedWithoutErasingTheLongSnapshot() async throws {
        let (b, work, saved) = try await secondTurnWithBuildOutput()
        try write("Unsaved", to: work.appendingPathComponent("note.txt"))
        b.engine.refresh(b.topic)
        let question = try XCTUnwrap(b.engine.discardReviewedCopy(.claude, topic: b.topic, answer: nil))
        XCTAssertEqual(question.refusal.path, WindowsRecycleFixture.path(b.desk.staging.stageDirectory(b.topic)))
        XCTAssertTrue(b.desk.canUndo(topic: b.topic))
        XCTAssertEqual(try WindowsRecycleFixture.read(saved), WindowsRecycleFixture.payload)
        XCTAssertNil(b.engine.discardReviewedCopy(.claude, topic: b.topic, answer: question))
        XCTAssertFalse(exists(work))
        XCTAssertEqual(try read(source.appendingPathComponent("note.txt")), "Original")
        try checkKeptSnapshot(b, saved)
    }

    private func checkKeptSnapshot(_ b: Bench, _ saved: URL) throws {
        let round = b.desk.root.appendingPathComponent("rounds/\(b.topic)", isDirectory: true)
        guard case .snapshots(_, let outcome)? = reports.last else { return XCTFail("The owner needs the retained location") }
        XCTAssertEqual(outcome.remainingSnapshots.map(\.path), [round.path])
        XCTAssertEqual(outcome.refusals.values.first?.reason, .pathTooLong)
        XCTAssertEqual(try WindowsRecycleFixture.read(saved), WindowsRecycleFixture.payload)
        let next = try DeskWorkspace(root: b.desk.root)
        XCTAssertFalse(next.canUndo(topic: b.topic))
        _ = try next.workingFolder(topic: b.topic, agent: .claude, original: source.path)
        XCTAssertFalse(next.canUndo(topic: b.topic), "The previous snapshot must never attach to a new working copy.")
        try next.beginRound(topic: b.topic, agent: .claude, original: source.path)
        XCTAssertTrue(next.canUndo(topic: b.topic))
        let folder = round.deletingLastPathComponent()
        let retained = try TransactionFiles().children(of: folder).filter { $0.lastPathComponent.hasPrefix("retained-\(b.topic)-") }
        XCTAssertEqual(retained.count, 1)
        let archived = try XCTUnwrap(retained.first).appendingPathComponent("work/.build").appendingPathComponent(saved.lastPathComponent)
        XCTAssertEqual(try WindowsRecycleFixture.read(archived), WindowsRecycleFixture.payload)
    }

    func testReviewedDiscardIsBoundToTheMemberTopicAndExactFolderAndChecksTheJournalAgain() async throws {
        let (b, work, saved) = try await secondTurnWithBuildOutput()
        let question = try XCTUnwrap(b.engine.discardReviewedCopy(.claude, topic: b.topic, answer: nil))
        let folder = source.standardizedFileURL.path
        XCTAssertTrue(question.matches(.claude, topic: b.topic, folder: folder))
        XCTAssertFalse(question.matches(.codex, topic: b.topic, folder: folder))
        XCTAssertFalse(question.matches(.claude, topic: UUID(), folder: folder))
        XCTAssertFalse(question.matches(.claude, topic: b.topic, folder: folder + "2"))
        b.state.archive.conversations[0].agent = .codex
        XCTAssertNil(b.engine.discardReviewedCopy(.codex, topic: b.topic, answer: question))
        guard case .failure(is WorkspaceStaging.StaleDiscard)? = reports.last else { return XCTFail("Another member was accepted") }
        b.state.archive.conversations[0].agent = .claude
        let other = UUID()
        b.state.archive.conversations[0].id = other
        reports.removeAll()
        XCTAssertNil(b.engine.discardReviewedCopy(.claude, topic: other, answer: question))
        guard case .failure(is WorkspaceStaging.StaleDiscard)? = reports.last else { return XCTFail("Another topic was accepted") }
        b.state.archive.conversations[0].id = b.topic
        reports.removeAll()
        b.state.archive.conversations[0].workFolder = folder + "2"
        XCTAssertNil(b.engine.discardReviewedCopy(.claude, topic: b.topic, answer: question))
        guard case .failure(is WorkspaceStaging.StaleDiscard)? = reports.last else { return XCTFail("An old folder was accepted") }
        b.state.archive.conversations[0].workFolder = folder
        let journal = b.desk.root.appendingPathComponent("rounds/\(b.topic)/undo.json")
        try write("unfinished", to: journal)
        XCTAssertNil(b.engine.discardReviewedCopy(.claude, topic: b.topic, answer: question))
        guard case .failure(WorkspaceError.recoveryRequired(let path))? = reports.last else {
            return XCTFail("An unresolved undo must block permanent removal")
        }
        XCTAssertEqual(path, journal.path)
        XCTAssertEqual(try read(journal), "unfinished")
        XCTAssertTrue(exists(work))
        XCTAssertEqual(try WindowsRecycleFixture.read(saved), WindowsRecycleFixture.payload)
    }

    func testConfirmedDiscardTreatsAnIgnoredJunctionAsALeafAndNeverOpensItsTarget() async throws {
        let b = try await bench(in: source) { try self.write("Edited", to: $0.appendingPathComponent("note.txt")) }
        let work = b.desk.staging.workingDirectory(b.topic)
        let build = work.appendingPathComponent(".build", isDirectory: true)
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        _ = try WindowsRecycleFixture.makeLongFile(in: build, length: 300)
        let target = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let file = target.appendingPathComponent("keep.txt")
        try write("Outside", to: file)
        let unlocked = target.appendingPathComponent("unlocked.txt")
        try write("Keep", to: unlocked)
        try WindowsFileFixture.junction(at: build.appendingPathComponent("debug"), to: target)
        let unlock = try WindowsFileFixture.denyDeletion(of: file)
        defer { unlock() }
        let answer = try XCTUnwrap(b.engine.discardReviewedCopy(.claude, topic: b.topic, answer: nil))
        XCTAssertNil(b.engine.discardReviewedCopy(.claude, topic: b.topic, answer: answer))
        // The stage also disappears when a partial discard moves it aside.
        // Only a completed removal leaves no remainder and clears the undo point.
        XCTAssertTrue(reports.isEmpty, "An interrupted removal is not success: \(reports)")
        let discarded = b.desk.staging.stageDirectory(b.topic).deletingLastPathComponent().appendingPathComponent("discarded")
        XCTAssertTrue(try TransactionFiles().children(of: discarded).isEmpty)
        XCTAssertFalse(exists(b.desk.root.appendingPathComponent("rounds/\(b.topic)")))
        XCTAssertFalse(exists(work))
        XCTAssertEqual(try read(file), "Outside")
        XCTAssertEqual(try read(unlocked), "Keep")
        XCTAssertEqual(try read(source.appendingPathComponent("note.txt")), "Original")
    }

    func testRebuildingAfterAnIncompleteDiscardDoesNotReattachUndoOrSweepTheRemainder() async throws {
        let b = try await bench(in: source) { try self.write("Keep", to: $0.appendingPathComponent("note.txt")) }
        let stage = b.desk.staging.stageDirectory(b.topic)
        let aside = stage.deletingLastPathComponent().appendingPathComponent("discarded/reviewed-\(UUID())")
        try FileManager.default.createDirectory(at: aside.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertTrue(b.desk.canUndo(topic: b.topic))
        try FileManager.default.moveItem(at: stage, to: aside)
        let next = try DeskWorkspace(root: b.desk.root)
        _ = try next.workingFolder(topic: b.topic, agent: .claude, original: source.path)
        XCTAssertFalse(next.canUndo(topic: b.topic))
        try next.staging.discard(id: b.topic)
        XCTAssertEqual(try read(aside.appendingPathComponent("work/note.txt")), "Keep")
        XCTAssertEqual(try read(source.appendingPathComponent("note.txt")), "Original")
    }

    func testRetainedPersonalSnapshotCannotBeCompletedOrRecoveredAsANewTurn() async throws {
        let b = try await bench(in: nil) { _ in }
        let snapshot = b.desk.root.appendingPathComponent("rounds/\(b.topic)", isDirectory: true)
        let after = snapshot.appendingPathComponent("personal-after")
        let saved = try WindowsRecycleFixture.makeLongFile(in: snapshot.appendingPathComponent("work"))
        XCTAssertTrue(b.desk.canUndo(topic: b.topic))
        b.engine.setTopicFolder(.claude, to: source)
        XCTAssertEqual(b.state.archive.conversations.first?.workFolder, source.standardizedFileURL.path)
        XCTAssertFalse(b.desk.canUndo(topic: b.topic))
        let next = try DeskWorkspace(root: b.desk.root)
        try WorkspaceCopies().remove(after)
        try next.recoverInterruptedRound(topic: b.topic, agent: .claude, original: "")
        XCTAssertFalse(exists(snapshot.appendingPathComponent("interrupted-personal")))
        XCTAssertThrowsError(try next.finishRound(topic: b.topic, agent: .claude, original: ""))
        XCTAssertFalse(exists(after))
        XCTAssertEqual(try WindowsRecycleFixture.read(saved), WindowsRecycleFixture.payload)
    }

    func testPermanentDiscardRequiresUnchangedCopyIncludingIgnoredFilesAndSnapshotsStayReversible() async throws {
        let b = try await bench(in: source) { try self.write("Edited", to: $0.appendingPathComponent("note.txt")) }
        b.engine.applyChanges(.claude)
        let stage = b.desk.staging.stageDirectory(b.topic)
        let work = b.desk.staging.workingDirectory(b.topic)
        let note = work.appendingPathComponent("note.txt")
        try write("Third", to: note)
        let build = work.appendingPathComponent(".build", isDirectory: true)
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        _ = try WindowsRecycleFixture.makeLongFile(in: build)
        b.engine.refresh(b.topic)
        func ask() throws -> DeskEngine.DiscardQuestion {
            let question = try XCTUnwrap(b.engine.discardReviewedCopy(.claude, topic: b.topic, answer: nil))
            XCTAssertEqual(question.refusal.reason, .pathTooLong)
            XCTAssertEqual(question.refusal.path, WindowsRecycleFixture.path(stage))
            XCTAssertTrue(b.desk.canUndo(topic: b.topic))
            return question
        }
        let release = try WindowsFileFixture.watchFolder(work)
        XCTAssertNil(b.engine.discardReviewedCopy(.claude, topic: b.topic, answer: nil))
        release()
        guard case .failure(is DeskWorkspace.BusyCopy)? = reports.last else {
            return XCTFail("A watched copy with a long child must first be closed, got \(reports)")
        }
        XCTAssertTrue(b.desk.canUndo(topic: b.topic))
        let first = try ask()
        let openedWhileDeciding = try WindowsFileFixture.watchFolder(work)
        _ = b.engine.discardReviewedCopy(.claude, topic: b.topic, answer: first)
        openedWhileDeciding()
        guard case .failure(let busy as DeskWorkspace.BusyCopy)? = reports.last else {
            return XCTFail("Expected a new sharing conflict, got \(reports)")
        }
        XCTAssertEqual(busy.path, WindowsRecycleFixture.path(stage))
        XCTAssertTrue(b.desk.canUndo(topic: b.topic))
        let unchanged = try ask()
        try write("Other", to: note)
        _ = b.engine.discardReviewedCopy(.claude, topic: b.topic, answer: unchanged)
        XCTAssertEqual(try read(note), "Other")
        let second = try ask()
        let ignored = build.appendingPathComponent("new.txt")
        try write("New", to: ignored)
        _ = b.engine.discardReviewedCopy(.claude, topic: b.topic, answer: second)
        XCTAssertEqual(try read(ignored), "New")
        let approved = try ask()
        _ = b.engine.discardReviewedCopy(.claude, topic: b.topic, answer: approved)
        XCTAssertFalse(exists(stage))
        XCTAssertFalse(b.desk.canUndo(topic: b.topic))
        XCTAssertTrue(exists(trash.appendingPathComponent("rounds/\(b.topic)")))
        XCTAssertFalse(exists(trash.appendingPathComponent(b.topic.uuidString)))
        XCTAssertEqual(try read(source.appendingPathComponent("note.txt")), "Edited")
    }
    #endif

    func testChoosingThePersonalFolderAgainKeepsUndoAndTheSession() async throws {
        let bench = try await bench(in: nil) { try self.write("tea", to: $0.appendingPathComponent("tea.txt")) }
        let before = bench.state.archive
        XCTAssertTrue(bench.engine.undoable.contains(bench.topic))

        bench.engine.setTopicFolder(.claude, to: nil)

        XCTAssertTrue(bench.state.archive == before)
        XCTAssertTrue(bench.desk.canUndo(topic: bench.topic))
        bench.engine.undoRound(.claude, topicID: bench.topic)
        XCTAssertFalse(exists(try bench.desk.personalFolder(.claude).appendingPathComponent("tea.txt")))
    }

    func testChoosingTheOriginalFolderAgainKeepsUndoOfAppliedChanges() async throws {
        let bench = try await bench(in: source) { try self.write("Edited", to: $0.appendingPathComponent("note.txt")) }
        bench.engine.applyChanges(.claude)
        XCTAssertEqual(try read(source.appendingPathComponent("note.txt")), "Edited")
        let before = bench.state.archive

        bench.engine.setTopicFolder(.claude, to: source.appendingPathComponent("../original", isDirectory: true))

        XCTAssertTrue(bench.state.archive == before)
        bench.engine.undoRound(.claude, topicID: bench.topic)
        XCTAssertEqual(try read(source.appendingPathComponent("note.txt")), "Original")
    }

    func testChoosingTheOriginalFolderThroughALinkKeepsUndo() async throws {
        let link = root.appendingPathComponent("link")
        do {
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        } catch {
            #if os(Windows)
            // A junction exercises the same alias with accounts that cannot create symbolic links.
            try WindowsFileFixture.junction(at: link, to: source)
            #else
            throw error
            #endif
        }
        let bench = try await bench(in: source) { try self.write("Edited", to: $0.appendingPathComponent("note.txt")) }
        bench.engine.applyChanges(.claude)
        let before = bench.state.archive
        reports = []

        bench.engine.setTopicFolder(.claude, to: link)

        // A refusal would also leave the topic as it was, so nothing may have been reported.
        XCTAssertTrue(reports.isEmpty, "Choosing the current folder again must do nothing, got \(reports)")
        XCTAssertTrue(bench.state.archive == before)
        bench.engine.undoRound(.claude, topicID: bench.topic)
        XCTAssertEqual(try read(source.appendingPathComponent("note.txt")), "Original")
    }

    /// With nothing to undo, choosing the folder again stays the way to rebuild the copy from the original.
    func testChoosingTheOriginalFolderAgainRebuildsACopyWithNothingToLose() async throws {
        let bench = try await bench(in: source) { _ in }
        bench.engine.undoRound(.claude, topicID: bench.topic)
        XCTAssertTrue(bench.desk.hasCompleteCopy(topic: bench.topic))

        bench.engine.setTopicFolder(.claude, to: source)

        XCTAssertFalse(bench.desk.hasCopy(topic: bench.topic))
        XCTAssertNil(bench.state.archive.conversations.first?.sessionID)
    }

    /// The owner can open the copy in the file manager and edit it between rounds.
    func testEditsMadeAfterTheLastRefreshStopTheSwitch() async throws {
        let bench = try await bench(in: source) { _ in }
        XCTAssertEqual(bench.engine.changes[bench.topic], [])
        let edited = bench.desk.staging.workingDirectory(bench.topic).appendingPathComponent("note.txt")
        try write("Edited by hand", to: edited)

        bench.engine.setTopicFolder(.claude, to: nil)

        guard case .unappliedChanges? = reports.last else { return XCTFail("Expected a refusal, got \(reports)") }
        XCTAssertEqual(try? read(edited), "Edited by hand")
        XCTAssertEqual(bench.state.archive.conversations.first?.workFolder, source.standardizedFileURL.path)
        XCTAssertEqual(bench.engine.changes[bench.topic]?.map(\.path), ["note.txt"], "The owner has to see what is left to apply.")
    }

    func testFailedFirstComparisonReportsTheCopyAndRecoversAfterRemovingTheBlockedPath() async throws {
        let b = try await bench(in: source) {
            try self.write("Edited", to: $0.appendingPathComponent("note.txt"))
            try self.write("local-fixture-only", to: $0.appendingPathComponent(".env"))
        }
        let failure = try XCTUnwrap(b.engine.comparisonFailures[b.topic])
        XCTAssertEqual(failure.copy, b.desk.staging.workingDirectory(b.topic))
        guard case PrivacyError.blockedPath(".env") = failure.cause else { return XCTFail("Missing path") }
        XCTAssertNil(b.engine.changes[b.topic])
        XCTAssertEqual(try read(source.appendingPathComponent("note.txt")), "Original")
        try FileManager.default.removeItem(at: failure.copy.appendingPathComponent(".env"))
        b.engine.refresh(b.topic)
        XCTAssertNil(b.engine.comparisonFailures[b.topic])
        XCTAssertEqual(b.engine.changes[b.topic]?.map(\.path), ["note.txt"])
        b.engine.applyChanges(.claude)
        XCTAssertEqual(try read(source.appendingPathComponent("note.txt")), "Edited")
        XCTAssertEqual(b.engine.changes[b.topic], [])
    }

    func testFailedNewComparisonKeepsEarlierEvidenceUntilExplicitDiscard() async throws {
        let b = try await bench(in: source) { try self.write("Edited", to: $0.appendingPathComponent("note.txt")) }
        let copy = b.desk.staging.workingDirectory(b.topic)
        try write("local-fixture-only", to: copy.appendingPathComponent(".env"))
        b.engine.refresh(b.topic)
        XCTAssertNotNil(b.engine.comparisonFailures[b.topic])
        XCTAssertEqual(b.engine.changes[b.topic]?.map(\.path), ["note.txt"])
        b.engine.discardCopy(.claude)
        XCTAssertNil(b.engine.comparisonFailures[b.topic])
        XCTAssertEqual(b.engine.changes[b.topic], [])
        XCTAssertFalse(exists(copy))
        XCTAssertEqual(try read(source.appendingPathComponent("note.txt")), "Original")
    }

    func testComparisonWarningClearsWhenReloadingTheArchive() async throws {
        let b = try await bench(in: source) { try self.write("local-fixture-only", to: $0.appendingPathComponent(".env")) }
        XCTAssertNotNil(b.engine.comparisonFailures[b.topic])
        b.engine.resetForReload()
        XCTAssertTrue(b.engine.comparisonFailures.isEmpty)
    }

    /// One private file in the copy makes the whole comparison fail, which used to read as "no changes".
    func testACopyThatCannotBeComparedIsMovedToTheTrash() async throws {
        let bench = try await bench(in: source) {
            try self.write("Edited", to: $0.appendingPathComponent("note.txt"))
            try self.write("MODE=fixture", to: $0.appendingPathComponent(".env"))
        }
        XCTAssertThrowsError(try bench.desk.changes(topic: bench.topic))

        bench.engine.setTopicFolder(.claude, to: nil)

        XCTAssertEqual(bench.state.archive.conversations.first?.workFolder, "")
        let saved = trash.appendingPathComponent("\(bench.topic.uuidString)/work/note.txt")
        XCTAssertEqual(try? read(saved), "Edited")
        XCTAssertEqual(reports.count, 1)
        guard case let .copyMovedToTrash(copy, snapshots, failure)? = reports.last else {
            return XCTFail("Expected the new location, got \(reports)")
        }
        XCTAssertEqual(copy.path, trash.appendingPathComponent(bench.topic.uuidString).path)
        XCTAssertTrue(snapshots.trashedSnapshots.isEmpty && snapshots.remainingSnapshots.isEmpty)
        XCTAssertNil(failure)
    }

    func testTheFolderStaysWhenACopyThatCannotBeComparedCannotBeTrashed() async throws {
        let bench = try await bench(in: source) {
            try self.write("Edited", to: $0.appendingPathComponent("note.txt"))
            try self.write("MODE=fixture", to: $0.appendingPathComponent(".env"))
        }
        let before = bench.state.archive
        trashFails = true

        bench.engine.setTopicFolder(.claude, to: nil)

        XCTAssertTrue(bench.state.archive == before)
        XCTAssertEqual(try? read(bench.desk.staging.workingDirectory(bench.topic).appendingPathComponent("note.txt")), "Edited")
        XCTAssertTrue(bench.desk.canUndo(topic: bench.topic))
        guard case .failure? = reports.last else { return XCTFail("Expected a failure, got \(reports)") }
    }

    /// An incomplete copy blocks the next round. After a restart nobody knows its changes, and choosing the
    /// folder again must keep getting the topic out of it.
    func testAnIncompleteCopyIsMovedToTheTrashSoTheTopicCanGoOn() async throws {
        let bench = try await bench(in: source) { try self.write("Edited", to: $0.appendingPathComponent("note.txt")) }
        try FileManager.default.removeItem(at: bench.desk.staging.baselineDirectory(bench.topic))
        let restarted = engine(bench.state, runner: ScriptedRunner(), desk: bench.desk, activity: ActivityState())
        restarted.refresh(bench.topic)

        restarted.setTopicFolder(.claude, to: source)

        XCTAssertEqual(try? read(trash.appendingPathComponent("\(bench.topic.uuidString)/work/note.txt")), "Edited")
        XCTAssertNoThrow(try bench.desk.beginRound(topic: bench.topic, agent: .claude, original: source.path))
    }

    /// The copy is already in the Trash when clearing the undo snapshot fails: the owner still has to learn where it is.
    func testACleanupFailureAfterTheCopyMovedStillReportsWhereItIs() async throws {
        let bench = try await bench(in: source) {
            try self.write("Edited", to: $0.appendingPathComponent("note.txt"))
            try self.write("MODE=fixture", to: $0.appendingPathComponent(".env"))
        }
        let before = bench.state.archive
        #if os(Windows)
        // The copy moves first, then the shell preflight on the snapshot
        // must reject an open handle that denies delete sharing.
        let blocker = bench.desk.root.appendingPathComponent("rounds/\(bench.topic)/busy")
        try write("Open", to: blocker)
        let release = try WindowsFileFixture.denyDeletion(of: blocker)
        bench.engine.setTopicFolder(.claude, to: nil)
        release()
        #else
        files.fails = true
        bench.engine.setTopicFolder(.claude, to: nil)
        #endif

        let saved = trash.appendingPathComponent(bench.topic.uuidString)
        XCTAssertEqual(try? read(saved.appendingPathComponent("work/note.txt")), "Edited")
        XCTAssertEqual(reports.count, 1)
        guard case .copyMovedToTrash(let copy, _, let failure)? = reports.last else {
            return XCTFail("Expected the location, got \(reports)")
        }
        XCTAssertEqual(copy.path, saved.path)
        #if os(Windows)
        let refusal = try XCTUnwrap(failure as? RecycleFailure)
        XCTAssertEqual(refusal.reason, .inUse)
        XCTAssertEqual(refusal.path, WindowsRecycleFixture.path(blocker.deletingLastPathComponent()))
        XCTAssertEqual(try read(blocker), "Open")
        #else
        XCTAssertEqual((failure as? CocoaError)?.code, .fileWriteNoPermission)
        #endif
        XCTAssertTrue(bench.state.archive == before)
        XCTAssertEqual(bench.engine.undoable.contains(bench.topic), bench.desk.canUndo(topic: bench.topic))

        files.fails = false
        bench.engine.setTopicFolder(.claude, to: nil)
        XCTAssertEqual(bench.state.archive.conversations.first?.workFolder, "")
        #if os(Windows)
        XCTAssertEqual(try read(saved.appendingPathComponent("work/note.txt")), "Edited")
        XCTAssertEqual(try read(trash.appendingPathComponent("rounds/\(bench.topic)/busy")), "Open")
        #endif
    }

    /// Changes the owner has seen must not leave the topic just because the copy can no longer be compared.
    func testListedChangesStopTheSwitchWhenTheCopyCannotBeCompared() async throws {
        let bench = try await bench(in: source) { try self.write("Edited", to: $0.appendingPathComponent("note.txt")) }
        XCTAssertEqual(bench.engine.changes[bench.topic]?.map(\.path), ["note.txt"])
        let work = bench.desk.staging.workingDirectory(bench.topic)
        try write("MODE=fixture", to: work.appendingPathComponent(".env"))
        let before = bench.state.archive

        for _ in 0..<2 { // the first refusal must not make the second attempt succeed
            bench.engine.setTopicFolder(.claude, to: nil)
            guard case .unappliedChanges? = reports.last else { return XCTFail("Expected a refusal, got \(reports)") }
            XCTAssertTrue(bench.state.archive == before)
            XCTAssertEqual(try? read(work.appendingPathComponent("note.txt")), "Edited")
            XCTAssertTrue(bench.desk.canUndo(topic: bench.topic))
            XCTAssertEqual(bench.engine.changes[bench.topic]?.map(\.path), ["note.txt"])
            bench.engine.refresh(bench.topic) // reopening the topic must not forget them either
        }
    }

    /// A copy folder renamed in the file manager still lies beside the other one, with the changes in it.
    private func checkRenaming(_ part: (DeskWorkspace, UUID) -> URL, refreshFirst: Bool, line: UInt = #line) async throws {
        let bench = try await bench(in: source) { try self.write("Edited", to: $0.appendingPathComponent("note.txt")) }
        XCTAssertEqual(bench.engine.changes[bench.topic]?.map(\.path), ["note.txt"], line: line)
        let before = bench.state.archive
        let folder = part(bench.desk, bench.topic), work = bench.desk.staging.workingDirectory(bench.topic)
        let renamed = folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + "-old", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: renamed)
        let note = (folder == work ? renamed : work).appendingPathComponent("note.txt")
        if refreshFirst { bench.engine.refresh(bench.topic) }

        for attempt in 1...2 {
            reports = []
            bench.engine.setTopicFolder(.claude, to: nil)
            guard reports.count == 1, case .unappliedChanges? = reports.last else {
                return XCTFail("Attempt \(attempt): expected a refusal, got \(reports)", line: line)
            }
            XCTAssertTrue(bench.state.archive == before, line: line)
            XCTAssertEqual(try? read(note), "Edited", line: line)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trash.path), [], line: line)
            XCTAssertEqual(bench.engine.changes[bench.topic]?.map(\.path), ["note.txt"], line: line)
        }

        try FileManager.default.moveItem(at: renamed, to: folder)
        bench.engine.undoRound(.claude, topicID: bench.topic)
        XCTAssertEqual(try? read(work.appendingPathComponent("note.txt")), "Original", line: line)
    }

    func testARenamedWorkFolderKeepsTheListedChanges() async throws {
        try await checkRenaming({ $0.staging.workingDirectory($1) }, refreshFirst: false)
        try await checkRenaming({ $0.staging.workingDirectory($1) }, refreshFirst: true)
    }

    func testARenamedBaselineKeepsTheListedChanges() async throws {
        try await checkRenaming({ $0.staging.baselineDirectory($1) }, refreshFirst: false)
        try await checkRenaming({ $0.staging.baselineDirectory($1) }, refreshFirst: true)
    }

    /// While a recovery record waits there is nothing to compare, but the changes from before it are still known.
    func testAPendingRecoveryDoesNotForgetTheListedChanges() async throws {
        let bench = try await bench(in: source) { try self.write("Edited", to: $0.appendingPathComponent("note.txt")) }
        let record = bench.desk.root.appendingPathComponent("rounds/\(bench.topic.uuidString)/undo.json")
        try write("unreadable", to: record)
        bench.engine.refresh(bench.topic)
        XCTAssertNotNil(bench.engine.recoveryNotices[bench.topic])
        try FileManager.default.removeItem(at: record)
        try write("MODE=fixture", to: bench.desk.staging.workingDirectory(bench.topic).appendingPathComponent(".env"))
        bench.engine.refresh(bench.topic)
        XCTAssertNil(bench.engine.recoveryNotices[bench.topic])
        let before = bench.state.archive

        bench.engine.setTopicFolder(.claude, to: nil)

        guard case .unappliedChanges? = reports.last else { return XCTFail("Expected a refusal, got \(reports)") }
        XCTAssertTrue(bench.state.archive == before)
        XCTAssertEqual(bench.engine.changes[bench.topic]?.map(\.path), ["note.txt"])
    }

    func testChangesTakenBackByHandNoLongerStopTheSwitch() async throws {
        let bench = try await bench(in: source) { try self.write("Edited", to: $0.appendingPathComponent("note.txt")) }
        XCTAssertEqual(bench.engine.changes[bench.topic]?.map(\.path), ["note.txt"])
        try write("Original", to: bench.desk.staging.workingDirectory(bench.topic).appendingPathComponent("note.txt"))

        bench.engine.setTopicFolder(.claude, to: nil)

        XCTAssertEqual(bench.state.archive.conversations.first?.workFolder, "")
        XCTAssertFalse(bench.desk.hasCopy(topic: bench.topic))
    }

    /// "Show working folder" opens the task copy, so the file picker can offer it as a new original.
    func testFoldersThatTheSwitchWouldClearAreRefused() async throws {
        let bench = try await bench(in: source) {
            try FileManager.default.createDirectory(at: $0.appendingPathComponent("sub"), withIntermediateDirectories: true)
            try self.write("Edited", to: $0.appendingPathComponent("note.txt"))
            try self.write("New", to: $0.appendingPathComponent("sub/new.txt"))
        }
        bench.engine.applyChanges(.claude)
        let before = bench.state.archive
        let work = try XCTUnwrap(bench.engine.folderURL(for: .claude))
        XCTAssertEqual(work.path, bench.desk.staging.workingDirectory(bench.topic).path)
        let snapshot = bench.desk.root.appendingPathComponent("rounds/\(bench.topic.uuidString)/work")
        XCTAssertTrue(exists(snapshot))

        for folder in [work, work.appendingPathComponent("sub"), snapshot, bench.desk.root, root.appendingPathComponent("missing")] {
            reports = []
            bench.engine.setTopicFolder(.claude, to: folder)
            guard case .failure? = reports.last else { return XCTFail("Expected a refusal for \(folder.path), got \(reports)") }
            XCTAssertTrue(bench.state.archive == before)
            XCTAssertEqual(try? read(work.appendingPathComponent("note.txt")), "Edited")
        }

        bench.engine.undoRound(.claude, topicID: bench.topic)
        XCTAssertEqual(try read(source.appendingPathComponent("note.txt")), "Original")
        XCTAssertFalse(exists(source.appendingPathComponent("sub/new.txt")))
    }

    /// The same menu item shows the personal folder; choosing it there is choosing the current folder again.
    func testChoosingThePersonalFolderInTheFilePickerKeepsUndo() async throws {
        let bench = try await bench(in: nil) { try self.write("tea", to: $0.appendingPathComponent("tea.txt")) }
        let before = bench.state.archive

        bench.engine.setTopicFolder(.claude, to: try XCTUnwrap(bench.engine.folderURL(for: .claude)))

        XCTAssertTrue(bench.state.archive == before)
        XCTAssertTrue(bench.desk.canUndo(topic: bench.topic))
    }
}

/// Fails to delete the undo snapshot of a round, and nothing else.
private final class RoundRemovalFailure: FileManager, @unchecked Sendable {
    var fails = false
    override func removeItem(at url: URL) throws {
        if fails, url.deletingLastPathComponent().lastPathComponent == "rounds" { throw CocoaError(.fileWriteNoPermission) }
        try super.removeItem(at: url)
    }
}
