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
        let desk = try DeskWorkspace(root: root.appendingPathComponent("desk", isDirectory: true)) { [unowned self] snapshot in
            if trashFails { throw CocoaError(.fileWriteNoPermission) }
            let destination = trash.appendingPathComponent(snapshot.lastPathComponent)
            try FileManager.default.moveItem(at: snapshot, to: destination)
            return destination
        }
        let activity = ActivityState()
        let engine = DeskEngine(state: state, services: DeskServices(
            runner: runner, workspace: root, activity: activity,
            report: { [unowned self] in reports.append($0) }, notify: { _ in }), deskWorkspace: desk)
        XCTAssertTrue(engine.submit("Work", attachments: [], to: .claude))
        for _ in 0..<500 where !activity.busyAgents.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(activity.busyAgents.isEmpty)
        // The round's own refresh runs just after the member stops being busy.
        engine.refresh(topic.id)
        state.archive.conversations[0].sessionID = "fixture-session"
        reports = []
        return Bench(topic: topic.id, state: state, desk: desk, engine: engine)
    }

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
        #if os(Windows)
        throw XCTSkip("Creating links needs extra rights on Windows.")
        #else
        let bench = try await bench(in: source) { try self.write("Edited", to: $0.appendingPathComponent("note.txt")) }
        bench.engine.applyChanges(.claude)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)

        bench.engine.setTopicFolder(.claude, to: link)

        XCTAssertTrue(bench.desk.canUndo(topic: bench.topic))
        XCTAssertEqual(bench.state.archive.conversations.first?.workFolder, source.standardizedFileURL.path)
        #endif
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
        guard case .snapshots(_, let result)? = reports.last else { return XCTFail("Expected the new location, got \(reports)") }
        XCTAssertEqual(result.trashedSnapshots.map(\.path), [trash.appendingPathComponent(bench.topic.uuidString).path])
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

    /// An incomplete copy blocks the next round; choosing the folder again must keep getting the topic out of it.
    func testAnIncompleteCopyIsMovedToTheTrashSoTheTopicCanGoOn() async throws {
        let bench = try await bench(in: source) { try self.write("Edited", to: $0.appendingPathComponent("note.txt")) }
        try FileManager.default.removeItem(at: bench.desk.staging.baselineDirectory(bench.topic))

        bench.engine.setTopicFolder(.claude, to: source)

        XCTAssertEqual(try? read(trash.appendingPathComponent("\(bench.topic.uuidString)/work/note.txt")), "Edited")
        XCTAssertNoThrow(try bench.desk.beginRound(topic: bench.topic, agent: .claude, original: source.path))
    }
}
