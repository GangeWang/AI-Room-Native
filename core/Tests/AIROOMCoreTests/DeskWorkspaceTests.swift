import XCTest
@testable import AIROOMCore

final class DeskWorkspaceTests: XCTestCase {
    private var base: URL!
    private var desk: DeskWorkspace!
    private var original: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("airoom-desk-\(UUID())")
        desk = try WorkspaceRecyclePolicy.desk(in: base)
        original = base.appendingPathComponent("project")
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        try write("v1", to: original.appendingPathComponent("a.txt"))
    }
    override func tearDownWithError() throws { try? fm.removeItem(at: base) }

    private func write(_ text: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    private func read(_ url: URL) -> String? { (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } }

    func testPersonalFolderRoundCanBeUndone() throws {
        let topic = UUID()
        let home = try desk.personalFolder(.claude)
        try write("keep", to: home.appendingPathComponent("notes.md"))
        try desk.beginRound(topic: topic, agent: .claude, original: "")
        try write("changed", to: home.appendingPathComponent("notes.md"))
        try write("new", to: home.appendingPathComponent("extra.md"))
        try desk.finishRound(topic: topic, agent: .claude, original: "")
        XCTAssertTrue(desk.canUndo(topic: topic))
        try desk.undoRound(topic: topic, agent: .claude, original: "")
        XCTAssertEqual(read(home.appendingPathComponent("notes.md")), "keep")
        XCTAssertFalse(fm.fileExists(atPath: home.appendingPathComponent("extra.md").path))
        XCTAssertFalse(desk.canUndo(topic: topic))
    }

    func testUndoFromOlderPersonalTopicPreservesOtherTopicsFiles() throws {
        let older = UUID(), newer = UUID()
        let home = try desk.personalFolder(.claude)
        try desk.beginRound(topic: older, agent: .claude, original: "")
        try write("first", to: home.appendingPathComponent("first.txt"))
        try desk.finishRound(topic: older, agent: .claude, original: "")
        try desk.beginRound(topic: newer, agent: .claude, original: "")
        try write("second", to: home.appendingPathComponent("second.txt"))
        try desk.finishRound(topic: newer, agent: .claude, original: "")
        try desk.undoRound(topic: older, agent: .claude, original: "")
        XCTAssertNil(read(home.appendingPathComponent("first.txt")))
        XCTAssertEqual(read(home.appendingPathComponent("second.txt")), "second")
    }

    func testUndoFromOlderPersonalTopicRefusesWhenItsFileWasEditedAgain() throws {
        let older = UUID()
        let home = try desk.personalFolder(.claude)
        let file = home.appendingPathComponent("notes.md")
        try write("before", to: file)
        try desk.beginRound(topic: older, agent: .claude, original: "")
        try write("round output", to: file)
        try desk.finishRound(topic: older, agent: .claude, original: "")
        try write("later edits", to: file)
        XCTAssertThrowsError(try desk.undoRound(topic: older, agent: .claude, original: ""))
        XCTAssertEqual(read(file), "later edits")
    }

    func testFailedSecondApplyPreservesUndoFromFirstApply() throws {
        let topic = UUID()
        let second = original.appendingPathComponent("second.txt")
        try write("second original", to: second)
        try desk.beginRound(topic: topic, agent: .claude, original: original.path)
        let work = try desk.workingFolder(topic: topic, agent: .claude, original: original.path)
        try write("first application", to: work.appendingPathComponent("a.txt"))
        try desk.apply(topic: topic, original: original.path)
        try write("external edit", to: second)
        try write("copy edit", to: work.appendingPathComponent("second.txt"))
        XCTAssertThrowsError(try desk.apply(topic: topic, original: original.path))
        try desk.undoRound(topic: topic, agent: .claude, original: original.path)
        XCTAssertEqual(read(original.appendingPathComponent("a.txt")), "v1")
        XCTAssertEqual(read(second), "external edit")
    }

    func testRepeatedWriteBackRestoresEachOriginalVersion() throws {
        let topic = UUID()
        try desk.beginRound(topic: topic, agent: .claude, original: original.path)
        let work = try desk.workingFolder(topic: topic, agent: .claude, original: original.path)
        try write("v2", to: work.appendingPathComponent("a.txt"))
        try desk.apply(topic: topic, original: original.path)
        try write("v3", to: work.appendingPathComponent("a.txt"))
        try write("added later", to: work.appendingPathComponent("b.txt"))
        try desk.apply(topic: topic, original: original.path)
        try desk.undoRound(topic: topic, agent: .claude, original: original.path)
        XCTAssertEqual(read(original.appendingPathComponent("a.txt")), "v1")
        XCTAssertNil(read(original.appendingPathComponent("b.txt")))
    }

    func testWriteBackRollsBackEvenIfCommittingTheBaselineFails() throws {
        let id = UUID()
        let staging = desk.staging
        let work = try staging.prepare(id: id, source: original)
        try write("v2", to: work.appendingPathComponent("a.txt"))
        XCTAssertThrowsError(try staging.apply(id: id, original: original, rebaseline: true) { _ in
            throw CocoaError(.fileWriteOutOfSpace)
        })
        XCTAssertEqual(read(original.appendingPathComponent("a.txt")), "v1")
        XCTAssertEqual(try staging.changes(id: id).count, 1)
        XCTAssertEqual(try staging.apply(id: id, original: original).count, 1)
        XCTAssertEqual(read(original.appendingPathComponent("a.txt")), "v2")
    }

    func testCopyEditsStayOffOriginalUntilApplied() throws {
        let topic = UUID()
        let work = try desk.workingFolder(topic: topic, agent: .codex, original: original.path)
        XCTAssertNotEqual(work.path, original.path)
        try desk.beginRound(topic: topic, agent: .codex, original: original.path)
        try write("v2", to: work.appendingPathComponent("a.txt"))
        XCTAssertEqual(read(original.appendingPathComponent("a.txt")), "v1")
        XCTAssertEqual(try desk.changes(topic: topic).map(\.path), ["a.txt"])
        XCTAssertEqual(try desk.apply(topic: topic, original: original.path).count, 1)
        XCTAssertEqual(read(original.appendingPathComponent("a.txt")), "v2")
        XCTAssertEqual(try desk.changes(topic: topic), [], "applied state becomes the new baseline")
    }

    func testUndoAfterApplyRestoresOriginalFilesToo() throws {
        let topic = UUID()
        let work = try desk.workingFolder(topic: topic, agent: .codex, original: original.path)
        try desk.beginRound(topic: topic, agent: .codex, original: original.path)
        try write("v2", to: work.appendingPathComponent("a.txt"))
        try write("added", to: work.appendingPathComponent("b.txt"))
        try desk.apply(topic: topic, original: original.path)
        try desk.undoRound(topic: topic, agent: .codex, original: original.path)
        XCTAssertEqual(read(original.appendingPathComponent("a.txt")), "v1")
        XCTAssertFalse(fm.fileExists(atPath: original.appendingPathComponent("b.txt").path))
        XCTAssertEqual(read(work.appendingPathComponent("a.txt")), "v1")
        XCTAssertEqual(try desk.changes(topic: topic), [])
    }

    func testUndoRefusesWhenOriginalChangedAfterApply() throws {
        let topic = UUID()
        let work = try desk.workingFolder(topic: topic, agent: .codex, original: original.path)
        try desk.beginRound(topic: topic, agent: .codex, original: original.path)
        try write("v2", to: work.appendingPathComponent("a.txt"))
        try desk.apply(topic: topic, original: original.path)
        try write("edited by hand", to: original.appendingPathComponent("a.txt"))
        XCTAssertThrowsError(try desk.undoRound(topic: topic, agent: .codex, original: original.path))
        XCTAssertEqual(read(original.appendingPathComponent("a.txt")), "edited by hand")
    }

    func testDiscardDropsCopyAndLeavesOriginal() throws {
        let topic = UUID()
        let work = try desk.workingFolder(topic: topic, agent: .codex, original: original.path)
        try write("v2", to: work.appendingPathComponent("a.txt"))
        try desk.discard(topic: topic)
        XCTAssertFalse(desk.hasCopy(topic: topic))
        XCTAssertEqual(read(original.appendingPathComponent("a.txt")), "v1")
        #if os(Windows)
        let bin = WorkspaceRecycleBin(root: base)
        let saved = try XCTUnwrap(bin.contents().first)
        XCTAssertEqual(saved.original.path, desk.staging.stageDirectory(topic).path)
        XCTAssertEqual(read(saved.location.appendingPathComponent("work/a.txt")), "v2")
        try bin.restore(saved.id)
        XCTAssertEqual(read(work.appendingPathComponent("a.txt")), "v2")
        XCTAssertEqual(read(original.appendingPathComponent("a.txt")), "v1")
        #endif
    }

    func testWriteBackAddsFilesAndUndoRestoresDeletedFiles() throws {
        let volume = ProcessInfo.processInfo.environment["AIROOM_VERIFY_VOLUME"].map { URL(fileURLWithPath: $0) }
        let folder = volume?.appendingPathComponent("desk-fixture-\(UUID())") ?? original!
        if volume != nil {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            addTeardownBlock { try self.fm.removeItem(at: folder) }
        }
        try write("original", to: folder.appendingPathComponent("a.txt"))
        try write("remove me", to: folder.appendingPathComponent("remove.txt"))
        let topic = UUID()
        try desk.beginRound(topic: topic, agent: .codex, original: folder.path)
        let work = try desk.workingFolder(topic: topic, agent: .codex, original: folder.path)
        try write("modified", to: work.appendingPathComponent("a.txt"))
        try write("added", to: work.appendingPathComponent("added.txt"))
        try fm.removeItem(at: work.appendingPathComponent("remove.txt"))
        XCTAssertThrowsError(try desk.staging.apply(id: topic, original: folder, rebaseline: true) { _ in
            throw CocoaError(.fileWriteOutOfSpace)
        })
        XCTAssertEqual(read(folder.appendingPathComponent("a.txt")), "original")
        XCTAssertNil(read(folder.appendingPathComponent("added.txt")))
        XCTAssertEqual(read(folder.appendingPathComponent("remove.txt")), "remove me")
        XCTAssertEqual(try desk.apply(topic: topic, original: folder.path).count, 3)
        XCTAssertEqual(read(folder.appendingPathComponent("a.txt")), "modified")
        XCTAssertEqual(read(folder.appendingPathComponent("added.txt")), "added")
        XCTAssertNil(read(folder.appendingPathComponent("remove.txt")))
        try desk.undoRound(topic: topic, agent: .codex, original: folder.path)
        XCTAssertEqual(read(folder.appendingPathComponent("a.txt")), "original")
        XCTAssertNil(read(folder.appendingPathComponent("added.txt")))
        XCTAssertEqual(read(folder.appendingPathComponent("remove.txt")), "remove me")
    }

    func testDiscardTrashesRetainedSnapshotsForItsOwnTopicAndReportsFailures() throws {
        let trash = base.appendingPathComponent("fixture-trash")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        let desk = try DeskWorkspace(root: base.appendingPathComponent("trash-desk")) { snapshot in
            if snapshot.lastPathComponent.hasSuffix("000000000002") { throw CocoaError(.fileWriteNoPermission) }
            let destination = trash.appendingPathComponent(snapshot.lastPathComponent)
            try self.fm.moveItem(at: snapshot, to: destination)
            return destination
        }
        let topic = UUID()
        let rounds = desk.root.appendingPathComponent("rounds")
        let moved = rounds.appendingPathComponent("retained-\(topic)-00000000-0000-0000-0000-000000000001")
        let failed = rounds.appendingPathComponent("retained-\(topic)-00000000-0000-0000-0000-000000000002")
        let unrelated = rounds.appendingPathComponent("retained-\(UUID())-\(UUID())")
        for folder in [moved, failed, unrelated] { try write("preserved", to: folder.appendingPathComponent("file.txt")) }

        let result = try desk.discard(topic: topic)
        XCTAssertEqual(result.trashedSnapshots.map(\.lastPathComponent), [moved.lastPathComponent])
        XCTAssertEqual(result.remainingSnapshots.map(\.lastPathComponent), [failed.lastPathComponent])
        XCTAssertEqual(read(trash.appendingPathComponent(moved.lastPathComponent).appendingPathComponent("file.txt")), "preserved")
        XCTAssertEqual(read(failed.appendingPathComponent("file.txt")), "preserved")
        XCTAssertEqual(read(unrelated.appendingPathComponent("file.txt")), "preserved")
        XCTAssertFalse(fm.fileExists(atPath: moved.path))
    }

    func testWritingRoundsGetFileToolsOnly() {
        let args = CommandPlan.arguments(for: .claude, access: .stagedWrite)
        XCTAssertTrue(args.contains("Read,Edit,Write,Glob,Grep"))
        XCTAssertTrue(args.contains("acceptEdits"))
        XCTAssertFalse(args.joined(separator: " ").contains("Bash"))
        XCTAssertFalse(args.contains("bypassPermissions"))
        let readOnly = CommandPlan.arguments(for: .claude)
        XCTAssertEqual(readOnly[readOnly.firstIndex(of: "--tools")! + 1], "")
    }
}

