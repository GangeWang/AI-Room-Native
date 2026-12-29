#if os(Windows)
import AIROOMFiles
import AIROOMProcesses
import Foundation
import XCTest
@testable import AIROOMCore

/// The app's own data directory costs about 42 UTF-16 units before a workspace
/// is appended. Use the actual entry points, including the second task copy.
final class WindowsCopyLengthTests: XCTestCase {
    private let fm = FileManager.default
    private var state: URL!
    private var source: URL { state.appendingPathComponent("site", isDirectory: true) }
    private let first = Data("original".utf8)
    private let edit = Data("edited".utf8)
    private let path = "工程🍵" + String(repeating: "a", count: 72) + "/資料" + String(repeating: "b", count: 89) + "/chapter.txt"
    private var changes: [FileChange] { [FileChange(path: path, kind: .modified)] }

    override func setUpWithError() throws {
        // The test harness can put its own run ID below the user's Temp.
        var parent = fm.temporaryDirectory.standardizedFileURL
        if parent.path.utf16.count > 35, let local = ProcessInfo.processInfo.environment["LOCALAPPDATA"] {
            let temp = URL(fileURLWithPath: local, isDirectory: true).appendingPathComponent("Temp", isDirectory: true)
            if temp.path.utf16.count < parent.path.utf16.count, fm.fileExists(atPath: temp.path) { parent = temp }
        }
        let width = max(6, 42 - parent.path.utf16.count - 1)
        let name = String(UUID().uuidString.prefix(width)).padding(toLength: width, withPad: "a", startingAt: 0)
        // CreateDirectoryW refuses existing names. Never adopt the parent or an old directory.
        try WindowsFileFixture.makeFolder(named: name, in: parent)
        state = parent.appendingPathComponent(name, isDirectory: true)
        XCTAssertEqual(path.utf16.count, 180)
        let item = source.appendingPathComponent(path)
        try fm.createDirectory(at: item.deletingLastPathComponent(), withIntermediateDirectories: true)
        try first.write(to: item, options: .withoutOverwriting)
    }

    override func tearDownWithError() throws {
        if let state { try WorkspaceCopies().remove(state) }
    }

    private func read(_ folder: URL) throws -> Data {
        try WorkspaceRoot.readRegularFile(folder.appendingPathComponent(path)).data
    }

    /// The working directory itself must be usable by an ordinary Windows child.
    /// The command is constant. All writes are made in the verified test copy.
    private func checkChild(in folder: URL, expected: Data) throws {
        let item = folder.appendingPathComponent(path)
        let deep = item.deletingLastPathComponent()
        XCTAssertLessThan(PathRules.windows.native(item.path).utf16.count, 260)
        XCTAssertLessThan(PathRules.windows.native(deep.path).utf16.count, 248)
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:/Windows"
        let cmd = URL(fileURLWithPath: system).appendingPathComponent("System32/cmd.exe")
        let child = ChildProcess(executable: cmd, arguments: ["/d", "/c", "type chapter.txt"], directory: deep)
        var output = Data()
        let status = try child.runReadingOutput(timeout: 20) { output.append($0) }
        XCTAssertEqual(status, 0)
        XCTAssertEqual(output, expected)
    }

