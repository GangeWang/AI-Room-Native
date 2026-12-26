import Foundation
import XCTest
@testable import AIROOMCore

/// The same production staging and write-back code also runs without the rest of Core.
final class WorkspaceReplayTests: XCTestCase {
    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("工作 🍵 \(UUID())")
    private var source: URL { root.appendingPathComponent("source", isDirectory: true) }
    private let id = UUID()
    private enum Failure: Error { case stopped }

    override func setUpWithError() throws {
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    private func staging() throws -> WorkspaceStaging {
        try WorkspaceStaging(storage: root.appendingPathComponent("copies", isDirectory: true), releases: ReleasedFiles())
    }

    @discardableResult
    private func put(_ text: String, _ path: String, in folder: URL) throws -> URL {
        let file = folder.appendingPathComponent(path)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    func testIndependentCopiesOmitGeneratedAndWithheldFiles() throws {
        let stage = try staging()
        let file = try put("before", "資料/tea.txt", in: source)
        try put("private", ".env", in: source)
        try put("noise", ".build/ignore.txt", in: source)
        try put("visible", "build/keep.txt", in: source)
        let work = try stage.prepare(id: id, source: source)
        let baseline = stage.baselineDirectory(id)
        for dir in [baseline, work] {
            XCTAssertEqual(try stage.inventory(dir).keys.sorted(), ["build/keep.txt", "資料/tea.txt"])
        }
        try put("after", "資料/tea.txt", in: work)
        XCTAssertEqual(try text(file), "before")
        XCTAssertEqual(try text(baseline.appendingPathComponent("資料/tea.txt")), "before")
        XCTAssertEqual(try stage.preview(id: id, file: "資料/tea.txt").after, "after")
        XCTAssertThrowsError(try stage.prepare(id: id, source: source))
        try stage.discard(id: id)
        XCTAssertEqual(try text(file), "before")
        XCTAssertFalse(fm.fileExists(atPath: work.path))
    }

    func testContentReleaseOnlyCoversTheReviewedBytes() throws {
        let file = try put("ACCESS_TOKEN=abcd1234efgh5678\n", "Config.swift", in: source)
        let releases = ReleasedFiles()
        let stage = try WorkspaceStaging(storage: root.appendingPathComponent("copies"), releases: releases)
        let withheld = try WorkspaceStaging.survey(source, releases: releases)
        XCTAssertEqual(withheld.map(\.path), ["Config.swift"])
        releases.replace(with: [try XCTUnwrap(withheld.first?.digest)])
        let approved = try stage.prepare(id: id, source: source)
        XCTAssertTrue(fm.fileExists(atPath: approved.appendingPathComponent("Config.swift").path))
        try Data("ACCESS_TOKEN=anotherTestValue123\n".utf8).write(to: file)
        let other = try stage.prepare(id: UUID(), source: source)
        XCTAssertFalse(fm.fileExists(atPath: other.appendingPathComponent("Config.swift").path))
    }

    func testCancellationAfterFirstCopyRemovesOnlyIncompleteStage() throws {
        let stage = try staging()
        let first = try put("first", "a", in: source)
        try put("second", "b", in: source)
        let work = stage.workingDirectory(id)
        XCTAssertThrowsError(try stage.prepare(id: id, source: source) {
            if self.fm.fileExists(atPath: work.appendingPathComponent("a").path) { throw Failure.stopped }
        }) { XCTAssertTrue($0 is Failure) }
        XCTAssertFalse(fm.fileExists(atPath: stage.stageDirectory(id).path))
        XCTAssertEqual(try text(first), "first")
    }

    func testQuotaAndOverlappingStorageAreRejectedBeforeCopy() throws {
        let stage = try WorkspaceStaging(storage: root.appendingPathComponent("storage"), maximumBytes: 3)
        try put("1234", "a", in: source)
        XCTAssertThrowsError(try stage.prepare(id: id, source: source)) {
            guard case WorkspaceError.exceedsLimit = $0 else { return XCTFail("wrong size error") }
        }
        XCTAssertThrowsError(try stage.prepare(id: id, source: root)) {
            guard case WorkspaceError.unsafeFile = $0 else { return XCTFail("overlap not rejected") }
            XCTAssertEqual($0.localizedDescription, "不允許符號連結、特殊檔案或不安全路徑：專案與工作副本存放位置不能互相包含")
        }
        XCTAssertFalse(fm.fileExists(atPath: stage.stageDirectory(id).path))
    }

    func testAddingOverWithheldFileNeverOverwritesOriginal() throws {
        let stage = try staging()
        let file = try put("kept", ".env", in: source)
        let work = try stage.prepare(id: id, source: source)
        try put("other", ".env", in: work)
        XCTAssertThrowsError(try stage.apply(id: id, original: source))
        XCTAssertEqual(try text(file), "kept")
    }

    func testCommitFailureRestoresAddedModifiedDeletedAndBaseline() throws {
        let stage = try staging()
        let a = try put("first", "a", in: source)
        let b = try put("second", "b", in: source)
        let work = try stage.prepare(id: id, source: source)
        try put("changed", "a", in: work)
        try fm.removeItem(at: work.appendingPathComponent("b"))
        try put("new", "nested/added", in: work)
        let added = source.appendingPathComponent("nested/added")
        let baseline = stage.baselineDirectory(id).appendingPathComponent("a")
        XCTAssertThrowsError(try stage.apply(id: id, original: source, rebaseline: true) { changes in
            XCTAssertEqual(changes.map(\.kind), [.modified, .deleted, .added])
            XCTAssertEqual(try self.text(a), "changed")
            XCTAssertFalse(self.fm.fileExists(atPath: b.path))
            XCTAssertEqual(try self.text(added), "new")
            XCTAssertEqual(try self.text(baseline), "changed")
            throw Failure.stopped
        }) { XCTAssertTrue($0 is Failure) }
        XCTAssertEqual(try text(a), "first")
        XCTAssertEqual(try text(b), "second")
        XCTAssertFalse(fm.fileExists(atPath: added.path))
        XCTAssertEqual(try text(baseline), "first")
        XCTAssertEqual(try stage.changes(id: id).count, 3)
        XCTAssertEqual(try stage.apply(id: id, original: source, rebaseline: true) { _ in }.count, 3)
        XCTAssertTrue(try stage.changes(id: id).isEmpty)
    }

    func testConflictPreflightLeavesEarlierPathsAlone() throws {
        let stage = try staging()
        let a = try put("before", "a", in: source)
        try put("before", "z", in: source)
        let work = try stage.prepare(id: id, source: source)
        try put("after", "a", in: work)
        try put("after", "z", in: work)
        let z = try put("outside edit", "z", in: source)
        XCTAssertThrowsError(try stage.apply(id: id, original: source)) {
            guard case WorkspaceError.conflict(["z"]) = $0 else { return XCTFail("unexpected conflict") }
        }
        XCTAssertEqual(try text(a), "before")
        XCTAssertEqual(try text(z), "outside edit")
    }

    func testSymlinkedParentIsRejectedForReadingAndWriteBack() throws {
        let kept = try put("kept", "outside/item", in: root)
        let link = source.appendingPathComponent("linked")
        try fm.createSymbolicLink(at: link, withDestinationURL: kept.deletingLastPathComponent())
        let directory = try WorkspaceDirectory(source)
        XCTAssertThrowsError(try directory.readText("linked/item", offset: 0, limit: 10))
        let edit = WorkspaceDirectory.Edit(path: "linked/item", before: kept, after: nil)
        XCTAssertThrowsError(try directory.recover([edit]))
        XCTAssertThrowsError(try staging().prepare(id: id, source: source))
        XCTAssertEqual(try text(kept), "kept")
    }

    func testReaderKeepsTheOriginalRootOrPreventsRenamingIt() throws {
        try put("original", "name", in: source)
        let directory = try WorkspaceDirectory(source)
        let renamed = root.appendingPathComponent("renamed")
        #if os(Windows)
        XCTAssertThrowsError(try fm.moveItem(at: source, to: renamed))
        #else
        try fm.moveItem(at: source, to: renamed)
        try put("replacement", "name", in: source)
        #endif
        XCTAssertEqual(try directory.readText("name", offset: 0, limit: 64).text, "original")
    }

    func testUTF8PagingAndDirectoryCursorUseByteOrder() throws {
        let directory = try WorkspaceDirectory(source)
        try put("a🍵尾", "a", in: source)
        for name in ["z", "茶", ".git"] { try put("x", name, in: source) }
        let first = try directory.readText("a", offset: 0, limit: 4)
        XCTAssertEqual(first.text, "a")
        XCTAssertEqual(first.nextOffset, 1)
        let second = try directory.readText("a", offset: 1, limit: 4)
        XCTAssertEqual(second.text, "🍵")
        XCTAssertEqual(second.nextOffset, 5)
        let page = try directory.listEntries("", after: nil, limit: 2)
        XCTAssertEqual(page.entries, ["a", "z"])
        XCTAssertEqual(page.nextAfter, "z")
        XCTAssertEqual(try directory.listEntries("", after: page.nextAfter, limit: 2).entries, ["茶"])
        XCTAssertThrowsError(try directory.readText("a", offset: 2, limit: 10))
        XCTAssertThrowsError(try directory.readText("../name", offset: 0, limit: 16))
    }

    func testJournalIsExclusiveAndBlocksDiscard() throws {
        let stage = try staging()
        _ = try stage.prepare(id: id, source: source)
        let journal = stage.stageDirectory(id).appendingPathComponent("write-back.json")
        try WorkspaceDirectory.writeJournal(Data([1]), to: journal)
        XCTAssertThrowsError(try WorkspaceDirectory.writeJournal(Data([2]), to: journal)) {
            guard case WorkspaceError.recoveryRequired = $0 else { return XCTFail("wrong journal error") }
        }
        XCTAssertThrowsError(try stage.discard(id: id))
        XCTAssertEqual(try WorkspaceDirectory.readRegularFile(journal).data, Data([1]))
    }

    func testFailedRollbackPreservesNewerEditsAndJournal() throws {
        let directory = try WorkspaceDirectory(source)
        let file = try put("a", "work", in: source)
        let before = try put("a", "before", in: root)
        let after = try put("b", "after", in: root)
        let journal = root.appendingPathComponent("write-back.json")
        let edits = [WorkspaceDirectory.Edit(path: "work", before: before, after: after)]
        XCTAssertThrowsError(try directory.transact(edits, journal: journal) {
            try Data("newer".utf8).write(to: file)
            throw Failure.stopped
        }) {
            guard case WorkspaceError.recoveryRequired = $0 else { return XCTFail("missing recovery notice") }
        }
        XCTAssertEqual(try text(file), "newer")
        XCTAssertTrue(fm.fileExists(atPath: journal.path))
        XCTAssertThrowsError(try directory.recoveryEdits(edits))
    }

    func testCapturedFilesSurviveReplacementAndRecoverInReverseOrder() throws {
        let directory = try WorkspaceDirectory(source)
        let a = try put("old", "a", in: source)
        let b = try put("old", "b", in: source)
        let before = try put("old", "before", in: root)
        let after = try put("new", "after", in: root)
        let edits = try directory.snapshot(["a", "b"].map {
            .init(path: $0, before: before, after: after)
        }, inside: root, preserveUnchangedPermissions: true)
        try Data("later".utf8).write(to: after)
        try directory.recover(edits)
        XCTAssertEqual(try text(a), "new")
        XCTAssertEqual(try text(b), "new")
        let undo = try directory.recoveryEdits(edits)
        XCTAssertEqual(undo.map(\.path), ["b", "a"])
        try directory.recover(undo)
        XCTAssertEqual(try text(a), "old")
        XCTAssertEqual(try text(b), "old")
        XCTAssertTrue(try directory.recoveryEdits(edits).isEmpty)
    }

    func testApplyCannotPublishAnAlteredReplacement() throws {
        let file = try put("old", "a", in: source)
        let edited = try put("new", "new", in: root)
        let journal = root.appendingPathComponent("write-back.json")
        let recovery = DeskRecovery(folder: source, journal: journal, targets: [:])
        let record = try recovery.prepare([.init(path: "a", before: file, after: edited)], preservePermissions: true) { _, _ in [:] }
        try put("bad", "after-0", in: recovery.transactionFolder(record.id))
        XCTAssertThrowsError(try recovery.apply(record))
        XCTAssertEqual(try text(file), "old")
        XCTAssertTrue(fm.fileExists(atPath: journal.path))
    }

    func testRecoveryChecksTheWholeBaselineBeforeChangingTheOwnerFolder() throws {
        let file = try put("old", "a", in: source)
        let before = try put("old", "baseline/nested/a", in: root)
        let baseline = root.appendingPathComponent("baseline")
        let work = root.appendingPathComponent("work")
        let edited = try put("new", "nested/a", in: work)
        let journal = root.appendingPathComponent("write-back.json")
        let recovery = DeskRecovery(folder: source, journal: journal, targets: [.baseline: baseline])
        let record = try recovery.prepare([.init(path: "a", before: before, after: edited)], preservePermissions: true) { _, _ in
            [.baseline: work]
        }
        try put("new", "a", in: source)
        try put("new", "nested/a", in: baseline)
        let saved = recovery.transactionFolder(record.id).appendingPathComponent("baseline-before")
        try put("bad", "nested/a", in: saved)
        XCTAssertEqual(try recovery.availableAction(Data(contentsOf: journal)), .inspectUnavailable)
        XCTAssertThrowsError(try recovery.recover { url in XCTFail("Unexpected cleanup"); return url })
        XCTAssertEqual(try text(file), "new")
        XCTAssertEqual(try text(before), "new")
        XCTAssertTrue(fm.fileExists(atPath: journal.path))
    }

    func testValidEmptyOriginalIsNotMistakenForTruncation() throws {
        let file = try put("", "a", in: source)
        let edited = try put("new", "new", in: root)
        let journal = root.appendingPathComponent("write-back.json")
        let recovery = DeskRecovery(folder: source, journal: journal, targets: [:])
        _ = try recovery.prepare([.init(path: "a", before: file, after: edited)], preservePermissions: true) { _, _ in [:] }
        try put("new", "a", in: source)
        _ = try recovery.recover { url in
            let trash = root.appendingPathComponent(UUID().uuidString)
            try fm.moveItem(at: url, to: trash)
            return trash
        }
        XCTAssertEqual(try text(file), "")
        XCTAssertFalse(fm.fileExists(atPath: journal.path))
    }

    #if !os(Windows)
    func testDigestDistinguishesNamesPermissionsAndLinksWithoutReadingLinkTargets() throws {
        let journal = root.appendingPathComponent("write-back.json")
        let baseline = root.appendingPathComponent("baseline")
        let work = root.appendingPathComponent("work")
        let item = try put("same", "item", in: baseline)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: item.path)
        try put("same", "item", in: work)
        let link = baseline.appendingPathComponent("alias")
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "missing")
        let recovery = DeskRecovery(folder: source, journal: journal, targets: [.baseline: baseline])
        let record = try recovery.prepare([], preservePermissions: true) { _, _ in [.baseline: work] }
        let saved = recovery.transactionFolder(record.id).appendingPathComponent("baseline-before")
        let stored = saved.appendingPathComponent("item")
        let data = try Data(contentsOf: journal)
        XCTAssertEqual(recovery.availableAction(data), .recover)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stored.path)
        XCTAssertEqual(recovery.availableAction(data), .inspectUnavailable)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stored.path)
        let renamed = saved.appendingPathComponent("renamed")
        try fm.moveItem(at: stored, to: renamed)
        XCTAssertEqual(recovery.availableAction(data), .inspectUnavailable)
        try fm.moveItem(at: renamed, to: stored)
        XCTAssertEqual(recovery.availableAction(data), .recover)
        let alias = saved.appendingPathComponent("alias")
        try fm.removeItem(at: alias)
        try fm.createSymbolicLink(atPath: alias.path, withDestinationPath: "elsewhere")
        XCTAssertEqual(recovery.availableAction(data), .inspectUnavailable)
    }
    #endif

}