extension DeskWorkspaceTests {
    func testUndoAfterApplyKeepsTheOriginalsPermissions() throws {
        let topic = UUID()
        #if os(Windows)
        // Windows has access rules instead of a mode, and they stay with the owner's
        // file. WindowsFileTreeTests checks them together with its date and attributes.
        let owned = original.appendingPathComponent("a.txt"), rules = "D:P(A;;FA;;;WD)"
        try WindowsFileFixture.setRules(rules, on: owned)
        try desk.beginRound(topic: topic, agent: .claude, original: original.path)
        try write("v2", to: desk.staging.workingDirectory(topic).appendingPathComponent("a.txt"))
        try desk.apply(topic: topic, original: original.path)
        XCTAssertEqual(try WindowsFileFixture.rules(of: owned), rules)
        try desk.undoRound(topic: topic, agent: .claude, original: original.path)
        XCTAssertEqual(try WindowsFileFixture.rules(of: owned), rules)
        XCTAssertEqual(read(owned), "v1")
        #else
        let script = original.appendingPathComponent("a.txt")
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: script.path)
        try desk.beginRound(topic: topic, agent: .claude, original: original.path)
        let work = desk.staging.workingDirectory(topic)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try write("v2", to: work.appendingPathComponent("a.txt"))
        try desk.apply(topic: topic, original: original.path)
        XCTAssertEqual(try fm.attributesOfItem(atPath: script.path)[.posixPermissions] as? Int, 0o755)
        try desk.undoRound(topic: topic, agent: .claude, original: original.path)
        XCTAssertEqual(try fm.attributesOfItem(atPath: script.path)[.posixPermissions] as? Int, 0o755)
        XCTAssertEqual(read(script), "v1")
        #endif
    }

    /// An undo must not take back a permission the owner changed in the meantime.
    func testUndoRejectsPermissionsChangedSinceWriting() throws {
        let topic = UUID()
        let file = original.appendingPathComponent("a.txt")
        try desk.beginRound(topic: topic, agent: .claude, original: original.path)
        try write("written", to: desk.staging.workingDirectory(topic).appendingPathComponent("a.txt"))
        try desk.apply(topic: topic, original: original.path)
        #if os(Windows)
        // There an undo leaves the rules alone, so it need not be refused to keep them.
        let changed = "D:P(A;;FA;;;SY)(A;;FA;;;WD)"
        try WindowsFileFixture.setRules(changed, on: file)
        try desk.undoRound(topic: topic, agent: .claude, original: original.path)
        XCTAssertEqual(read(file), "v1")
        XCTAssertEqual(try WindowsFileFixture.rules(of: file), changed)
        #else
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        XCTAssertThrowsError(try desk.undoRound(topic: topic, agent: .claude, original: original.path))
        XCTAssertEqual(read(file), "written")
        XCTAssertEqual(try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o700)
        #endif
    }

    func testInterruptedPersonalRoundCanBeUndoneWithoutRetainingAFullCopy() throws {
        let topic = UUID()
        let home = try desk.personalFolder(.claude)
        let notes = home.appendingPathComponent("notes.md")
        try write("before", to: notes)
        try desk.beginRound(topic: topic, agent: .claude, original: "")
        try write("interrupted edit", to: notes)
        let reopened = try WorkspaceRecyclePolicy.desk(in: base)
        try reopened.recoverInterruptedRound(topic: topic, agent: .claude, original: "")
        XCTAssertTrue(reopened.canUndo(topic: topic))
        try reopened.undoRound(topic: topic, agent: .claude, original: "", reviewedPaths: ["notes.md"])
        XCTAssertEqual(read(notes), "before")
        let next = UUID()
        try reopened.beginRound(topic: next, agent: .claude, original: "")
        try write("second interrupted edit", to: notes)
        let reopenedAgain = try WorkspaceRecyclePolicy.desk(in: base)
        try reopenedAgain.beginRound(topic: next, agent: .claude, original: "")
        let rounds = try fm.contentsOfDirectory(atPath: desk.root.appendingPathComponent("rounds").path)
        XCTAssertFalse(rounds.contains(where: { $0.hasPrefix("retained-") || $0.hasPrefix("keep-") }))
    }

    func testRecoveryFromPartiallyWrittenFilesUnblocksTopic() throws {
        let (topic, work, baseline, journal, transaction) = try interruptedWriteBack()
        try installFixtureFile(transaction.appendingPathComponent("after-0"), to: original.appendingPathComponent("a.txt"))
        let result = try desk.recover(topic: topic, agent: .claude, original: original.path)
        XCTAssertEqual(result.trashedSnapshots.count, 2)
        XCTAssertTrue(result.trashedSnapshots.allSatisfy { fm.fileExists(atPath: $0.path) })
        XCTAssertNil(desk.recoveryJournal(topic: topic))
        XCTAssertFalse(fm.fileExists(atPath: journal.path))
        XCTAssertEqual(read(original.appendingPathComponent("a.txt")), "v1")
        XCTAssertEqual(read(original.appendingPathComponent("b.txt")), "second before")
        XCTAssertEqual(read(baseline.appendingPathComponent("a.txt")), "v1")
        XCTAssertEqual(read(work.appendingPathComponent("a.txt")), "v2")
        try desk.beginRound(topic: topic, agent: .claude, original: original.path)
        try desk.apply(topic: topic, original: original.path)
        try desk.undoRound(topic: topic, agent: .claude, original: original.path)
        try desk.discard(topic: topic)
        XCTAssertFalse(desk.hasCopy(topic: topic))
    }

    func testRecoveryRestoresBaselineWhenSwapWasInterrupted() throws {
        let (topic, work, baseline, _, transaction) = try interruptedWriteBack()
        for (index, name) in ["a.txt", "b.txt"].enumerated() {
            try installFixtureFile(transaction.appendingPathComponent("after-\(index)"), to: original.appendingPathComponent(name))
        }
        try fm.moveItem(at: baseline, to: transaction.appendingPathComponent("baseline-displaced"))
        _ = try desk.recover(topic: topic, agent: .claude, original: original.path)
        XCTAssertEqual(read(original.appendingPathComponent("a.txt")), "v1")
        XCTAssertEqual(read(original.appendingPathComponent("b.txt")), "second before")
        XCTAssertEqual(read(baseline.appendingPathComponent("a.txt")), "v1")
        XCTAssertEqual(read(work.appendingPathComponent("a.txt")), "v2")
    }

    func testRecoveryFromInterruptedUndoRestoresPreUndoWorkspace() throws {
        try useFixtureTrash()
        let topic = UUID()
        let a = original.appendingPathComponent("a.txt")
        let b = original.appendingPathComponent("b.txt")
        try write("second before", to: b)
        try desk.beginRound(topic: topic, agent: .claude, original: original.path)
        let work = desk.staging.workingDirectory(topic), baseline = desk.staging.baselineDirectory(topic)
        try write("v2", to: work.appendingPathComponent("a.txt"))
        try write("second after", to: work.appendingPathComponent("b.txt"))
        try desk.apply(topic: topic, original: original.path)
        let round = desk.roundDirectory(topic)
        let journal = round.appendingPathComponent("undo.json")
        let beforeRound = round.appendingPathComponent("baseline")
        let recovery = DeskRecovery(folder: original, journal: journal, targets: [.baseline: baseline, .work: work])
        let edits = ["a.txt", "b.txt"].map {
            WorkspaceDirectory.Edit(path: $0, before: baseline.appendingPathComponent($0), after: beforeRound.appendingPathComponent($0))
        }
        let record = try recovery.prepare(edits, preservePermissions: false) { _, _ in [.baseline: beforeRound, .work: beforeRound] }
        let transaction = recovery.transactionFolder(record.id)
        try installFixtureFile(transaction.appendingPathComponent("after-0"), to: a)
        try fm.moveItem(at: work, to: transaction.appendingPathComponent("work-displaced"))
        try fm.copyItem(at: beforeRound, to: work)

        _ = try desk.recover(topic: topic, agent: .claude, original: original.path)
        XCTAssertEqual(read(a), "v2")
        XCTAssertEqual(read(b), "second after")
        XCTAssertEqual(read(baseline.appendingPathComponent("a.txt")), "v2")
        XCTAssertEqual(read(work.appendingPathComponent("a.txt")), "v2")
        XCTAssertTrue(desk.canUndo(topic: topic))
        try desk.undoRound(topic: topic, agent: .claude, original: original.path)
        XCTAssertEqual(read(a), "v1")
        XCTAssertEqual(read(b), "second before")
    }

    func testRecoveryRefusesExternalChangeBeforeTouchingAnyOtherFile() throws {
        let (topic, _, _, journal, transaction) = try interruptedWriteBack()
        let a = original.appendingPathComponent("a.txt")
        let b = original.appendingPathComponent("b.txt")
        try installFixtureFile(transaction.appendingPathComponent("after-0"), to: a)
        try write("external edit", to: b)
        XCTAssertThrowsError(try desk.recover(topic: topic, agent: .claude, original: original.path)) {
            guard case WorkspaceError.conflict(let conflicts) = $0 else { return XCTFail("\($0)") }
            XCTAssertEqual(conflicts, ["b.txt"])
        }
        XCTAssertEqual(read(a), "v2")
        XCTAssertEqual(read(b), "external edit")
        XCTAssertTrue(fm.fileExists(atPath: journal.path))
    }

    private func interruptedWriteBack() throws -> (UUID, URL, URL, URL, URL) {
        try useFixtureTrash()
        let topic = UUID()
        try write("second before", to: original.appendingPathComponent("b.txt"))
        try desk.beginRound(topic: topic, agent: .claude, original: original.path)
        let work = desk.staging.workingDirectory(topic), baseline = desk.staging.baselineDirectory(topic)
        try write("v2", to: work.appendingPathComponent("a.txt"))
        try write("second after", to: work.appendingPathComponent("b.txt"))
        let journal = desk.staging.stageDirectory(topic).appendingPathComponent("write-back.json")
        let recovery = DeskRecovery(folder: original, journal: journal, targets: [.baseline: baseline])
        let edits = ["a.txt", "b.txt"].map {
            WorkspaceDirectory.Edit(path: $0, before: baseline.appendingPathComponent($0), after: work.appendingPathComponent($0))
        }
        let record = try recovery.prepare(edits, preservePermissions: true) { _, _ in [.baseline: work] }
        return (topic, work, baseline, journal, recovery.transactionFolder(record.id))
    }

    private func useFixtureTrash() throws {
        let trash = base.appendingPathComponent("fixture-trash")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        let manager = fm
        desk = try DeskWorkspace(root: desk.root) { item in
            var destination = trash.appendingPathComponent(item.lastPathComponent)
            if manager.fileExists(atPath: destination.path) {
                let bin = trash.appendingPathComponent(UUID().uuidString)
                try manager.createDirectory(at: bin, withIntermediateDirectories: false)
                destination = bin.appendingPathComponent(item.lastPathComponent)
            }
            try manager.moveItem(at: item, to: destination)
            return destination
        }
    }

    private func installFixtureFile(_ source: URL, to destination: URL) throws {
        try fm.removeItem(at: destination)
        try fm.copyItem(at: source, to: destination)
    }
}

