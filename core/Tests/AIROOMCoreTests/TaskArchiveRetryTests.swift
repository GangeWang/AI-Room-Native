import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

final class TaskArchiveRetryTests: XCTestCase {
    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let task = UUID(), round = UUID()
    private let files = TransactionFiles()
    private var original: URL { root.appendingPathComponent("source") }
    private var parent: URL { root.appendingPathComponent("round-recovery") }
    private var flow: ProjectFlow!
    private var draft: URL!
    private enum Stop: Error { case beforeMarker }

    private func store() throws -> TaskConflictBackup {
        try TaskConflictBackup(tasks: WorkspaceStaging(storage: root.appendingPathComponent("tasks")), root: root)
    }

    override func setUpWithError() throws {
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        try Data("A".utf8).write(to: original.appendingPathComponent("note"))
        flow = ProjectFlow(title: "Draft", folder: original.path, members: [.codex])
        draft = try store().tasks.prepare(id: task, source: original)
        try Data("B".utf8).write(to: draft.appendingPathComponent("note"))
    }

    override func tearDownWithError() throws {
        if fm.fileExists(atPath: root.path) { try WorkspaceCopies().remove(root) }
    }

    private func save(_ beforeCompletion: () throws -> Void = {}) throws -> URL {
        try store().save(flow, round: round, task: task, beforeCompletion: beforeCompletion)
    }

    private func interrupt() throws -> URL {
        XCTAssertThrowsError(try save { throw Stop.beforeMarker }) { XCTAssertTrue($0 is Stop) }
        let list = try files.children(of: parent)
        XCTAssertEqual(list.count, 1)
        let folder = try XCTUnwrap(list.first)
        XCTAssertNil(try files.entry(at: folder.appendingPathComponent("complete")))
        return folder
    }

    private func checkDraft() throws {
        XCTAssertEqual(try Data(contentsOf: draft.appendingPathComponent("note")), Data("B".utf8))
        XCTAssertEqual(try Data(contentsOf: original.appendingPathComponent("note")), Data("A".utf8))
    }

    func testFourMarkerFailuresReuseUnpublishedBytesAcrossReopen() throws {
        let first = try interrupt()
        let before = first.appendingPathComponent("before-0")
        let id = try XCTUnwrap(files.entry(at: before))
        for _ in 1...3 {
            XCTAssertEqual(try interrupt().lastPathComponent, first.lastPathComponent)
            XCTAssertEqual(try files.entry(at: before), id)
            try checkDraft()
        }
        let ready = try save()
        XCTAssertEqual(ready.lastPathComponent, first.lastPathComponent)
        XCTAssertEqual(try files.entry(at: before), id)
        XCTAssertEqual(try Data(contentsOf: before), Data("B".utf8))
        XCTAssertEqual(try Data(contentsOf: first.appendingPathComponent("after-0")), Data("A".utf8))
        XCTAssertEqual(Set(try files.children(of: first).map(\.lastPathComponent)),
                       ["files.json", "before-0", "after-0", "complete"])
        XCTAssertEqual(try save().lastPathComponent, first.lastPathComponent)
        XCTAssertEqual(try files.children(of: parent).count, 1)
        try checkDraft()
    }

    func testInterruptedCopyFillsOnlyMissingPayload() throws {
        let first = try interrupt()
        let before = first.appendingPathComponent("before-0")
        let id = try XCTUnwrap(files.entry(at: before))
        let after = first.appendingPathComponent("after-0")
        try fm.removeItem(at: after)
        XCTAssertEqual(try save().lastPathComponent, first.lastPathComponent)
        XCTAssertEqual(try files.entry(at: before), id)
        XCTAssertEqual(try Data(contentsOf: after), Data("A".utf8))
        try checkDraft()
    }

    func testUnrelatedTaskAndProjectCannotAcquireThePendingCopy() throws {
        let first = try interrupt()
        let other = ProjectFlow(title: "Other", folder: original.path, members: [.codex])
        let backup = try store()
        let anotherTask = UUID()
        let work = try backup.tasks.prepare(id: anotherTask, source: original)
        try Data("B".utf8).write(to: work.appendingPathComponent("note"))
        let otherProject = try backup.save(other, round: round, task: task)
        let otherRound = try backup.save(flow, round: UUID(), task: task)
        let otherCopy = try backup.save(flow, round: round, task: anotherTask)
        XCTAssertEqual(Set([first, otherProject, otherRound, otherCopy].map(\.lastPathComponent)).count, 4)
        XCTAssertNil(try files.entry(at: first.appendingPathComponent("complete")))
        XCTAssertEqual(try save().lastPathComponent, first.lastPathComponent)
        try checkDraft()
    }

