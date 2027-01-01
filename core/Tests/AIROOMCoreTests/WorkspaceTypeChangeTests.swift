import Foundation
import XCTest
@testable import AIROOMCore

final class WorkspaceTypeChangeTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var owner: URL { root.appendingPathComponent("owner") }
    private let path = "docs/data"
    private let nested = "docs/data/sub/note.txt"

    override func setUpWithError() throws {
        let volume = ProcessInfo.processInfo.environment["AIROOM_VERIFY_VOLUME"].map { URL(fileURLWithPath: $0) }
        let fresh = (volume ?? fm.temporaryDirectory).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: fresh, withIntermediateDirectories: false)
        root = fresh
        try write("untouched", "a.txt", in: owner)
    }
    override func tearDownWithError() throws { if let root { try fm.removeItem(at: root) } }

    private func write(_ value: String, _ name: String, in folder: URL) throws {
        let file = folder.appendingPathComponent(name)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(value.utf8).write(to: file)
    }

    private func read(_ name: String, in folder: URL) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    private func change(_ folder: URL, toFolder: Bool) throws {
        try fm.removeItem(at: folder.appendingPathComponent(path))
        try write("proposed", toFolder ? nested : path, in: folder)
        try write("later", "a.txt", in: folder)
    }

    private func refuses(_ toFolder: Bool, _ body: () throws -> Void) {
        XCTAssertThrowsError(try body()) { error in
            let message = error.localizedDescription
            XCTAssertTrue(message.contains("「docs/data」"), message)
            XCTAssertTrue(message.contains(toFolder ? "檔案改成資料夾" : "資料夾改成檔案"), message)
            XCTAssertTrue(message.contains("另取名稱"), message)
            XCTAssertTrue(message.contains("未寫入"), message)
        }
    }

    private func desk(_ toFolder: Bool) throws {
        try write("original", toFolder ? path : nested, in: owner)
        let desk = try WorkspaceRecyclePolicy.desk(in: root)
        let topic = UUID()
        try desk.beginRound(topic: topic, agent: .claude, original: owner.path)
        let work = try desk.workingFolder(topic: topic, agent: .claude, original: owner.path)
        try change(work, toFolder: toFolder)
        if !toFolder { try write("owner-only", "docs/data/new.txt", in: owner) }
        XCTAssertEqual(try desk.changes(topic: topic).count, 3)
        refuses(toFolder) { try desk.apply(topic: topic, original: owner.path) }
        XCTAssertEqual(try read("a.txt", in: owner), "untouched")
        XCTAssertEqual(try read(toFolder ? path : nested, in: owner), "original")
        if !toFolder { XCTAssertEqual(try read("docs/data/new.txt", in: owner), "owner-only") }
        XCTAssertNil(desk.recoveryJournal(topic: topic))
        XCTAssertEqual(try read(toFolder ? nested : path, in: work), "proposed")
        XCTAssertEqual(try desk.changes(topic: topic).count, 3)
    }

    func testDeskRefusesFileToFolderBeforeAnyOtherEdit() throws { try desk(true) }
    func testDeskRefusesFolderToFileAndProtectsOwnerAdditions() throws { try desk(false) }

    private func project(_ toFolder: Bool) throws {
        try write("original", toFolder ? path : nested, in: owner)
        let ws = try ProjectWorkspace(root: root.appendingPathComponent("state"), flowID: UUID())
        let r = UUID(), task = UUID()
        let round = try ws.roundFolder(r, original: owner.path)
        let draft = try ws.taskFolder(task, round: r)
        try change(draft, toFolder: toFolder)
        refuses(toFolder) { try ws.mergeTask(task, round: r) }
        XCTAssertEqual(try read("a.txt", in: round), "untouched")
        XCTAssertEqual(try read(toFolder ? path : nested, in: round), "original")
        XCTAssertEqual(try read(toFolder ? nested : path, in: draft), "proposed")
        XCTAssertNil(try ws.merged(task, round: r))
        try ws.tasks.requireNoWriteBack(task)

        // A saved round from a different version still needs an acceptance check.
        try change(round, toFolder: toFolder)
        if !toFolder { try write("owner-only", "docs/data/new.txt", in: owner) }
        let reported = try ws.roundChanges(r)
        XCTAssertEqual(reported.count, 3)
        refuses(toFolder) { try ws.acceptRound(r, original: owner.path, reported: reported) }
        XCTAssertEqual(try read("a.txt", in: owner), "untouched")
        XCTAssertEqual(try read(toFolder ? path : nested, in: owner), "original")
        if !toFolder { XCTAssertEqual(try read("docs/data/new.txt", in: owner), "owner-only") }
        XCTAssertEqual(try ws.roundChanges(r), reported)
        XCTAssertTrue(try ws.reopenRound(r, original: owner.path, reported: reported))
        XCTAssertEqual(try read(toFolder ? nested : path, in: round), "proposed")
        try ws.rounds.requireNoWriteBack(r)
    }

    func testProjectMergeAndAcceptanceRefuseFileToFolder() throws { try project(true) }
    func testProjectMergeAndAcceptanceRefuseFolderToFile() throws { try project(false) }

    func testEmptyFolderDoesNotLookLikeAnIntentionalDeletion() throws {
        try write("original", path, in: owner)
        let staging = try WorkspaceStaging(storage: root.appendingPathComponent("copies"))
        let id = UUID()
        let work = try staging.prepare(id: id, source: owner)
        let entry = work.appendingPathComponent(path)
        try fm.removeItem(at: entry)
        try fm.createDirectory(at: entry, withIntermediateDirectories: false)
        try write("later", "a.txt", in: work)
        refuses(true) { _ = try staging.apply(id: id, original: owner) }
        XCTAssertEqual(try read(path, in: owner), "original")
        XCTAssertEqual(try read("a.txt", in: owner), "untouched")
        try staging.requireNoWriteBack(id)
    }

    func testAlternateSpellingUsesActualDirectoryLookupOnThisVolume() throws {
        try write("original", path, in: owner)
        let staging = try WorkspaceStaging(storage: root.appendingPathComponent("copies"))
        let id = UUID()
        let work = try staging.prepare(id: id, source: owner)
        let entry = work.appendingPathComponent(path)
        try fm.removeItem(at: entry)
        try fm.createDirectory(at: work.appendingPathComponent("docs/DATA"), withIntermediateDirectories: false)
        if fm.fileExists(atPath: entry.path) {
            refuses(true) { _ = try staging.apply(id: id, original: owner) }
            XCTAssertEqual(try read(path, in: owner), "original")
        } else {
            // Two distinct paths. Empty directories are not delivered.
            XCTAssertEqual(try staging.apply(id: id, original: owner), [FileChange(path: path, kind: .deleted)])
            XCTAssertFalse(fm.fileExists(atPath: owner.appendingPathComponent(path).path))
        }
    }

    func testFixingTheNamesLetsTheOriginalRequestBeRetried() throws {
        try write("original", path, in: owner)
        let desk = try WorkspaceRecyclePolicy.desk(in: root)
        let topic = UUID()
        try desk.beginRound(topic: topic, agent: .claude, original: owner.path)
        let work = try desk.workingFolder(topic: topic, agent: .claude, original: owner.path)
        try change(work, toFolder: true)
        refuses(true) { try desk.apply(topic: topic, original: owner.path) }
        try fm.moveItem(at: work.appendingPathComponent(path), to: work.appendingPathComponent("docs/notes"))
        try write("original", path, in: work)
        XCTAssertEqual(try desk.apply(topic: topic, original: owner.path).count, 2)
        XCTAssertEqual(try read("docs/notes/sub/note.txt", in: owner), "proposed")
        XCTAssertEqual(try read(path, in: owner), "original")
        XCTAssertEqual(try read("a.txt", in: owner), "later")
        try desk.undoRound(topic: topic, agent: .claude, original: owner.path)
        XCTAssertEqual(try read(path, in: owner), "original")
        XCTAssertEqual(try read("a.txt", in: owner), "untouched")
        XCTAssertFalse(fm.fileExists(atPath: owner.appendingPathComponent("docs/notes/sub/note.txt").path))
    }

    func testDifferentSiblingNameStillAllowsDeletionAdditionAndModification() throws {
        try write("original", path, in: owner)
        let staging = try WorkspaceStaging(storage: root.appendingPathComponent("copies"))
        let id = UUID()
        let work = try staging.prepare(id: id, source: owner)
        try fm.removeItem(at: work.appendingPathComponent(path))
        try write("later", "a.txt", in: work)
        try write("one", "docs/database/info", in: work)
        XCTAssertEqual(try staging.apply(id: id, original: owner).count, 3)
        XCTAssertFalse(fm.fileExists(atPath: owner.appendingPathComponent(path).path))
        XCTAssertEqual(try read("a.txt", in: owner), "later")
        XCTAssertEqual(try read("docs/database/info", in: owner), "one")
    }
}