extension DeskWorkspaceTests {
    func testInterruptedUndoCannotDeleteAnUnreviewedPersonalFile() throws {
        let topic = UUID()
        let home = try desk.personalFolder(.claude)
        let notes = home.appendingPathComponent("notes.md")
        let external = home.appendingPathComponent("created-while-closed.md")
        try write("before", to: notes)
        try desk.beginRound(topic: topic, agent: .claude, original: "")
        try write("interrupted edit", to: notes)
        try write("keep my separate file", to: external)
        let reopened = try WorkspaceRecyclePolicy.desk(in: base)
        try reopened.recoverInterruptedRound(topic: topic, agent: .claude, original: "")
        XCTAssertThrowsError(try reopened.undoRound(topic: topic, agent: .claude, original: ""))
        XCTAssertEqual(read(external), "keep my separate file")
        XCTAssertEqual(read(notes), "interrupted edit")
        XCTAssertEqual(try reopened.interruptedUndoChanges(topic: topic)?.map(\.path), ["created-while-closed.md", "notes.md"])
        try reopened.undoRound(topic: topic, agent: .claude, original: "", reviewedPaths: ["notes.md"])
        XCTAssertEqual(read(external), "keep my separate file")
        XCTAssertEqual(read(notes), "before")
    }
}

extension DeskWorkspaceTests {
    func testRecoveryNoticeForOlderUndoPointsToFinderAndKeepsTheRecord() throws {
        let topic = UUID()
        try desk.beginRound(topic: topic, agent: .claude, original: original.path)
        let journal = desk.roundDirectory(topic).appendingPathComponent("undo.json")
        let record = try JSONSerialization.data(withJSONObject: ["destination": original.path, "edits": []])
        try record.write(to: journal)

        let notice = try XCTUnwrap(desk.recoveryNotice(topic: topic, agent: .claude, original: original.path))
        XCTAssertEqual(notice.action, .inspectLegacyUndo)
        XCTAssertEqual(notice.journal.path, journal.path)
        XCTAssertThrowsError(try desk.recover(topic: topic, agent: .claude, original: original.path))
        XCTAssertEqual(try Data(contentsOf: journal), record)
    }