    private func preserved(_ folder: URL) throws {
        XCTAssertNotEqual(try save().lastPathComponent, folder.lastPathComponent)
        XCTAssertNil(try files.entry(at: folder.appendingPathComponent("complete")))
        try checkDraft()
    }

    func testSameLengthPayloadChangeIsPreserved() throws {
        let first = try interrupt()
        let file = first.appendingPathComponent("before-0")
        try Data("C".utf8).write(to: file)
        try preserved(first)
        XCTAssertEqual(try Data(contentsOf: file), Data("C".utf8))
    }

    func testUnknownChildIsNotIncludedOrRemoved() throws {
        let first = try interrupt()
        let extra = first.appendingPathComponent("foreign")
        try Data("other".utf8).write(to: extra)
        try preserved(first)
        XCTAssertEqual(try Data(contentsOf: extra), Data("other".utf8))
    }

    func testDamagedOwnerIndexRemainsUntouched() throws {
        let first = try interrupt()
        let index = first.appendingPathComponent("files.json")
        try Data("{".utf8).write(to: index)
        try preserved(first)
        XCTAssertEqual(try Data(contentsOf: index), Data("{".utf8))
    }

    func testDifferentDirectoryWithIdenticalFilesIsNotResumed() throws {
        let first = try interrupt()
        let moved = root.appendingPathComponent("moved")
        try fm.moveItem(at: first, to: moved)
        try fm.copyItem(at: moved, to: first)
        try preserved(first)
        XCTAssertNil(try files.entry(at: moved.appendingPathComponent("complete")))
    }

    func testChangedLiveDraftRequiresAnotherBackupEvenIfNewBytesAreNotCopiedYet() throws {
        let first = try interrupt()
        try fm.removeItem(at: first.appendingPathComponent("before-0"))
        try Data("D".utf8).write(to: draft.appendingPathComponent("note"))
        let second = try save()
        XCTAssertNotEqual(second.lastPathComponent, first.lastPathComponent)
        XCTAssertNil(try files.entry(at: first.appendingPathComponent("before-0")))
        XCTAssertEqual(try Data(contentsOf: second.appendingPathComponent("before-0")), Data("D".utf8))
    }

    func testLinkIsNotUsedEvenWhenItPointsToTheSameBytes() throws {
        let first = try interrupt()
        let moved = root.appendingPathComponent("outside")
        try fm.moveItem(at: first, to: moved)
        #if os(Windows)
        try WindowsFileFixture.junction(at: first, to: moved)
        #else
        try fm.createSymbolicLink(at: first, withDestinationURL: moved)
        #endif
        XCTAssertNotEqual(try save().lastPathComponent, first.lastPathComponent)
        XCTAssertEqual(try files.entry(at: first)?.kind, .other)
        XCTAssertNil(try files.entry(at: moved.appendingPathComponent("complete")))
        try checkDraft()
    }

    private func rejectLinkedItem(_ name: String) throws {
        let first = try interrupt()
        let file = try XCTUnwrap(files.children(of: first).first { $0.lastPathComponent.hasPrefix(name) })
        let other = root.appendingPathComponent("retained")
        let bytes = try Data(contentsOf: file)
        try files.linkExclusive(from: file, to: other)
        try preserved(first)
        XCTAssertEqual(try Data(contentsOf: other), bytes)
        XCTAssertEqual(try files.entry(at: file), try files.entry(at: other))
    }

    func testHardLinkedIndexCannotAuthorizeRestart() throws { try rejectLinkedItem("files.json") }
    func testHardLinkedPayloadCannotAuthorizeRestart() throws { try rejectLinkedItem("before-0") }
    func testHardLinkedPendingMarkerIsNotPublished() throws { try rejectLinkedItem("pending-") }

    func testNewLinkJustBeforePublicationPreventsCommit() throws {
        let first = try interrupt()
        let payload = first.appendingPathComponent("before-0")
        let other = root.appendingPathComponent("external")
        XCTAssertThrowsError(try save { try files.linkExclusive(from: payload, to: other) })
        XCTAssertNil(try files.entry(at: first.appendingPathComponent("complete")))
        XCTAssertEqual(try files.entry(at: payload), try files.entry(at: other))
        try checkDraft()
    }

    func testUnexpectedMarkerBeforePublicationIsNotReplaced() throws {
        let first = try interrupt()
        let marker = first.appendingPathComponent("complete")
        let other = Data(repeating: 1, count: 32)
        XCTAssertThrowsError(try save { try other.write(to: marker, options: .withoutOverwriting) })
        XCTAssertEqual(try Data(contentsOf: marker), other)
        XCTAssertNotEqual(try save().lastPathComponent, first.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: marker), other)
        try checkDraft()
    }
}
