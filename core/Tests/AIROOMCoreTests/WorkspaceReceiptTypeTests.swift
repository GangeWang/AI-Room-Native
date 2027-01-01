import Foundation
import XCTest
@testable import AIROOMCore

/// The baseline alone cannot describe a round after its first acceptance.
final class WorkspaceReceiptTypeTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var owner: URL { root.appendingPathComponent("owner") }
    private var staging: WorkspaceStaging!

    override func setUpWithError() throws {
        let volume = ProcessInfo.processInfo.environment["AIROOM_VERIFY_VOLUME"].map { URL(fileURLWithPath: $0) }
        root = (volume ?? fm.temporaryDirectory).appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: owner, withIntermediateDirectories: true)
        try put("start", in: owner, at: "a.txt")
        staging = try WorkspaceStaging(storage: root.appendingPathComponent("copies"))
    }

    override func tearDownWithError() throws {
        if let root { try fm.removeItem(at: root) }
    }

    private func put(_ value: String, in directory: URL, at path: String) throws {
        let file = directory.appendingPathComponent(path)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(value.utf8).write(to: file)
    }

    private func text(_ path: String) throws -> String {
        try String(contentsOf: owner.appendingPathComponent(path), encoding: .utf8)
    }

    private func delivered(_ id: UUID) throws -> URL {
        let work = try staging.prepare(id: id, source: owner)
        try put("first", in: work, at: "one")
        try staging.writeBack(id: id, original: owner, remembers: true)
        XCTAssertEqual(try text("one"), "first")
        return work
    }

    func testEmptyFolderCannotEraseAnEarlierDelivery() throws { try secondAcceptance(child: nil) }
    func testNonemptyFolderGetsTheSameEarlyRefusal() throws { try secondAcceptance(child: "child") }
    func testGeneratedChildDoesNotTurnAReplacementIntoDeletion() throws { try secondAcceptance(child: ".build/b") }

    private func secondAcceptance(child: String?) throws {
        let id = UUID()
        let work = try delivered(id)
        let entry = work.appendingPathComponent("one")
        try fm.removeItem(at: entry)
        try fm.createDirectory(at: entry, withIntermediateDirectories: false)
        if let child { try put("new", in: entry, at: child) }
        try put("second", in: work, at: "a.txt")
        let receipt = staging.stageDirectory(id).appendingPathComponent("written/files.json")
        let original = try Data(contentsOf: receipt)
        // Read-only review is still possible even for a saved round with the old shape.
        XCTAssertFalse(try staging.changes(id: id).isEmpty)
        XCTAssertThrowsError(try staging.writeBack(id: id, original: owner, remembers: true)) { error in
            guard case WorkspaceTypeChange.fileToFolder("one") = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertEqual(try text("one"), "first")
        XCTAssertEqual(try text("a.txt"), "start")
        XCTAssertEqual(try Data(contentsOf: receipt), original)
        try staging.requireNoWriteBack(id)
        try fm.removeItem(at: entry)
        try put("corrected", in: work, at: "one")
        try staging.writeBack(id: id, original: owner, remembers: true)
        XCTAssertEqual(try text("one"), "corrected")
        XCTAssertEqual(try text("a.txt"), "second")
    }

    func testIntentionalDeletionIsNotAFileReceiptAtNextAcceptance() throws {
        let id = UUID()
        let work = try delivered(id)
        let entry = work.appendingPathComponent("one")
        try fm.removeItem(at: entry)
        try staging.writeBack(id: id, original: owner, remembers: true)
        XCTAssertFalse(fm.fileExists(atPath: owner.appendingPathComponent("one").path))
        try fm.createDirectory(at: entry, withIntermediateDirectories: false)
        try put("other", in: work, at: "a.txt")
        try staging.writeBack(id: id, original: owner, remembers: true)
        XCTAssertEqual(try text("a.txt"), "other")
    }

    func testObservedFileDoesNotBecomeAnAcceptedFile() throws {
        let id = UUID()
        let work = try staging.prepare(id: id, source: owner)
        for directory in [work, owner] { try put("observed", in: directory, at: "one") }
        try staging.rememberFound(id: id, original: owner)
        let entry = work.appendingPathComponent("one")
        try fm.removeItem(at: entry)
        try fm.createDirectory(at: entry, withIntermediateDirectories: false)
        try put("other", in: work, at: "a.txt")
        try staging.writeBack(id: id, original: owner, remembers: true)
        XCTAssertEqual(try text("one"), "observed")
        XCTAssertEqual(try text("a.txt"), "other")
    }

    func testReopenedProjectChecksAnEarlierAcceptanceBeforePublishingOtherChanges() throws {
        let project = try ProjectWorkspace(root: root.appendingPathComponent("project"), flowID: UUID())
        let id = UUID()
        let work = try project.roundFolder(id, original: owner.path)
        try put("first", in: work, at: "one")
        try project.acceptRound(id, original: owner.path, reported: project.roundChanges(id))
        let one = work.appendingPathComponent("one")
        try fm.removeItem(at: one)
        try fm.createDirectory(at: one, withIntermediateDirectories: false)
        try put("second", in: work, at: "a.txt")
        let reported = try project.roundChanges(id)
        XCTAssertTrue(try project.reopenRound(id, original: owner.path, reported: reported))
        XCTAssertThrowsError(try project.acceptRound(id, original: owner.path, reported: reported)) { error in
            guard case WorkspaceTypeChange.fileToFolder("one") = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertEqual(try text("one"), "first")
        XCTAssertEqual(try text("a.txt"), "start")
        XCTAssertEqual(try project.roundChanges(id), reported)
        try project.rounds.requireNoWriteBack(id)
    }

    func testEmptyBaselineFolderAllowsOrdinaryAddition() throws { try emptyBaseline(writeBack: false) }
    func testEmptyBaselineFolderAllowsProjectAddition() throws { try emptyBaseline(writeBack: true) }

    private func emptyBaseline(writeBack: Bool) throws {
        let id = UUID()
        let work = try staging.prepare(id: id, source: owner)
        let old = staging.baselineDirectory(id).appendingPathComponent("notes")
        try fm.createDirectory(at: old, withIntermediateDirectories: false)
        try put("new", in: work, at: "notes")
        if writeBack {
            try staging.writeBack(id: id, original: owner, remembers: true)
        } else {
            _ = try staging.apply(id: id, original: owner)
        }
        XCTAssertEqual(try text("notes"), "new")
    }

    func testIgnoredBaselineChildStillCountsWhenOwnerFolderIsMissing() throws {
        let id = UUID()
        let work = try staging.prepare(id: id, source: owner)
        try put("generated", in: staging.baselineDirectory(id), at: "notes/.build/item")
        try put("new", in: work, at: "notes")
        try put("other", in: work, at: "a.txt")
        XCTAssertThrowsError(try staging.writeBack(id: id, original: owner, remembers: true)) { error in
            guard case WorkspaceTypeChange.folderToFile("notes") = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertFalse(fm.fileExists(atPath: owner.appendingPathComponent("notes").path))
        XCTAssertEqual(try text("a.txt"), "start")
    }

    private enum OwnerState { case absent, empty, added }
    func testOwnerRemovedEmptyFolderAllowsNewFileAndUndo() throws { try desk(.absent) }
    func testOwnersEmptyFolderStillBlocksTheBatch() throws { try desk(.empty) }
    func testOwnersNewChildStillBlocksTheBatch() throws { try desk(.added) }

    private func desk(_ state: OwnerState) throws {
        let desk = try WorkspaceRecyclePolicy.desk(in: root.appendingPathComponent("state"))
        let topic = UUID()
        func begin() throws -> URL {
            try desk.beginRound(topic: topic, agent: .claude, original: owner.path)
            return try desk.workingFolder(topic: topic, agent: .claude, original: owner.path)
        }

        try put("old", in: owner, at: "notes/x.txt")
        let first = try begin()
        try fm.removeItem(at: first.appendingPathComponent("notes/x.txt"))
        try desk.apply(topic: topic, original: owner.path)
        let notes = owner.appendingPathComponent("notes")
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: notes.path).isEmpty)
        switch state {
        case .absent: try fm.removeItem(at: notes)
        case .empty: break
        case .added: try put("owner", in: notes, at: "new.txt")
        }
        let second = try begin()
        try fm.removeItem(at: second.appendingPathComponent("notes"))
        try put("proposal", in: second, at: "notes")
        try put("second", in: second, at: "a.txt")
        if state == .absent {
            try desk.apply(topic: topic, original: owner.path)
            XCTAssertEqual(try text("notes"), "proposal")
            XCTAssertEqual(try text("a.txt"), "second")
            try desk.undoRound(topic: topic, agent: .claude, original: owner.path)
            XCTAssertFalse(fm.fileExists(atPath: notes.path))
        } else {
            XCTAssertThrowsError(try desk.apply(topic: topic, original: owner.path)) { error in
                guard case WorkspaceTypeChange.folderToFile("notes") = error else { return XCTFail("Unexpected error: \(error)") }
            }
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: notes.path), state == .added ? ["new.txt"] : [])
            if state == .added { XCTAssertEqual(try text("notes/new.txt"), "owner") }
        }
        XCTAssertEqual(try text("a.txt"), "start")
        XCTAssertNil(desk.recoveryJournal(topic: topic))
    }
}