    func testDeskCanRunAChildApplyUndoAndDiscardADeepCopyAfterRestart() throws {
        let topic = UUID()
        let bin = WorkspaceRecycleBin(root: state)
        let desk = try WorkspaceRecyclePolicy.desk(in: state)
        try desk.beginRound(topic: topic, agent: .codex, original: source.path)
        let work = try desk.workingFolder(topic: topic, agent: .codex, original: source.path)
        try checkChild(in: work, expected: first)
        try edit.write(to: work.appendingPathComponent(path))
        try desk.finishRound(topic: topic, agent: .codex, original: source.path)
        XCTAssertEqual(try desk.changes(topic: topic), changes)
        XCTAssertEqual(try read(source), first)
        XCTAssertEqual(try desk.apply(topic: topic, original: source.path), changes)
        XCTAssertEqual(try read(source), edit)

        let restarted = try WorkspaceRecyclePolicy.desk(in: state)
        XCTAssertTrue(restarted.canUndo(topic: topic))
        try restarted.undoRound(topic: topic, agent: .codex, original: source.path)
        XCTAssertFalse(restarted.canUndo(topic: topic))
        XCTAssertEqual(try read(source), first)
        XCTAssertEqual(try read(work), first)
        XCTAssertTrue(try restarted.changes(topic: topic).isEmpty)

        try restarted.beginRound(topic: topic, agent: .codex, original: source.path)
        try edit.write(to: work.appendingPathComponent(path))
        try restarted.finishRound(topic: topic, agent: .codex, original: source.path)
        let discarded = try restarted.discard(topic: topic)
        XCTAssertTrue(discarded.remainingSnapshots.isEmpty)
        XCTAssertTrue(discarded.refusals.isEmpty)
        let stage = restarted.staging.stageDirectory(topic)
        let snapshot = restarted.roundDirectory(topic)
        let moved = try bin.contents().filter { [stage.path, snapshot.path].contains($0.original.path) }
        XCTAssertEqual(moved.count, 2)
        XCTAssertEqual(Set(moved.map { $0.original.path }), [stage.path, snapshot.path])
        let saved = try moved.map { item in
            let files = try restarted.staging.inventory(item.location)
            return try files.filter { $0.key.hasSuffix("/" + path) }.map { try WorkspaceRoot.readRegularFile($0.value).data }
        }
        XCTAssertTrue(saved.allSatisfy { $0.contains(first) }, "Both backups keep the original bytes.")
        XCTAssertEqual(saved.flatMap { $0 }.filter { $0 == edit }.count, 1, "Keep the unaccepted edit in the moved copy.")
        XCTAssertFalse(restarted.hasCopy(topic: topic))
        XCTAssertFalse(restarted.canUndo(topic: topic))
        XCTAssertEqual(try read(source), first)
        for item in moved { try bin.restore(item.id) }
        let restored = try WorkspaceRecyclePolicy.desk(in: state)
        XCTAssertTrue(restored.canUndo(topic: topic))
        XCTAssertEqual(try read(work), edit)
        try restored.undoRound(topic: topic, agent: .codex, original: source.path)
        XCTAssertEqual(try read(work), first)
        XCTAssertEqual(try read(source), first)
    }

    func testProjectCanRunAChildInBothCopiesAndMergeAcceptAndDropTheRound() throws {
        let flow = UUID(), round = UUID(), task = UUID()
        let project = try ProjectWorkspace(root: state, flowID: flow)
        let integration = try project.roundFolder(round, original: source.path)
        try checkChild(in: integration, expected: first)
        let work = try project.taskFolder(task, round: round)
        try checkChild(in: work, expected: first)
        try edit.write(to: work.appendingPathComponent(path))
        XCTAssertEqual(try read(integration), first)
        XCTAssertEqual(try read(source), first)
        let bin = WorkspaceRecycleBin(root: state)
        let folder = project.rounds.storage.deletingLastPathComponent()
        try bin.move(folder)
        let held = try XCTUnwrap(bin.contents().first { $0.original.path == folder.path })
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        try bin.restore(held.id)
        try checkChild(in: integration, expected: first)
        try checkChild(in: work, expected: edit)
        let restarted = try ProjectWorkspace(root: state, flowID: flow)
        XCTAssertEqual(restarted.existingTaskFolder(task)?.path, work.path)
        XCTAssertEqual(restarted.taskChanges(task), changes)
        XCTAssertEqual(try restarted.mergeTask(task, round: round), changes)
        XCTAssertNil(restarted.existingTaskFolder(task))
        XCTAssertEqual(try restarted.merged(task, round: round), 0)
        XCTAssertEqual(try read(source), first)
        try checkChild(in: integration, expected: edit)
        try restarted.acceptRound(round, original: source.path, reported: changes)
        XCTAssertEqual(try read(source), edit)
        restarted.dropRound(round)
        XCTAssertFalse(restarted.hasRound(round))
        XCTAssertEqual(try read(source), edit)
    }
}
#endif