    func testOlderWriteBackWithIntactBaselineCanRecover() throws {
        try useFixtureTrash()
        let (topic, _) = try createLegacyWriteBack(swappedBaseline: false)
        XCTAssertEqual(desk.recoveryNotice(topic: topic, agent: .claude, original: original.path)?.action, .recover)
        let result = try desk.recover(topic: topic, agent: .claude, original: original.path)
        XCTAssertTrue(result.remainingSnapshots.isEmpty)
        XCTAssertNil(desk.recoveryNotice(topic: topic, agent: .claude, original: original.path))
        XCTAssertEqual(read(original.appendingPathComponent("a.txt")), "v1")
    }

    func testRecoveryNoticeForOlderWriteBackWithSwappedBaselinePointsToFinder() throws {
        let (topic, journal) = try createLegacyWriteBack(swappedBaseline: true)
        let notice = try XCTUnwrap(desk.recoveryNotice(topic: topic, agent: .claude, original: original.path))
        XCTAssertEqual(notice.action, .inspectLegacyWriteBack)
        XCTAssertEqual(notice.journal.path, journal.path)
        XCTAssertThrowsError(try desk.recover(topic: topic, agent: .claude, original: original.path))
        XCTAssertEqual(read(original.appendingPathComponent("a.txt")), "v2")
        XCTAssertTrue(fm.fileExists(atPath: journal.path))
    }

