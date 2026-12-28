import AIROOMFiles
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
    private let files = RoundRemovalFailure()

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-desk-folder-\(UUID())", isDirectory: true)
        trash = root.appendingPathComponent("trash", isDirectory: true)
        source = root.appendingPathComponent("original", isDirectory: true)
        for folder in [trash!, source!] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try write("Original", to: source.appendingPathComponent("note.txt"))
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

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
                                     copies: WorkspaceCopies(manager: files)) { [unowned self] snapshot in
            if trashFails { throw CocoaError(.fileWriteNoPermission) }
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
