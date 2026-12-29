#if os(Windows)
import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

final class WindowsWorkspacePathsTests: XCTestCase {
    private var base: URL!
    private var source: URL { base.appendingPathComponent("s", isDirectory: true) }
    private let copies = WorkspaceCopies()
    private let original = Data("source".utf8)
    private let pending = Data("unaccepted".utf8)
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let parent = fm.temporaryDirectory.standardizedFileURL
        let name = "p" + UUID().uuidString.prefix(10)
        try WindowsFileFixture.makeFolder(named: String(name), in: parent)
        base = parent.appendingPathComponent(String(name), isDirectory: true)
        try copies.create(source)
        try original.write(to: source.appendingPathComponent("note"))
    }

    override func tearDownWithError() throws { if let base { try copies.remove(base) } }

    func testExtendingACollidingReservationCannotAliasAnOlderWorkspace() throws {
        let first = try XCTUnwrap(UUID(uuidString: "10000000-0000-0000-0000-10001234ABCD"))
        let second = try XCTUnwrap(UUID(uuidString: "20000000-0000-0000-0000-20001234ABCD"))
        let one = try WorkspacePaths.resolve(base, first, reserve: true)
        let two = try WorkspacePaths.resolve(base, second, reserve: true)
        XCTAssertEqual(one.lastPathComponent, "1234ABCD")
        XCTAssertEqual(two.lastPathComponent, "20001234ABCD")
        try copies.create(two)
        try pending.write(to: two.appendingPathComponent("note"))
        XCTAssertEqual(try WorkspacePaths.identifier(of: two), second)
        try fm.removeItem(at: base.appendingPathComponent(".id-1234ABCD"))
        XCTAssertEqual(try WorkspacePaths.resolve(base, second, reserve: true), two)
        XCTAssertEqual(try Data(contentsOf: two.appendingPathComponent("note")), pending)
    }

    func testUnownedAndCorruptShortNamesDoNotBecomeWritable() throws {
        let id = try XCTUnwrap(UUID(uuidString: "10000000-0000-0000-0000-10001234ABCD"))
        let stage = base.appendingPathComponent("1234ABCD")
        try copies.create(stage)
        try original.write(to: stage.appendingPathComponent("note"))
        XCTAssertThrowsError(try WorkspacePaths.resolve(base, id, reserve: true))
        try Data("invalid".utf8).write(to: base.appendingPathComponent(".id-1234ABCD"))
        XCTAssertThrowsError(try WorkspacePaths.identifier(of: stage))
        XCTAssertThrowsError(try WorkspacePaths.resolve(base, id, reserve: true))
        XCTAssertEqual(try Data(contentsOf: stage.appendingPathComponent("note")), original)
    }

    func testDuplicateReservationCannotHideALongerWorkspaceOrItsWriteJournal() throws {
        let first = try XCTUnwrap(UUID(uuidString: "10000000-0000-0000-0000-10001234ABCD"))
        let second = try XCTUnwrap(UUID(uuidString: "20000000-0000-0000-0000-20001234ABCD"))
        let short = try WorkspacePaths.resolve(base, first, reserve: true)
        let longer = try WorkspacePaths.resolve(base, second, reserve: true)
        try copies.create(longer)
        let journal = longer.appendingPathComponent("write-back.json")
        try pending.write(to: journal)
        try Data(second.uuidString.utf8).write(to: base.appendingPathComponent(".id-1234ABCD"))
        XCTAssertThrowsError(try WorkspacePaths.resolve(base, second, reserve: true))
        XCTAssertFalse(fm.fileExists(atPath: short.path))
        try copies.create(short)
        try original.write(to: short.appendingPathComponent("note"))
        XCTAssertThrowsError(try WorkspacePaths.resolve(base, second))
        XCTAssertThrowsError(try WorkspacePaths.identifier(of: longer))
        XCTAssertEqual(try Data(contentsOf: journal), pending)
        XCTAssertEqual(try Data(contentsOf: short.appendingPathComponent("note")), original)
    }

    func testReopeningLegacyProjectFindsOriginalRoundAndUncommittedTaskWithoutRenaming() throws {
        let flow = UUID(), round = UUID(), task = UUID()
        let old = base.appendingPathComponent("flows/" + flow.uuidString)
        let rounds = try WorkspaceStaging(storage: old.appendingPathComponent("rounds"))
        let tasks = try WorkspaceStaging(storage: old.appendingPathComponent("tasks"))
        let work = try rounds.prepare(id: round, source: source)
        let edit = try tasks.prepare(id: task, source: work)
        try pending.write(to: edit.appendingPathComponent("note"))
        let workspace = try ProjectWorkspace(root: base, flowID: flow)
        XCTAssertEqual(try workspace.roundFolder(round, original: source.path).path, work.path)
        XCTAssertEqual(workspace.existingTaskFolder(task)?.path, edit.path)
        XCTAssertEqual(try Data(contentsOf: edit.appendingPathComponent("note")), pending)
        XCTAssertFalse(fm.fileExists(atPath: old.appendingPathComponent("r").path))
        XCTAssertFalse(fm.fileExists(atPath: old.appendingPathComponent("t").path))
        XCTAssertTrue(try WorkspacePaths.matches(work.deletingLastPathComponent(), round))
    }

    func testExactUTF16BudgetCountsSurrogatePairsAndReportsWorstFileRegardlessOfOrder() throws {
        let stage = base.appendingPathComponent("1234ABCD")
        let prefix = PathRules.windows.native(stage.appendingPathComponent("work").path).utf16.count + 1
        let full = String(repeating: "a", count: 259 - prefix - 2) + "🍵"
        try WindowsCopyBudget.check(stage: stage, paths: [full])
        for paths in [[full + "z", full + "好🍵"], [full + "好🍵", full + "z"]] {
            XCTAssertThrowsError(try WindowsCopyBudget.check(stage: stage, paths: paths)) {
                XCTAssertEqual($0 as? WindowsCopyBudget, WindowsCopyBudget(file: full + "好🍵", excess: 3))
            }
        }
    }

    func testNoncanonicalRoundNameCannotHideAPendingWriteFromDeletion() throws {
        let flow = ProjectFlow(title: "review", folder: source.path, members: [.claude])
        let workspace = try ProjectWorkspace(root: base, flowID: flow.id)
        let id = try XCTUnwrap(UUID(uuidString: "10000000-0000-0000-0000-10001234ABCD"))
        let work = try workspace.roundFolder(id, original: source.path)
        let stage = work.deletingLastPathComponent()
        let recovery = ProjectWriteRecovery(root: base, flow: flow)
        XCTAssertFalse(recovery.hasPendingWrite)
        try pending.write(to: stage.appendingPathComponent("write-back.json"))
        let side = workspace.rounds.storage.appendingPathComponent("recovering")
        let renamed = workspace.rounds.storage.appendingPathComponent("1234abcd")
        try fm.moveItem(at: stage, to: side)
        try fm.moveItem(at: side, to: renamed)
        XCTAssertTrue(recovery.hasPendingWrite)
        XCTAssertThrowsError(try recovery.requireClear())
        XCTAssertEqual(try Data(contentsOf: renamed.appendingPathComponent("write-back.json")), pending)
    }

    /// A short source may fit while its staged destination would not. Build the
    /// longest item from the actual prefix so the test also works in a long TEMP.
    private func addOverflow(to directory: URL, destination: URL) throws -> String {
        let count = 262 - PathRules.windows.native(destination.path).utf16.count - 1
        XCTAssertGreaterThan(count, 25)
        let relative = "nested/" + String(repeating: "b", count: count - 7)
        try copies.create(directory.appendingPathComponent("nested"))
        try TransactionFiles().writeNew(original, to: directory.appendingPathComponent(relative))
        return relative
    }

    func testPreflightPreservesFreshRoundAndPriorTaskEdits() throws {
        let project = try ProjectWorkspace(root: base, flowID: UUID())
        let round = UUID(), task = UUID()
        let integration = try project.roundFolder(round, original: source.path)
        let work = try project.taskFolder(task, round: round)
        try pending.write(to: work.appendingPathComponent("note"))
        let taskOverflow = try addOverflow(to: integration, destination: work)
        XCTAssertThrowsError(try project.taskFolder(task, round: round)) {
            XCTAssertEqual($0 as? WindowsCopyBudget, WindowsCopyBudget(file: taskOverflow, excess: 3))
        }
        XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("note")), pending)
        try pending.write(to: integration.appendingPathComponent("note"))
        let overflow = try addOverflow(to: source, destination: integration)
        XCTAssertThrowsError(try project.roundFolder(round, original: source.path, fresh: true)) {
            XCTAssertEqual($0 as? WindowsCopyBudget, WindowsCopyBudget(file: overflow, excess: 3))
        }
        XCTAssertEqual(try Data(contentsOf: integration.appendingPathComponent("note")), pending)
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("note")), original)
    }

    func testDeskOverBudgetDoesNotRetireAnOlderSnapshotOrCreateAPendingRound() throws {
        let desk = try WorkspaceRecyclePolicy.desk(in: base)
        let topic = UUID()
        let snapshot = desk.roundDirectory(topic)
        _ = try WorkspacePaths.resolve(snapshot.deletingLastPathComponent(), topic, reserve: true)
        try copies.create(snapshot.appendingPathComponent("baseline"))
        try pending.write(to: snapshot.appendingPathComponent("note"))
        let overflow = try addOverflow(to: source, destination: desk.staging.workingDirectory(topic))
        let before = try fm.contentsOfDirectory(atPath: snapshot.deletingLastPathComponent().path).sorted()
        XCTAssertThrowsError(try desk.beginRound(topic: topic, agent: .claude, original: source.path, commit: {})) {
            XCTAssertEqual($0 as? WindowsCopyBudget, WindowsCopyBudget(file: overflow, excess: 3))
        }
        XCTAssertEqual(try Data(contentsOf: snapshot.appendingPathComponent("note")), pending)
        XCTAssertFalse(fm.fileExists(atPath: snapshot.appendingPathComponent("retained").path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: snapshot.deletingLastPathComponent().path).sorted(), before)
        XCTAssertFalse(desk.hasCopy(topic: topic))
    }

    func testIgnoredBuildOutputDoesNotEnterThePathBudget() throws {
        let desk = try WorkspaceRecyclePolicy.desk(in: base)
        let topic = UUID()
        let build = source.appendingPathComponent(".build")
        try copies.create(build)
        _ = try addOverflow(to: build, destination: desk.staging.workingDirectory(topic))
        let work = try desk.workingFolder(topic: topic, agent: .claude, original: source.path)
        XCTAssertTrue(desk.hasCompleteCopy(topic: topic))
        XCTAssertFalse(fm.fileExists(atPath: work.appendingPathComponent(".build").path))
    }
}
#endif