    private func createLegacyWriteBack(swappedBaseline: Bool) throws -> (UUID, URL) {
        let topic = UUID()
        try desk.beginRound(topic: topic, agent: .claude, original: original.path)
        let stage = desk.staging.stageDirectory(topic)
        let before = stage.appendingPathComponent("baseline-previous/a.txt")
        let after = stage.appendingPathComponent("baseline-next/a.txt")
        try write("v1", to: before)
        try write("v2", to: after)
        try write("v2", to: original.appendingPathComponent("a.txt"))
        if swappedBaseline { try write("v2", to: desk.staging.baselineDirectory(topic).appendingPathComponent("a.txt")) }

        let journal = stage.appendingPathComponent("write-back.json")
        let entries = [["path": "a.txt", "before": before.path, "after": after.path]]
        try JSONSerialization.data(withJSONObject: ["destination": original.path, "edits": entries]).write(to: journal)
        return (topic, journal)
    }

    func testWorkspaceModeChecksAreLimitedToKnownMacFileSystems() {
        XCTAssertTrue(WorkspaceDirectory.canComparePOSIXPermissions(on: "apfs"))
        XCTAssertTrue(WorkspaceDirectory.canComparePOSIXPermissions(on: "hfs"))
        for kind in ["exfat", "msdos", "smbfs", "ntfs", ""] {
            XCTAssertFalse(WorkspaceDirectory.canComparePOSIXPermissions(on: kind))
        }
    }

    func testFileComparisonChecksBytesEvenAtTheSameSizeAndModificationTime() throws {
        let first = original.appendingPathComponent("a.txt")
        let second = original.appendingPathComponent("b.txt")
        try write("v2", to: second)
        let date = Date(timeIntervalSince1970: 100)
        for file in [first, second] { try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path) }
        XCTAssertFalse(try WorkspaceDirectory.equal(first, second))
        try write("v1 is longer", to: second)
        XCTAssertFalse(try WorkspaceDirectory.equal(first, second))
        try write("v1", to: second)
        XCTAssertTrue(try WorkspaceDirectory.equal(first, second))
    }
}

extension DeskWorkspaceTests {
    func testManualLegacyRecoveryArchivesJournalAndSnapshotsAndAllowsAnotherRound() throws {
        try useFixtureTrash()
        let (topic, journal) = try createLegacyWriteBack(swappedBaseline: true)
        let work = desk.staging.workingDirectory(topic).appendingPathComponent("a.txt")
        try write("unapplied work", to: work)
        let notice = try XCTUnwrap(desk.recoveryNotice(topic: topic, agent: .claude, original: original.path))

        let report = try desk.finishManualRecovery(topic: topic, agent: .claude, original: original.path, notice: notice)

        XCTAssertEqual(report.trashedSnapshots.map(\.lastPathComponent), ["baseline-previous", "baseline-next", "write-back.json"])
        XCTAssertTrue(report.trashedSnapshots.allSatisfy { fm.fileExists(atPath: $0.path) })
        XCTAssertTrue(report.remainingSnapshots.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: journal.path))
        XCTAssertNil(desk.recoveryNotice(topic: topic, agent: .claude, original: original.path))
        XCTAssertEqual(read(original.appendingPathComponent("a.txt")), "v2")
        try desk.beginRound(topic: topic, agent: .claude, original: original.path)
        XCTAssertEqual(read(work), "unapplied work")
    }

    func testManualRecoveryKeepsJournalWhenTrashFailsAndCanResume() throws {
        let trash = base.appendingPathComponent("fixture-trash")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        let manager = fm
        var failJournal = true
        desk = try DeskWorkspace(root: desk.root) { item in
            if failJournal, item.lastPathComponent == "write-back.json" { throw CocoaError(.fileWriteNoPermission) }
            let destination = trash.appendingPathComponent(item.lastPathComponent)
            try manager.moveItem(at: item, to: destination)
            return destination
        }
        let (topic, journal) = try createLegacyWriteBack(swappedBaseline: true)
        let notice = try XCTUnwrap(desk.recoveryNotice(topic: topic, agent: .claude, original: original.path))

        let failed = try desk.finishManualRecovery(topic: topic, agent: .claude, original: original.path, notice: notice)

        XCTAssertEqual(failed.remainingSnapshots.map(\.path), [journal.path])
        XCTAssertTrue(fm.fileExists(atPath: journal.path))
        XCTAssertThrowsError(try desk.beginRound(topic: topic, agent: .claude, original: original.path))

        failJournal = false
        let retried = try desk.finishManualRecovery(topic: topic, agent: .claude, original: original.path, notice: notice)
        XCTAssertTrue(retried.remainingSnapshots.isEmpty)
        XCTAssertEqual(retried.trashedSnapshots.map(\.lastPathComponent), ["write-back.json"])
        try desk.beginRound(topic: topic, agent: .claude, original: original.path)
    }

    func testManualRecoveryArchivesIncompleteCopyWithMissingTransaction() throws {
        let (topic, _, baseline, _, transaction) = try interruptedWriteBack()
        let stage = desk.staging.stageDirectory(topic)
        let round = desk.roundDirectory(topic)
        try fm.removeItem(at: transaction)
        try fm.removeItem(at: baseline)
        let notice = try XCTUnwrap(desk.recoveryNotice(topic: topic, agent: .claude, original: original.path))
        XCTAssertEqual(notice.action, .inspectUnavailable)
        XCTAssertThrowsError(try desk.workingFolder(topic: topic, agent: .claude, original: original.path))

        let report = try desk.finishManualRecovery(topic: topic, agent: .claude, original: original.path, notice: notice)

        let archivedCopy = try XCTUnwrap(report.trashedSnapshots.first)
        XCTAssertEqual(archivedCopy.lastPathComponent, stage.lastPathComponent)
        XCTAssertTrue(fm.fileExists(atPath: archivedCopy.appendingPathComponent("write-back.json").path))
        XCTAssertEqual(read(archivedCopy.appendingPathComponent("work/a.txt")), "v2")
        XCTAssertFalse(desk.hasCopy(topic: topic))
        XCTAssertFalse(desk.canUndo(topic: topic))
        XCTAssertThrowsError(try desk.undoRound(topic: topic, agent: .claude, original: original.path)) {
            guard case WorkspaceError.invalidPhase = $0 else { return XCTFail("Unexpected undo error: \($0)") }
        }
        XCTAssertNil(desk.recoveryJournal(topic: topic))
        XCTAssertEqual(read(original.appendingPathComponent("a.txt")), "v1")
        try write("previous round contents", to: round.appendingPathComponent("work/a.txt"))
        try desk.beginRound(topic: topic, agent: .claude, original: original.path)
        XCTAssertTrue(desk.canUndo(topic: topic))
        XCTAssertEqual(read(desk.staging.workingDirectory(topic).appendingPathComponent("a.txt")), "v1")
        let retained = try retainedSnapshot(topic: topic, round: round)
        XCTAssertEqual(read(retained.appendingPathComponent("work/a.txt")), "previous round contents")
    }

    private func retainedSnapshot(topic: UUID, round: URL) throws -> URL {
        let folders = try fm.contentsOfDirectory(at: round.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        let previous = folders.filter {
            let name = $0.lastPathComponent
            #if os(Windows)
            if name.hasPrefix("keep-\(round.lastPathComponent)-") { return WorkspaceRecyclePolicy.retained(name) }
            #endif
            return name.hasPrefix("retained-\(topic)-")
        }
        XCTAssertEqual(previous.count, 1)
        return try XCTUnwrap(previous.first)
    }

    #if os(Windows)
    func testRebuildingAnEmptyOrInterruptedStageNeverReactivatesOrOverwritesTheEarlierUndo() throws {
        for interrupted in [false, true] {
            let topic = UUID()
            try desk.beginRound(topic: topic, agent: .claude, original: original.path)
            let round = desk.roundDirectory(topic)
            try write("old snapshot", to: round.appendingPathComponent("work/a.txt"))
            let stage = desk.staging.stageDirectory(topic)
            if interrupted {
                try write("", to: stage.appendingPathComponent("preparing"))
            } else {
                try fm.removeItem(at: desk.staging.workingDirectory(topic))
                try fm.removeItem(at: desk.staging.baselineDirectory(topic))
            }
            XCTAssertFalse(desk.canUndo(topic: topic))
            let reopened = try WorkspaceRecyclePolicy.desk(in: base)
            let work = try reopened.workingFolder(topic: topic, agent: .claude, original: original.path)
            XCTAssertEqual(read(work.appendingPathComponent("a.txt")), "v1")
            XCTAssertFalse(reopened.canUndo(topic: topic))
            try reopened.beginRound(topic: topic, agent: .claude, original: original.path)
            XCTAssertTrue(reopened.canUndo(topic: topic))
            let retained = try retainedSnapshot(topic: topic, round: round)
            XCTAssertEqual(read(retained.appendingPathComponent("work/a.txt")), "old snapshot")
            XCTAssertEqual(read(round.appendingPathComponent("work/a.txt")), "v1")
            XCTAssertEqual(read(original.appendingPathComponent("a.txt")), "v1")
        }
    }
    #endif

    func testManualRecoveryRejectsEditedJournalWithSameAction() throws {
        try useFixtureTrash()
        let (topic, journal) = try createLegacyWriteBack(swappedBaseline: true)
        let notice = try XCTUnwrap(desk.recoveryNotice(topic: topic, agent: .claude, original: original.path))
        let replacement = try JSONSerialization.data(withJSONObject: ["destination": original.path, "edits": []])
        try replacement.write(to: journal)
        XCTAssertEqual(desk.recoveryNotice(topic: topic, agent: .claude, original: original.path)?.action, notice.action)
        XCTAssertThrowsError(try desk.finishManualRecovery(topic: topic, agent: .claude, original: original.path, notice: notice))
        XCTAssertEqual(try Data(contentsOf: journal), replacement)
        let refreshed = try XCTUnwrap(desk.recoveryNotice(topic: topic, agent: .claude, original: original.path))
        let report = try desk.finishManualRecovery(topic: topic, agent: .claude, original: original.path, notice: refreshed)
        XCTAssertTrue(report.remainingSnapshots.isEmpty)
        XCTAssertNil(desk.recoveryJournal(topic: topic))
    }

    func testManualRecoveryStopsIfJournalIsReplacedDuringTrash() throws {
        let (topic, journal) = try createLegacyWriteBack(swappedBaseline: true)
        let originalBytes = try Data(contentsOf: journal)
        let trash = base.appendingPathComponent("fixture-trash")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        let manager = fm
        desk = try DeskWorkspace(root: desk.root) { path in
            let archived = trash.appendingPathComponent(path.lastPathComponent)
            try manager.moveItem(at: path, to: archived)
            if path.lastPathComponent == "baseline-previous" { try originalBytes.write(to: journal, options: .atomic) }
            return archived
        }
        let notice = try XCTUnwrap(desk.recoveryNotice(topic: topic, agent: .claude, original: original.path))
        let result = try desk.finishManualRecovery(topic: topic, agent: .claude, original: original.path, notice: notice)

        XCTAssertEqual(result.trashedSnapshots.map(\.lastPathComponent), ["baseline-previous"])
        XCTAssertEqual(result.remainingSnapshots.map(\.lastPathComponent), ["baseline-next", "write-back.json"])
        XCTAssertEqual(try Data(contentsOf: journal), originalBytes)
        XCTAssertNotEqual(desk.recoveryNotice(topic: topic, agent: .claude, original: original.path), notice)
    }

    func testManualRecoveryRefusesWhenTheRecordCanNowBeRecovered() throws {
        let (topic, journal) = try createLegacyWriteBack(swappedBaseline: true)
        let notice = try XCTUnwrap(desk.recoveryNotice(topic: topic, agent: .claude, original: original.path))
        try write("v1", to: desk.staging.baselineDirectory(topic).appendingPathComponent("a.txt"))
        XCTAssertEqual(desk.recoveryNotice(topic: topic, agent: .claude, original: original.path)?.action, .recover)

        XCTAssertThrowsError(try desk.finishManualRecovery(topic: topic, agent: .claude, original: original.path, notice: notice))
        XCTAssertTrue(fm.fileExists(atPath: journal.path))
    }

    func testManualRecoveryLeavesUnrelatedTransactionAndArchivesMatchingOne() throws {
        let (topic, _, _, journal, transaction) = try interruptedWriteBack()
        let unrelated = journal.deletingLastPathComponent().appendingPathComponent("transaction-\(UUID().uuidString)")
        try write("keep", to: unrelated.appendingPathComponent("receipt"))
        let unavailable = base.appendingPathComponent("offline-project").path
        let notice = try XCTUnwrap(desk.recoveryNotice(topic: topic, agent: .claude, original: unavailable))
        XCTAssertEqual(notice.action, .inspectUnavailable)

        let report = try desk.finishManualRecovery(topic: topic, agent: .claude, original: unavailable, notice: notice)

        XCTAssertEqual(report.trashedSnapshots.map(\.lastPathComponent), [transaction.lastPathComponent, "write-back.json"])
        XCTAssertEqual(read(unrelated.appendingPathComponent("receipt")), "keep")
        XCTAssertTrue(desk.hasCopy(topic: topic))
        XCTAssertEqual(read(original.appendingPathComponent("a.txt")), "v1")
    }

    #if os(Windows)
    /// A project on a drive that was unplugged must not keep its topic locked.
    func testManualRecoveryFinishesWhileTheProjectsDriveIsGone() throws {
        let (topic, _, _, _, transaction) = try interruptedWriteBack()
        let letter = try XCTUnwrap("QRSTUVWXYZ".first { !fm.fileExists(atPath: "\($0):/") })
        let unavailable = "\(letter):/offline-project"
        let notice = try XCTUnwrap(desk.recoveryNotice(topic: topic, agent: .claude, original: unavailable))
        let report = try desk.finishManualRecovery(topic: topic, agent: .claude, original: unavailable, notice: notice)
        XCTAssertEqual(report.trashedSnapshots.first?.lastPathComponent, transaction.lastPathComponent)
        XCTAssertThrowsError(try desk.staging.prepare(id: UUID(), source: URL(fileURLWithPath: unavailable, isDirectory: true))) {
            guard case .missing? = $0 as? WorkspaceError else { return XCTFail("The owner must read that the folder is missing: \($0)") }
        }
    }

    /// The recovery folders are thrown away, so the project must not be one of them under another name.
    func testManualRecoveryRefusesAProjectThatIsItsOwnRecoveryFolder() throws {
        let (topic, _, _, journal, _) = try interruptedWriteBack()
        let alias = base.appendingPathComponent("alias")
        try WindowsFileFixture.junction(at: alias, to: journal.deletingLastPathComponent())
        for project in [alias.path, journal.deletingLastPathComponent().path.uppercased()] {
            guard let notice = desk.recoveryNotice(topic: topic, agent: .claude, original: project) else { return XCTFail(project) }
            XCTAssertThrowsError(try desk.finishManualRecovery(topic: topic, agent: .claude, original: project, notice: notice), project)
            XCTAssertTrue(fm.fileExists(atPath: journal.path))
        }
    }
    #endif
}
