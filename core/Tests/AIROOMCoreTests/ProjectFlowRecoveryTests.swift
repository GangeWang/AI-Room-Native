import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

/// What is on the disk does not match what was saved, or a round ends for a reason of its own: nothing of the owner's may
/// be lost, no work may be done twice, and the project has to be able to go on.
@MainActor
final class ProjectFlowRecoveryTests: ProjectFlowBenchCase {
    private var fm: FileManager { .default }
    private func read(_ file: URL) -> String? { try? String(contentsOf: file, encoding: .utf8) }

    // MARK: Copies that are not whole

    /// Leaves the round's copy as it is when the app is closed while the copy is made: `kept/keep.txt` is only in the baseline.
    private func cutOff(_ copy: URL, marked: Bool) throws {
        try fm.removeItem(at: copy.appendingPathComponent("work/kept/keep.txt"))
        try fm.removeItem(at: copy.appendingPathComponent("work/sample.txt"))
        try fm.removeItem(at: copy.appendingPathComponent("baseline/sample.txt"))
        if marked { try Data().write(to: copy.appendingPathComponent("preparing")) }
    }

    /// Up to 0.7.0 nothing marked such a copy. Either way a file that was never copied is not one a member deleted.
    func testACopyThatWasCutOffIsMadeAgain() async throws {
        for marked in [true, false] {
            try await setUp()
            let bench = try await atAcceptance()
            let copy = try roundCopy(bench)
            bench.state.archive.projectFlows[0].step = .executing
            bench.state.archive.projectFlows[0].plan?.rounds[0].status = .executing
            bench.state.archive.projectFlows[0].plan?.tasks[0].status = .pending
            try fm.removeItem(at: copy.appendingPathComponent("merged"))
            try cutOff(copy, marked: marked)
            XCTAssertTrue(bench.flow.canContinue)

            bench.flows.resume(bench.id)
            try await waitUntil { !running && bench.flow.step == .acceptance }

            XCTAssertEqual(try bench.flows.roundChanges(bench.id), [FileChange(path: "sample.txt", kind: .modified)])
            try await acceptAll(bench)
            XCTAssertEqual(bench.text("kept/keep.txt"), "Kept")
            XCTAssertEqual(bench.text("sample.txt"), "Changed")
        }
    }

    func testACutOffCopyIsNeitherComparedNorWrittenBack() throws {
        let source = try makeSource(), id = UUID()
        try write("Kept", to: source.appendingPathComponent("kept/keep.txt"))
        let staging = try WorkspaceStaging(storage: root.appendingPathComponent("copies", isDirectory: true))
        _ = try staging.prepare(id: id, source: source)
        XCTAssertTrue(staging.isComplete(id))
        try cutOff(staging.stageDirectory(id), marked: true)

        XCTAssertFalse(staging.isComplete(id))
        XCTAssertThrowsError(try staging.changes(id: id))
        XCTAssertThrowsError(try staging.apply(id: id, original: source))
        XCTAssertThrowsError(try staging.writeBack(id: id, original: source))
        XCTAssertEqual(read(source.appendingPathComponent("kept/keep.txt")), "Kept")
        _ = try staging.prepare(id: id, source: source)
        XCTAssertTrue(staging.isComplete(id))
        XCTAssertEqual(try staging.changes(id: id), [])
        XCTAssertThrowsError(try staging.prepare(id: id, source: source), "A whole copy is not replaced.")

        // The app can also stop before the first folder is there.
        try staging.discard(id: id)
        try fm.createDirectory(at: staging.stageDirectory(id), withIntermediateDirectories: true)
        _ = try staging.prepare(id: id, source: source)
        XCTAssertTrue(staging.isComplete(id))
    }

    /// A desk topic uses the same copies: applying a cut-off one would delete the owner's files.
    func testADeskTopicDoesNotUseACutOffCopy() throws {
        let source = try makeSource(), topic = UUID()
        try write("Kept", to: source.appendingPathComponent("kept/keep.txt"))
        let desk = try DeskWorkspace(root: root.appendingPathComponent("desk", isDirectory: true), trashSnapshot: { $0 })
        _ = try desk.workingFolder(topic: topic, agent: .codex, original: source.path)
        try cutOff(desk.staging.stageDirectory(topic), marked: true)

        XCTAssertFalse(desk.hasCompleteCopy(topic: topic))
        XCTAssertThrowsError(try desk.changes(topic: topic))
        XCTAssertThrowsError(try desk.apply(topic: topic, original: source.path))
        XCTAssertEqual(read(source.appendingPathComponent("kept/keep.txt")), "Kept")
        let work = try desk.workingFolder(topic: topic, agent: .codex, original: source.path)
        XCTAssertEqual(read(work.appendingPathComponent("kept/keep.txt")), "Kept")
        XCTAssertEqual(try desk.changes(topic: topic), [])
    }

    /// A copy that fails half-way leaves nothing under its name, also when what is there cannot be removed.
    func testACopyThatFailsLeavesNothingToUse() throws {
        let source = try makeSource(), files = CopyFailure(), id = UUID()
        try write("Kept", to: source.appendingPathComponent("kept/keep.txt"))
        let staging = try WorkspaceStaging(storage: root.appendingPathComponent("copies", isDirectory: true), copies: WorkspaceCopies(manager: files))
        for removalFails in [false, true] {
            files.copiesLeft = 1
            files.removalFails = removalFails
            #if os(Windows)
            // The native Windows copier does not use FileManager.copyItem. Take the second source
            // away after the first one arrived. Also exercise a failed cleanup after the rename.
            let second = source.appendingPathComponent("sample.txt")
            XCTAssertThrowsError(try staging.prepare(id: id, source: source) {
                if self.exists(staging.workingDirectory(id).appendingPathComponent("kept/keep.txt")) {
                    try self.fm.removeItem(at: second)
                }
            })
            XCTAssertFalse(exists(second))
            files.release?()
            files.release = nil
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: staging.storage.appendingPathComponent("discarded").path).count,
                           removalFails ? 1 : 0)
            try write("Original fixture", to: second)
            #else
            XCTAssertThrowsError(try staging.prepare(id: id, source: source))
            #endif
            XCTAssertFalse(exists(staging.stageDirectory(id)))
        }
        files.copiesLeft = .max
        files.removalFails = false
        _ = try staging.prepare(id: id, source: source)
        XCTAssertTrue(staging.isComplete(id))
        XCTAssertEqual(try staging.changes(id: id), [])
    }

    /// The owner accepts what the report lists. A file missing from a copy that an older version removed half-way is not on it.
    func testOnlyReportedChangesAreWritten() async throws {
        let bench = try await atAcceptance(), copy = try roundCopy(bench)
        try fm.removeItem(at: copy.appendingPathComponent("work/kept"))

        bench.flows.acceptRound(bench.id)

        guard case .applyFailed(WorkspaceError.unreported(let files))? = said.last else { return XCTFail("Expected a refusal, got \(reports)") }
        XCTAssertEqual(files, ["kept/keep.txt"])
        XCTAssertEqual(bench.text("sample.txt"), "Original fixture")
        XCTAssertEqual(bench.flow.activeRound?.status, .awaitingAcceptance)

        XCTAssertTrue(bench.flows.returnRound(bench.id, opinion: "Go over it"))
        try await waitUntil { !running && bench.flow.step == .acceptance }
        try await acceptAll(bench)
        XCTAssertEqual(bench.text("sample.txt"), "Changed")
        XCTAssertEqual(bench.text("kept/keep.txt"), "Kept")
    }

    func testAReturnedRoundKeepsAReportedDeletion() async throws {
        let edits = Counter()
        let bench = try await atAcceptance {
            if edits.next() == 1 { try FileManager.default.removeItem(at: $0.appendingPathComponent("kept/keep.txt")) }
        }
        XCTAssertTrue(bench.flows.returnRound(bench.id, opinion: "Again"))
        try await waitUntil { !running && bench.flow.step == .acceptance }
        XCTAssertEqual(edits.count, 2)
        XCTAssertEqual(try bench.flows.roundChanges(bench.id), [FileChange(path: "kept/keep.txt", kind: .deleted)])
        try await acceptAll(bench)
        XCTAssertNil(bench.text("kept/keep.txt"))
    }

    // MARK: Written, but not saved as accepted

    /// The round is in the project folder. What the owner does to those files afterwards is no reason to refuse it.
    func testEditsAfterAnUnsavedAcceptanceDoNotStopIt() async throws {
        let bench = try await atAcceptance {
            try Data("Changed".utf8).write(to: $0.appendingPathComponent("sample.txt"))
            try Data("New".utf8).write(to: $0.appendingPathComponent("new.txt"))
        }
        let flows = try await acceptedWithoutSaving(bench), listed = bench.flow.activeRound?.changes.map(\.path)
        try write("By the owner", to: bench.source.appendingPathComponent("sample.txt"))
        XCTAssertEqual(try flows.roundChanges(bench.id).map(\.path), listed, "The round still shows what it changed.")

        try await acceptAll(bench, flows)

        XCTAssertTrue(said.isEmpty, "\(reports)")
        XCTAssertEqual(bench.text("sample.txt"), "By the owner")
        XCTAssertEqual(bench.text("new.txt"), "New")
    }

    /// 0.7.0 could write a round, fail to remove its copy and call it refused. That copy still compares with the old files.
    func testARoundWrittenByAnOlderVersionCanBeReturned() async throws {
        let bench = try await atAcceptance(edit: appending(Counter()))
        try write("Original fixture|1", to: bench.source.appendingPathComponent("sample.txt"))

        XCTAssertTrue(bench.flows.returnRound(bench.id, opinion: "Again"))
        try await waitUntil { !running && bench.flow.step == .acceptance }

        try await acceptAll(bench)
        XCTAssertTrue(said.isEmpty, "\(reports)")
        XCTAssertEqual(bench.text("sample.txt"), "Original fixture|1|2")
    }

    /// Older projects use the same write-back.
    func testAnOlderProjectWrittenWithoutSavingCanBeAccepted() throws {
        let source = try makeSource(), record = ProjectRecord(title: "Older", originalFolder: source.path, task: "Edit", phase: .reviewing)
        let state = try FailingState(root: root.appendingPathComponent("state", isDirectory: true))
        state.archive.projects = [record]
        let staging = try WorkspaceStaging(storage: try XCTUnwrap(state.persistence).root.appendingPathComponent("projects", isDirectory: true))
        try write("Changed", to: try staging.prepare(id: record.id, source: source).appendingPathComponent("sample.txt"))
        var failures: [LegacyProjectReport] = []
        let engine = LegacyProjectEngine(state: state, services: LegacyProjectServices(runner: ScriptedRunner(), activity: activity, report: { failures.append($0) }))
        engine.acceptProject(id: record.id)
        XCTAssertEqual(state.archive.projects[0].phase, .accepted)
        state.archive.projects = [record]

        engine.acceptProject(id: record.id)

        XCTAssertEqual(state.archive.projects[0].phase, .accepted)
        XCTAssertTrue(failures.isEmpty, "\(failures)")
        // A file that is neither version is still a conflict.
        state.archive.projects = [record]
        try write("Changed again", to: staging.workingDirectory(record.id).appendingPathComponent("sample.txt"))
        try write("By the owner", to: source.appendingPathComponent("sample.txt"))
        engine.acceptProject(id: record.id)
        guard case .applyFailed(WorkspaceError.conflict)? = failures.last else { return XCTFail("Expected a conflict, got \(failures)") }
        XCTAssertEqual(read(source.appendingPathComponent("sample.txt")), "By the owner")
    }

    /// The project says the round is not accepted, so the owner takes the files back and accepts it properly. A refused
    /// acceptance leaves no trace either.
    func testFilesPutBackAfterAnUnsavedAcceptanceAreWrittenAgain() async throws {
        let bench = try await atAcceptance {
            try Data("Changed".utf8).write(to: $0.appendingPathComponent("sample.txt"))
            try Data("New".utf8).write(to: $0.appendingPathComponent("new.txt"))
        }
        let flows = try await acceptedWithoutSaving(bench)
        try write("Original fixture", to: bench.source.appendingPathComponent("sample.txt"))
        try fm.removeItem(at: bench.source.appendingPathComponent("new.txt"))

        try await acceptAll(bench, flows)

        XCTAssertEqual(bench.text("sample.txt"), "Changed")
        XCTAssertEqual(bench.text("new.txt"), "New")
    }

    func testARefusedAcceptanceLeavesTheRoundWhole() async throws {
        let bench = try await atAcceptance {
            try Data("Changed".utf8).write(to: $0.appendingPathComponent("sample.txt"))
            try Data("New".utf8).write(to: $0.appendingPathComponent("new.txt"))
        }
        try write("New", to: bench.source.appendingPathComponent("new.txt"))
        try write("By the owner", to: bench.source.appendingPathComponent("sample.txt"))
        bench.flows.acceptRound(bench.id)
        guard case .applyFailed(WorkspaceError.conflict)? = said.last else { return XCTFail("Expected a conflict, got \(reports)") }
        // The owner puts the folder back to what the round started from.
        try fm.removeItem(at: bench.source.appendingPathComponent("new.txt"))
        try write("Original fixture", to: bench.source.appendingPathComponent("sample.txt"))

        try await acceptAll(bench)

        XCTAssertEqual(bench.text("sample.txt"), "Changed")
        XCTAssertEqual(bench.text("new.txt"), "New")
    }

    /// Every file the card lists can be opened, whether it is written or not.
    func testEveryListedFileCanBeCompared() async throws {
        let bench = try await atAcceptance()
        let flows = try await acceptedWithoutSaving(bench)
        let listed = try flows.roundChanges(bench.id)
        XCTAssertEqual(listed.map(\.path), ["sample.txt"])
        for change in listed { XCTAssertNotNil(flows.preview(bench.id, path: change.path), change.path) }
    }

    /// A revision the owner's own edit does not touch goes in beside that edit.
    func testARevisionLeavesAnEditOfAnotherFileAlone() async throws {
        let edits = Counter()
        let bench = try await atAcceptance { folder in
            try Data("Version \(edits.next())".utf8).write(to: folder.appendingPathComponent("sample.txt"))
            try Data("New".utf8).write(to: folder.appendingPathComponent("new.txt"))
        }
        let flows = try await acceptedWithoutSaving(bench)
        try write("By the owner", to: bench.source.appendingPathComponent("new.txt"))
        XCTAssertTrue(flows.returnRound(bench.id, opinion: "Again"))
        try await waitUntil { !running && bench.flow.step == .acceptance }
        try await acceptAll(bench, flows)
        XCTAssertTrue(said.isEmpty, "\(said)")
        XCTAssertEqual(bench.text("sample.txt"), "Version 2")
        XCTAssertEqual(bench.text("new.txt"), "By the owner")
    }

    /// Files that were edited, added and deleted, written once and then revised.
    func testAnEarlierVersionIsReplacedLikeTheOriginal() throws {
        let source = try makeSource(), id = UUID()
        for name in ["gone.txt", "back.txt"] { try write("Old", to: source.appendingPathComponent(name)) }
        let staging = try WorkspaceStaging(storage: root.appendingPathComponent("copies", isDirectory: true))
        let work = try staging.prepare(id: id, source: source)
        func text(_ name: String) -> String? { read(source.appendingPathComponent(name)) }
        try write("One", to: work.appendingPathComponent("sample.txt"))
        try write("One", to: work.appendingPathComponent("deep/new.txt"))
        for name in ["gone.txt", "back.txt"] { try fm.removeItem(at: work.appendingPathComponent(name)) }
        try staging.writeBack(id: id, original: source, remembers: true)
        XCTAssertEqual([text("sample.txt"), text("deep/new.txt"), text("gone.txt"), text("back.txt")], ["One", "One", nil, nil])

        try write("Original fixture", to: work.appendingPathComponent("sample.txt"))
        try fm.removeItem(at: work.appendingPathComponent("deep/new.txt"))
        try write("Two", to: work.appendingPathComponent("back.txt"))
        try staging.writeBack(id: id, original: source, remembers: true)
        XCTAssertEqual([text("sample.txt"), text("deep/new.txt"), text("gone.txt"), text("back.txt")], ["Original fixture", nil, nil, "Two"])

        // Nothing here is the app's any more.
        try write("By the owner", to: source.appendingPathComponent("back.txt"))
        try write("Three", to: work.appendingPathComponent("back.txt"))
        XCTAssertThrowsError(try staging.writeBack(id: id, original: source)) {
            guard case WorkspaceError.conflict(["back.txt"]) = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(text("back.txt"), "By the owner")
    }

    /// Only what the app wrote is taken back. A file that merely looks the same can be the owner's own.
    func testAFileTheOwnerPutInThemselvesIsNotTakenBack() async throws {
        let edits = Counter()
        let bench = try await atAcceptance { folder in
            let file = folder.appendingPathComponent("new.txt")
            if edits.next() == 1 {
                try Data("Changed".utf8).write(to: folder.appendingPathComponent("sample.txt"))
                try Data("New".utf8).write(to: file)
            } else {
                try FileManager.default.removeItem(at: file)
            }
        }
        // The round was never accepted. The owner already has the same file and wants it left out.
        try write("New", to: bench.source.appendingPathComponent("new.txt"))
        XCTAssertTrue(bench.flows.returnRound(bench.id, opinion: "I added new.txt myself, leave it out"))
        try await waitUntil { !running && bench.flow.step == .acceptance }
        XCTAssertEqual(try bench.flows.roundChanges(bench.id).map(\.path), ["sample.txt"])

        try await acceptAll(bench)

        XCTAssertEqual(bench.text("sample.txt"), "Changed")
        XCTAssertEqual(bench.text("new.txt"), "New", "Nobody said that the owner's file should go.")
    }

    /// The same when the owner's file is all the round had, so that the round looks written.
    func testAFileThatOnlyLooksWrittenIsNotTakenBack() async throws {
        let edits = Counter()
        let bench = try await atAcceptance { folder in
            let file = folder.appendingPathComponent("new.txt")
            if edits.next() == 1 { try Data("New".utf8).write(to: file) } else { try FileManager.default.removeItem(at: file) }
        }
        try write("New", to: bench.source.appendingPathComponent("new.txt"))
        XCTAssertTrue(bench.flows.returnRound(bench.id, opinion: "Leave it out"))
        try await waitUntil { !running && bench.flow.step == .acceptance }
        XCTAssertEqual(try bench.flows.roundChanges(bench.id), [])
        try await acceptAll(bench)
        XCTAssertEqual(bench.text("new.txt"), "New")
    }

    /// Where only some of a round is in the folder, it was not written from here: a newer version is no replacement for it.
    func testANewerVersionDoesNotReplaceTheOwnersOwnFile() async throws {
        let edits = Counter()
        let bench = try await atAcceptance { folder in
            try Data("Changed".utf8).write(to: folder.appendingPathComponent("sample.txt"))
            try Data("New \(edits.next())".utf8).write(to: folder.appendingPathComponent("new.txt"))
        }
        try write("New 1", to: bench.source.appendingPathComponent("new.txt"))
        XCTAssertTrue(bench.flows.returnRound(bench.id, opinion: "Again"))
        try await waitUntil { !running && bench.flow.step == .acceptance }
        bench.flows.acceptRound(bench.id)
        guard case .applyFailed(WorkspaceError.conflict(["new.txt"]))? = said.last else { return XCTFail("Expected a conflict, got \(reports)") }
        XCTAssertEqual(bench.text("new.txt"), "New 1")
        XCTAssertEqual(bench.text("sample.txt"), "Original fixture")
    }

    func testAVersionThatWasTakenBackIsRememberedToo() throws {
        let source = try makeSource(), id = UUID()
        let staging = try WorkspaceStaging(storage: root.appendingPathComponent("copies", isDirectory: true))
        let work = try staging.prepare(id: id, source: source)
        for name in ["sample.txt", "new.txt"] { try write("One", to: work.appendingPathComponent(name)) }
        try staging.writeBack(id: id, original: source, remembers: true)
        // Returned: both are taken back, written again, and once more not saved.
        try write("Original fixture", to: work.appendingPathComponent("sample.txt"))
        try fm.removeItem(at: work.appendingPathComponent("new.txt"))
        try staging.writeBack(id: id, original: source, remembers: true)
        XCTAssertEqual(read(source.appendingPathComponent("sample.txt")), "Original fixture")
        XCTAssertNil(read(source.appendingPathComponent("new.txt")))

        for name in ["sample.txt", "new.txt"] { try write("By the owner", to: source.appendingPathComponent(name)) }

        XCTAssertNoThrow(try staging.writeBack(id: id, original: source))
        XCTAssertEqual(read(source.appendingPathComponent("sample.txt")), "By the owner")
        XCTAssertEqual(read(source.appendingPathComponent("new.txt")), "By the owner")
    }

    func testAnAcceptanceThatCannotBeRememberedWritesNothing() async throws {
        let bench = try await atAcceptance(), blocked = try roundCopy(bench).appendingPathComponent("written")
        // Stands in for a full disk, on which saving the project fails as well.
        try Data().write(to: blocked)
        let flows = try await acceptedWithoutSaving(bench)
        try fm.removeItem(at: blocked)

        XCTAssertEqual(bench.text("sample.txt"), "Original fixture", "Written, but nothing remembers it: the owner's next edit would be a conflict.")

        try await acceptAll(bench, flows)
        XCTAssertEqual(bench.text("sample.txt"), "Changed")
    }

    /// On a volume that ignores case the renamed file is found under its old name, which the round deletes. Taking it for
    /// written would leave neither.
    func testARenameThatOnlyChangesCaseIsNotTakenForWritten() throws {
        let source = try makeSource(), id = UUID()
        try write("Notes", to: source.appendingPathComponent("Docs/Readme.md"))
        let staging = try WorkspaceStaging(storage: root.appendingPathComponent("copies", isDirectory: true))
        let work = try staging.prepare(id: id, source: source)
        try fm.removeItem(at: work.appendingPathComponent("Docs"))
        try write("Notes", to: work.appendingPathComponent("docs/README.md"))
        // Stands in for such a volume where this one tells the names apart.
        try write("Notes", to: source.appendingPathComponent("docs/README.md"))
        try staging.rememberFound(id: id, original: source)
        XCTAssertThrowsError(try staging.writeBack(id: id, original: source)) {
            guard case WorkspaceError.conflict = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(read(source.appendingPathComponent("Docs/Readme.md")), "Notes")
    }

    func testACopyAnOlderVersionStoppedRemovingGoesOnFromTheWrittenRound() async throws {
        let bench = try await atAcceptance(edit: appending(Counter())), copy = try roundCopy(bench)
        // Up to 0.7.0: the round is written, and the app stopped while it removed the copy.
        try write("Original fixture|1", to: bench.source.appendingPathComponent("sample.txt"))
        try fm.removeItem(at: copy.appendingPathComponent("work/sample.txt"))
        bench.flows.acceptRound(bench.id)
        guard case .applyFailed(WorkspaceError.unreported)? = said.last else { return XCTFail("Expected a refusal, got \(reports)") }

        XCTAssertTrue(bench.flows.returnRound(bench.id, opinion: "Again"))
        try await waitUntil { !running && bench.flow.step == .acceptance }
        try await acceptAll(bench)

        XCTAssertEqual(bench.text("sample.txt"), "Original fixture|1|2")
    }

    func testARevisionThatOnlyChangesTheCaseOfAnAddedFileDoesNotDeleteIt() throws {
        let source = try makeSource(), id = UUID()
        let staging = try WorkspaceStaging(storage: root.appendingPathComponent("copies", isDirectory: true))
        let work = try staging.prepare(id: id, source: source)
        try write("New", to: work.appendingPathComponent("new.txt"))
        try staging.writeBack(id: id, original: source, remembers: true)
        try fm.removeItem(at: work.appendingPathComponent("new.txt"))
        try write("New", to: work.appendingPathComponent("New.txt"))
        // Stands in for a volume that ignores case: the written file is found under both names.
        try write("New", to: source.appendingPathComponent("New.txt"))

        XCTAssertThrowsError(try staging.writeBack(id: id, original: source)) {
            guard case WorkspaceError.conflict = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(read(source.appendingPathComponent("new.txt")), "New")
    }

    func testAWrittenRenameThatOnlyChangesCaseCanBeAcceptedAgain() throws {
        let source = try makeSource(), id = UUID()
        try write("Notes", to: source.appendingPathComponent("Docs/Readme.md"))
        let staging = try WorkspaceStaging(storage: root.appendingPathComponent("copies", isDirectory: true))
        let work = try staging.prepare(id: id, source: source)
        try fm.removeItem(at: work.appendingPathComponent("Docs/Readme.md"))
        try write("Notes", to: work.appendingPathComponent("Docs/README.md"))
        do { try staging.writeBack(id: id, original: source) }
        catch WorkspaceError.conflict {
            #if os(Windows)
            // On a case-insensitive volume both spellings reach one entry. A repeated refusal
            // must leave the original spelling, content and the proposed change intact.
            let original = source.appendingPathComponent("Docs")
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: original.path), ["Readme.md"])
            XCTAssertTrue(exists(original.appendingPathComponent("README.md")))
            XCTAssertThrowsError(try staging.writeBack(id: id, original: source)) {
                guard case WorkspaceError.conflict = $0 else { return XCTFail("Unexpected error: \($0)") }
            }
            XCTAssertEqual(read(original.appendingPathComponent("Readme.md")), "Notes")
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: work.appendingPathComponent("Docs").path), ["README.md"])
            return
            #else
            throw XCTSkip("This volume ignores case.")
            #endif
        }

        // Whether that was noted or not, as in a merge the app stopped in, there is nothing left to write.
        for remembers in [false, true, false] {
            XCTAssertNoThrow(try staging.writeBack(id: id, original: source, remembers: remembers))
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: source.appendingPathComponent("Docs").path), ["README.md"])
    }

    func testAnOldCopyThatLostPartOfItsBaselineGoesOnFromTheWrittenRound() async throws {
        let bench = try await atAcceptance(edit: appending(Counter())), copy = try roundCopy(bench)
        // Up to 0.7.0: the round is written, and the app stopped while it removed the copy, baseline first.
        try write("Original fixture|1", to: bench.source.appendingPathComponent("sample.txt"))
        try fm.removeItem(at: copy.appendingPathComponent("baseline/kept/keep.txt"))
        try write("By the owner", to: bench.source.appendingPathComponent("kept/keep.txt"))

        XCTAssertTrue(bench.flows.returnRound(bench.id, opinion: "Again"))
        try await waitUntil { !running && bench.flow.step == .acceptance }

        XCTAssertEqual(try bench.flows.roundChanges(bench.id).map(\.path), ["sample.txt"])
        try await acceptAll(bench)
        XCTAssertEqual(bench.text("sample.txt"), "Original fixture|1|2")
        XCTAssertEqual(bench.text("kept/keep.txt"), "By the owner")
    }

    func testAReportWithoutChangesDoesNotDropTheRoundsWork() async throws {
        let edit = appending(Counter())
        let bench = try await atAcceptance { folder in
            try edit(folder)
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("kept/keep.txt"))
        }
        // The copy could not be compared at the moment the report was started.
        bench.state.archive.projectFlows[0].plan?.rounds[0].changes = []
        bench.flows.acceptRound(bench.id)
        guard case .applyFailed(WorkspaceError.unreported)? = said.last else { return XCTFail("Expected a refusal, got \(reports)") }

        XCTAssertTrue(bench.flows.returnRound(bench.id, opinion: "Again"))
        try await waitUntil { !running && bench.flow.step == .acceptance }
        try await acceptAll(bench)

        XCTAssertEqual(bench.text("sample.txt"), "Original fixture|1|2", "The first version is still in it.")
    }

    /// 0.7.0 let the owner add a task to a waiting round, write that round and stop while it removed the copy.
    private func oldSaveWithATaskLeft(_ bench: Bench, written: String) throws -> ProjectFlowCoordinator {
        bench.state.archive.projectFlows[0].plan?.tasks.append(FlowTask(key: "late", roundKey: "one", title: "Late", member: .claude, goal: "LATE-TASK"))
        try write(written, to: bench.source.appendingPathComponent("sample.txt"))
        try fm.removeItem(at: try roundCopy(bench).appendingPathComponent("work/kept"))
        let disk = try XCTUnwrap(bench.state.persistence)
        try disk.save(bench.state.archive)
        bench.state.archive = try disk.load()
        return coordinator(bench.state, bench.runner)
    }

    func testAnOldHalfRemovedRoundWithATaskLeftDeletesNothing() async throws {
        let bench = try await atAcceptance()
        let flows = try oldSaveWithATaskLeft(bench, written: "Changed")
        flows.resume(bench.id)
        try await waitUntil { !running && bench.flow.step == .acceptance }
        XCTAssertEqual(try flows.roundChanges(bench.id).filter { $0.kind == .deleted }, [])
        flows.acceptRound(bench.id)
        try await waitUntil { !running }
        XCTAssertEqual(bench.text("kept/keep.txt"), "Kept")
    }

    func testAnOldWrittenRoundWithATaskLeftCanStillBeAccepted() async throws {
        let bench = try await atAcceptance(edit: appending(Counter()))
        let flows = try oldSaveWithATaskLeft(bench, written: "Original fixture|1")
        flows.resume(bench.id)
        try await waitUntil { !running && bench.flow.step == .acceptance }
        try await acceptAll(bench, flows)
        XCTAssertEqual(bench.text("sample.txt"), "Original fixture|1|2")
    }

    // MARK: Tasks and the round's copy

    /// The app stopped in the middle of a merge: one file is in the round's copy, the other is not, and a half-written one
    /// lies beside them. Both copies are the app's own, so it finishes the merge and asks nobody.
    func testAMergeTheAppStoppedInIsFinished() async throws {
        let bench = try await atAcceptance(), copy = try roundCopy(bench)
        let task = try XCTUnwrap(bench.flow.plan?.tasks[0].id)
        let space = try ProjectWorkspace(root: try XCTUnwrap(bench.state.persistence).root, flowID: bench.id)
        try fm.removeItem(at: copy.appendingPathComponent("merged"))
        try write("Original fixture", to: copy.appendingPathComponent("work/sample.txt"))
        let work = try space.taskFolder(task, round: try XCTUnwrap(bench.flow.activeRound?.id))
        try write("Merged", to: work.appendingPathComponent("sample.txt"))
        try write("Merged too", to: work.appendingPathComponent("also.txt"))
        try write("Merged", to: copy.appendingPathComponent("work/sample.txt"))
        try write("half", to: copy.appendingPathComponent("work/.airoom-\(UUID().uuidString)"))
        try write("{}", to: space.tasks.stageDirectory(task).appendingPathComponent("write-back.json"))
        bench.state.archive.projectFlows[0].step = .executing
        bench.state.archive.projectFlows[0].plan?.rounds[0].status = .executing
        bench.state.archive.projectFlows[0].plan?.tasks[0].status = .running
        let calls = bench.runner.requests.count

        bench.flows.resume(bench.id)
        try await waitUntil { !running && bench.flow.step == .acceptance }

        XCTAssertEqual(bench.runner.requests.count, calls + 1, "Only the report.")
        XCTAssertFalse(exists(space.tasks.stageDirectory(task)))
        XCTAssertEqual(try bench.flows.roundChanges(bench.id).map(\.path), ["also.txt", "sample.txt"])
        try await acceptAll(bench)
        XCTAssertEqual(bench.text("sample.txt"), "Merged")
        XCTAssertEqual(bench.text("also.txt"), "Merged too")
    }

    func testAMarkThatCouldNotBeWrittenDoesNotCountAsAMerge() throws {
        let source = try makeSource(), round = UUID(), task = UUID()
        let space = try ProjectWorkspace(root: root.appendingPathComponent("store"), flowID: UUID())
        _ = try space.roundFolder(round, original: source.path)
        try write("Changed", to: try space.taskFolder(task, round: round).appendingPathComponent("sample.txt"))
        // What a full disk leaves: the mark was created, its content was not written, and the files went back.
        try write("", to: space.rounds.stageDirectory(round).appendingPathComponent("merged/\(task.uuidString)"))
        XCTAssertEqual(try space.roundChanges(round), [])

        XCTAssertNil(try space.merged(task, round: round), "The work is not in the round's copy.")

        try space.mergeTask(task, round: round)
        XCTAssertEqual(try space.merged(task, round: round), 0)
        XCTAssertEqual(try space.roundChanges(round).map(\.path), ["sample.txt"])
    }

    /// When the rest of the merge fails too, as on a full disk, the finished work waits for the next try.
    func testAMergeThatCannotBeFinishedYetKeepsTheWork() async throws {
        let bench = try await atAcceptance(), copy = try roundCopy(bench)
        let task = try XCTUnwrap(bench.flow.plan?.tasks[0].id)
        let space = try ProjectWorkspace(root: try XCTUnwrap(bench.state.persistence).root, flowID: bench.id)
        try fm.removeItem(at: copy.appendingPathComponent("merged"))
        try write("Original fixture", to: copy.appendingPathComponent("work/sample.txt"))
        let work = try space.taskFolder(task, round: try XCTUnwrap(bench.flow.activeRound?.id))
        try write("Merged", to: work.appendingPathComponent("sample.txt"))
        try write("Merged too", to: work.appendingPathComponent("also.txt"))
        try write("Merged", to: copy.appendingPathComponent("work/sample.txt"))
        try write("{}", to: space.tasks.stageDirectory(task).appendingPathComponent("write-back.json"))
        // Stands in for a full disk: the rest of the merge fails and is rolled back.
        try Data().write(to: copy.appendingPathComponent("merged"))
        bench.state.archive.projectFlows[0].step = .executing
        bench.state.archive.projectFlows[0].plan?.rounds[0].status = .executing
        bench.state.archive.projectFlows[0].plan?.tasks[0].status = .running
        let calls = bench.runner.requests.filter { $0.access == .stagedWrite }.count

        bench.flows.resume(bench.id)
        try await waitUntil { !running }

        XCTAssertEqual(bench.runner.requests.filter { $0.access == .stagedWrite }.count, calls, "The work was finished already.")
        XCTAssertEqual(read(work.appendingPathComponent("also.txt")), "Merged too")
        XCTAssertTrue(bench.flow.paused && bench.flow.canContinue)
        guard case .paused? = said.last else { return XCTFail("Expected the reason, got \(reports)") }
        try fm.removeItem(at: copy.appendingPathComponent("merged"))
        bench.flows.resume(bench.id)
        try await waitUntil { !running && bench.flow.step == .acceptance }
        XCTAssertEqual(bench.runner.requests.filter { $0.access == .stagedWrite }.count, calls)
        try await acceptAll(bench)
        XCTAssertEqual(bench.text("also.txt"), "Merged too")
    }

    func testARequirementForATaskThatWasMergedIsNotDropped() async throws {
        let bench = try await atAcceptance(edit: appending(Counter()))
        // The merge is in the round's copy, but the app stopped before it saved that the task is done.
        bench.state.archive.projectFlows[0].step = .executing
        bench.state.archive.projectFlows[0].plan?.rounds[0].status = .executing
        bench.state.archive.projectFlows[0].plan?.tasks[0].status = .running
        XCTAssertTrue(bench.flows.supplementTask(bench.id, member: .codex, text: "ADDED"))

        bench.flows.resume(bench.id)
        try await waitUntil { !running && bench.flow.step == .acceptance }

        XCTAssertEqual(writes(bench, "ADDED"), 1)
    }

    func testATaskThatStartsOverIsNotToldItWasDone() async throws {
        let bench = try await atAcceptance(), copy = try roundCopy(bench)
        try fm.removeItem(at: copy.appendingPathComponent("merged"))
        bench.state.archive.projectFlows[0].step = .executing
        bench.state.archive.projectFlows[0].plan?.rounds[0].status = .executing
        bench.state.archive.projectFlows[0].plan?.tasks[0].status = .failed
        bench.state.archive.projectFlows[0].plan?.tasks[0].failedAt = nil
        bench.state.archive.projectFlows[0].plan?.tasks[0].supplements = ["KNOWN", "ADDED"]
        bench.state.archive.projectFlows[0].plan?.tasks[0].supplementsSent = 1
        bench.flows.resume(bench.id)
        try await waitUntil { !running && bench.flow.step == .acceptance }
        let prompt = try XCTUnwrap(bench.runner.requests.last { $0.access == .stagedWrite }?.prompt)
        XCTAssertTrue(prompt.contains("KNOWN") && prompt.contains("ADDED"))
        XCTAssertFalse(prompt.contains("不要重做"), "The copy is new: nothing is done in it.")
    }

    func testATaskWithoutChangesIsNotDoneAgain() async throws {
        let bench = try await atAcceptance { _ in }
        XCTAssertEqual(writes(bench, "Update the fixture"), 1)
        bench.state.archive.projectFlows[0].step = .executing
        bench.state.archive.projectFlows[0].plan?.rounds[0].status = .executing
        bench.state.archive.projectFlows[0].plan?.tasks[0].status = .running
        bench.flows.resume(bench.id)
        try await waitUntil { !running && bench.flow.step == .acceptance }
        XCTAssertEqual(writes(bench, "Update the fixture"), 1)
    }

    /// A pass for an added requirement ends like any other: when the merge fails, the task starts on a new copy.
    func testAFailedMergeAfterAnAddedRequirementStartsOnANewCopy() async throws {
        let edit = appending(Counter()), secrets = Counter()
        let bench = try await atAcceptance { folder in
            try edit(folder)
            // The third pass leaves a file that may not leave the copy.
            if secrets.next() == 3 { try Data("KEY=1".utf8).write(to: folder.appendingPathComponent(".env")) }
        }
        let first = hold(bench.runner) { $0.access == .stagedWrite && $0.prompt.contains("Again") }
        bench.flows.returnRound(bench.id, opinion: "Again")
        try await waitUntil { bench.runner.requests.last?.access == .stagedWrite && bench.flow.plan?.tasks.last?.status == .running }
        XCTAssertTrue(bench.flows.supplementTask(bench.id, member: .codex, text: "ADDED"))
        first.finish()
        try await waitUntil { !running }
        XCTAssertEqual(bench.flow.plan?.tasks.last?.status, .failed)
        bench.flows.resume(bench.id)
        try await waitUntil { !running && bench.flow.step == .acceptance }
        try await acceptAll(bench)
        XCTAssertEqual(bench.text("sample.txt"), "Original fixture|1|4", "Not on top of the second and third pass.")
        XCTAssertTrue(bench.runner.requests.last { $0.access == .stagedWrite }?.prompt.contains("ADDED") == true)
    }

    /// The same when a ruling or a handover brings the round back, and in a round that was returned.
    func testAReturnedRoundWhoseCopyIsGoneDoesItsTasksAgain() async throws {
        let bench = try await atAcceptance(), copy = try roundCopy(bench)
        XCTAssertTrue(bench.flows.returnRound(bench.id, opinion: "Look at it again"))
        try await waitUntil { !running && bench.flow.step == .acceptance }
        bench.state.archive.projectFlows[0].step = .executing
        bench.state.archive.projectFlows[0].plan?.rounds[0].status = .checking
        try fm.removeItem(at: copy)
        bench.flows.resume(bench.id)
        try await waitUntil { !running && bench.flow.step == .acceptance }
        try await acceptAll(bench)
        XCTAssertEqual(bench.text("sample.txt"), "Changed")
    }

    func testACutOffReplacementOfALostCopyDoesNotCountAsTheRound() async throws {
        let bench = try await atAcceptance(), copy = try roundCopy(bench)
        bench.state.archive.projectFlows[0].step = .executing
        bench.state.archive.projectFlows[0].plan?.rounds[0].status = .checking
        // The copy was gone, and the app stopped while it made a new one. The saved state still says the task is done.
        try fm.removeItem(at: copy)
        for name in ["baseline", "work"] {
            try fm.createDirectory(at: copy.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try Data().write(to: copy.appendingPathComponent("preparing"))

        bench.flows.resume(bench.id)
        try await waitUntil { !running && bench.flow.step == .acceptance }
        try await acceptAll(bench)

        XCTAssertEqual(bench.text("sample.txt"), "Changed")
    }

    func testARulingInARoundWithoutItsCopyDoesTheTasksAgain() async throws {
        let edit = appending(Counter())
        let bench = try await reviewed { request in
            if request.prompt.contains("請複核") { return Self.passed }
            try edit(URL(fileURLWithPath: request.settings.workspacePath))
            return "Updated the fixture."
        }
        try await waitUntil { !running && bench.flow.step == .acceptance }
        try fm.removeItem(at: try roundCopy(bench))
        var flow = bench.flow
        flow.step = .executing
        flow.plan?.rounds[0].status = .executing
        flow.plan?.tasks[1].status = .disputed
        flow.plan?.tasks[1].openFindings = [FlowFinding(id: "f1", severity: "should-fix", location: "sample.txt", request: "Header")]
        flow.plan?.tasks[1].disputes = [FlowDispute(findingID: "f1", reason: "Not asked for")]
        bench.state.archive.projectFlows[0] = flow
        bench.flows.ruleDisputes(bench.id, taskID: flow.plan!.tasks[1].id, verdicts: ["f1": .author])
        try await waitUntil { !running && bench.flow.step == .acceptance }
        try await acceptAll(bench)
        XCTAssertEqual(bench.text("sample.txt"), "Original fixture|3|4")
    }

    /// A state opened on another computer has no copies. What was done in them is done again rather than reported as there.
    func testFinishedTasksWhoseCopyIsGoneAreDoneAgain() async throws {
        let bench = try await atAcceptance(), copy = try roundCopy(bench)
        bench.state.archive.projectFlows[0].step = .executing
        bench.state.archive.projectFlows[0].plan?.rounds[0].status = .checking
        try fm.removeItem(at: copy)
        bench.flows.resume(bench.id)
        try await waitUntil { !running && bench.flow.step == .acceptance }
        try await acceptAll(bench)
        XCTAssertEqual(bench.text("sample.txt"), "Changed")
    }

    /// Up to 0.7.0 the copy was dropped before the acceptance was saved: the project folder has the round, and returning
    /// it goes on from there.
    func testAReturnedRoundWithoutACopyGoesOnFromTheProjectFolder() async throws {
        let bench = try await atAcceptance(edit: appending(Counter())), copy = try roundCopy(bench)
        try write("Original fixture|1", to: bench.source.appendingPathComponent("sample.txt"))
        try fm.removeItem(at: copy)
        XCTAssertEqual(try bench.flows.roundChanges(bench.id).map(\.path), ["sample.txt"])
        bench.flows.acceptRound(bench.id)
        guard case .applyFailed? = said.last else { return XCTFail("There is nothing to accept from, got \(reports)") }

        XCTAssertTrue(bench.flows.returnRound(bench.id, opinion: "Again"))
        try await waitUntil { !running && bench.flow.step == .acceptance }
        try await acceptAll(bench)
        XCTAssertEqual(bench.text("sample.txt"), "Original fixture|1|2")
    }

    // MARK: Why a round stops

    /// With two members the owner rules. The second task waits behind the dispute, for no quota, and both go on by themselves.
    func testARulingBringsBackARoundThatOnlyWaitedForIt() async throws {
        let reviews = Counter(), gate = appending(Counter())
        let bench = try await reviewed { request in
            if request.prompt.contains("請複核") { return reviews.next() == 1 ? Self.returned : Self.passed }
            if request.prompt.contains("Add a header line") {
                return "Left it.\nAIROOM_DISPUTES: {\"disputes\":[{\"finding\":\"f1\",\"reason\":\"Not asked for.\"}]}"
            }
            try gate(URL(fileURLWithPath: request.settings.workspacePath))
            return "Updated the fixture."
        }
        try await waitUntil { !running }
        XCTAssertEqual(bench.flow.plan?.tasks.map(\.status), [.disputed, .pending])
        XCTAssertTrue(said.isEmpty, "\(said)")
        XCTAssertFalse(bench.flow.paused || bench.flow.canContinue)

        bench.flows.ruleDisputes(bench.id, taskID: try XCTUnwrap(bench.flow.plan?.tasks[0].id), verdicts: ["f1": .author])

        try await waitUntil { !running && bench.flow.step == .acceptance }
        XCTAssertEqual(bench.flow.plan?.tasks.map(\.status), [.done, .done])
    }

    /// Somebody else's quota holds nothing up when only the ruling is missing.
    func testARulingBringsBackTheRoundWhileSomebodyElseIsOutOfQuota() async throws {
        let reviews = Counter(), edit = appending(Counter())
        let bench = try await reviewed { request in
            if request.prompt.contains("請複核") { return reviews.next() == 1 ? Self.returned : Self.passed }
            if request.prompt.contains("Add a header line") {
                return "Left it.\nAIROOM_DISPUTES: {\"disputes\":[{\"finding\":\"f1\",\"reason\":\"Not asked for.\"}]}"
            }
            try edit(URL(fileURLWithPath: request.settings.workspacePath))
            return "Updated the fixture."
        }
        // Only the disputed task is left, and a wait is recorded for a member with nothing to do in this round.
        bench.state.archive.projectFlows[0].plan?.tasks.removeLast()
        bench.state.archive.projectFlows[0].quotaWaits = [FlowQuotaWait(agent: MemberID(rawValue: "m-th0001"), stage: "idle", message: "usage limit")]
        try await waitUntil { !running }
        XCTAssertEqual(bench.flow.plan?.tasks.map(\.status), [.disputed])
        XCTAssertFalse(bench.flow.paused)
        XCTAssertTrue(said.isEmpty, "\(said)")

        bench.flows.ruleDisputes(bench.id, taskID: try XCTUnwrap(bench.flow.plan?.tasks[0].id), verdicts: ["f1": .author])

        try await waitUntil { !running && bench.flow.step == .acceptance }
    }

    /// Asking for a pause is not waiting for anybody's quota.
    func testAPauseWithTasksLeftNamesNoQuota() async throws {
        let edit = appending(Counter()), latch = AsyncStream<Void>.makeStream()
        let bench = try await reviewed { request in
            if request.prompt.contains("請複核") { return Self.passed }
            for await _ in latch.stream {}
            try edit(URL(fileURLWithPath: request.settings.workspacePath))
            return "Updated the fixture."
        }
        try await waitUntil { bench.runner.requests.last?.access == .stagedWrite }
        bench.flows.pause(bench.id)
        latch.continuation.finish()
        try await waitUntil { !running }
        XCTAssertEqual(bench.flow.plan?.tasks.map(\.status), [.done, .pending])
        XCTAssertTrue(bench.flow.paused && bench.flow.canContinue)
        XCTAssertTrue(said.isEmpty, "\(said)")
        bench.flows.resume(bench.id)
        try await waitUntil { !running && bench.flow.step == .acceptance }
    }

    /// After the app closed, a ruling brings the round back like 繼續 does: a task that says it runs is taken up again.
    func testARulingAlsoTakesUpATaskThatWasCutOff() async throws {
        let edit = appending(Counter())
        let bench = try await reviewed { request in
            if request.prompt.contains("請複核") { return Self.passed }
            try edit(URL(fileURLWithPath: request.settings.workspacePath))
            return "Updated the fixture."
        }
        try await waitUntil { !running && bench.flow.step == .acceptance }
        let space = try ProjectWorkspace(root: try XCTUnwrap(bench.state.persistence).root, flowID: bench.id)
        try fm.removeItem(at: try roundCopy(bench))
        let round = try XCTUnwrap(bench.flow.activeRound)
        _ = try space.roundFolder(round.id, original: bench.flow.folder)
        var flow = bench.flow
        flow.step = .executing
        flow.plan?.rounds[0].status = .executing
        flow.plan?.tasks[0].status = .running
        flow.plan?.tasks[1].status = .disputed
        flow.plan?.tasks[1].dependencies = []
        flow.plan?.tasks[1].openFindings = [FlowFinding(id: "f1", severity: "should-fix", location: "second.txt", request: "Header")]
        flow.plan?.tasks[1].disputes = [FlowDispute(findingID: "f1", reason: "Not asked for")]
        _ = try space.taskFolder(flow.plan!.tasks[1].id, round: round.id)
        bench.state.archive.projectFlows[0] = flow
        reports = []

        coordinator(bench.state, bench.runner).ruleDisputes(bench.id, taskID: flow.plan!.tasks[1].id, verdicts: ["f1": .author])

        try await waitUntil { !running && bench.flow.step == .acceptance }
        XCTAssertEqual(bench.flow.plan?.tasks.map(\.status), [.done, .done])
        XCTAssertTrue(said.isEmpty, "\(said)")
    }

    /// Whoever takes over a fix goes on in the copy that has the work, and is told what to fix.
    func testAFixThatIsHandedOverKeepsTheWork() async throws {
        let third = MemberID(rawValue: "m-th0001"), reviews = Counter(), edit = appending(Counter())
        let bench = try await reviewed(members: [.claude, .codex, third]) { request in
            if request.prompt.contains("請複核") { return reviews.next() == 1 ? Self.returned : Self.passed }
            if request.agent == .codex, request.prompt.contains("Add a header line") { throw CocoaError(.fileReadUnknown) }
            try edit(URL(fileURLWithPath: request.settings.workspacePath))
            return "Updated the fixture."
        }
        try await waitUntil { !running }
        XCTAssertEqual(bench.flow.plan?.tasks[0].status, .failed)
        XCTAssertEqual(bench.flow.plan?.tasks[0].failedAt, .fixing)

        bench.flows.handOverQuotaWork(bench.id, from: .codex, to: third)

        try await waitUntil { !running && bench.flow.step == .acceptance }
        let fix = try XCTUnwrap(bench.runner.requests.first { $0.agent == third && $0.access == .stagedWrite })
        XCTAssertTrue(fix.prompt.contains("Add a header line"))
        try await acceptAll(bench)
        XCTAssertEqual(bench.text("sample.txt"), "Original fixture|1|2|3", "The first version, the fix, and the second task's line.")
    }

    /// Done from the start on a new copy, a task gets its reviews again: what was returned before was another version.
    func testANewStartForgetsTheReviewsOfTheOldCopy() async throws {
        let reviews = Counter(), edit = appending(Counter())
        let bench = try await reviewed { request in
            if request.prompt.contains("請複核") { return reviews.next() == 1 ? Self.returned : Self.passed }
            try edit(URL(fileURLWithPath: request.settings.workspacePath))
            return "Updated the fixture."
        }
        try await waitUntil { !running && bench.flow.step == .acceptance }
        try fm.removeItem(at: try roundCopy(bench))
        bench.state.archive.projectFlows[0].step = .executing
        bench.state.archive.projectFlows[0].plan?.rounds[0].status = .executing
        bench.state.archive.projectFlows[0].plan?.tasks[0].returns = ProjectFlowEngine.maxReturns
        let asked = Counter()
        bench.runner.script = { request in
            if request.prompt.contains("請複核") { return asked.next() == 1 ? Self.returned : Self.passed }
            return request.access == .stagedWrite ? "Updated the fixture." : "FIXTURE-REPORT"
        }
        bench.flows.resume(bench.id)
        try await waitUntil { !running && bench.flow.step == .acceptance }
        XCTAssertEqual(bench.flow.plan?.tasks[0].returns, 1, "The new version could still be sent back.")
        XCTAssertEqual(bench.flow.plan?.tasks[0].openFindings, [])
    }

    /// Saved by a version that did not count what the member was told: they are told once more rather than never.
    func testARequirementInAnOldSaveIsAskedForBeforeTheReview() async throws {
        let edit = appending(Counter()), reviews = Counter()
        let bench = try await reviewed { request in
            if request.prompt.contains("請複核") {
                if reviews.next() == 1 { throw CocoaError(.fileReadUnknown) }
                return Self.passed
            }
            try edit(URL(fileURLWithPath: request.settings.workspacePath))
            return "Updated the fixture."
        }
        try await waitUntil { !running }
        XCTAssertEqual(bench.flow.plan?.tasks[0].failedAt, .reviewing)
        bench.state.archive.projectFlows[0].plan?.tasks[0].supplements = ["ADDED"]
        bench.state.archive.projectFlows[0].plan?.tasks[0].supplementsSent = nil
        bench.flows.resume(bench.id)
        try await waitUntil { !running && bench.flow.step == .acceptance }
        XCTAssertEqual(bench.runner.requests.filter { $0.access == .stagedWrite && $0.prompt.contains("ADDED") }.count, 1)
    }

    /// The reviewer's unreadable reply belongs to the task, not to the line everyone reads.
    func testAnUnreadableReviewStaysWithItsTaskAfterAHandover() async throws {
        let third = MemberID(rawValue: "m-th0001"), quotas = RecordingQuotaWaits(), plans = Counter()
        let plan = """
        {"rounds":[{"key":"one","title":"Fixture round","goal":"Update fixture"}],
         "tasks":[{"key":"first","round":"one","title":"FIRST","member":"codex","goal":"First goal","files":["sample.txt"]},
                  {"key":"second","round":"one","title":"SECOND","member":"m-th0001","goal":"Second goal","files":["second.txt"]}]}
        """
        let source = try makeSource(), runner = ScriptedRunner()
        let state = try FailingState(root: root.appendingPathComponent("state", isDirectory: true))
        state.archive.members.append(MemberCard(agent: third, executor: .claude))
        quotas.unavailable = [third]
        runner.script = { request in
            if request.access == .stagedWrite {
                let name = request.prompt.contains("First goal") ? "sample.txt" : "second.txt"
                try Data("Changed".utf8).write(to: URL(fileURLWithPath: request.settings.workspacePath).appendingPathComponent(name))
                return "Updated the fixture."
            }
            if request.prompt.contains("請複核") { return request.prompt.contains("First goal") ? "RAW-REVIEW-TEXT" : Self.passed }
            return plans.next() == 1 ? plan : "FIXTURE-REPORT"
        }
        let flows = coordinator(state, runner, quotas)
        let id = try XCTUnwrap(flows.create(title: "Fixture project", folder: source.path, members: [.claude, .codex, third], reviewLevel: .deep))
        flows.chooseLead(id, agent: .claude)
        try await waitUntil { !running }
        flows.confirmPlan(id, reviewLevel: .deep)
        try await waitUntil { !running }
        XCTAssertEqual(state.archive.projectFlows[0].plan?.tasks.map(\.status), [.failed, .pending])
        reports = []
        flows.handOverQuotaWork(id, from: third, to: .claude)
        try await waitUntil { !running }
        XCTAssertEqual(state.archive.projectFlows[0].plan?.tasks.map(\.status), [.failed, .done])
        guard case .paused(let detail)? = said.last else { return XCTFail("Expected the reason, got \(reports)") }
        XCTAssertFalse(detail.contains("RAW-REVIEW-TEXT"), detail)
    }

    /// A question is no part of the work: whatever becomes of it, a ruling or a return still starts the round.
    func testAFailedQuestionDoesNotPauseTheProject() async throws {
        let bench = try await atAcceptance(), answers = bench.runner.script
        bench.runner.script = { _ in throw CocoaError(.fileReadUnknown) }
        bench.flows.ask(bench.id, member: .codex, question: "How is it going?") { _ in XCTFail("There is no answer.") }
        try await waitUntil { !running }
        XCTAssertFalse(bench.flow.paused)
        guard case .questionFailed? = said.last else { return XCTFail("Expected the reason, got \(reports)") }
        bench.runner.script = answers
        XCTAssertTrue(bench.flows.returnRound(bench.id, opinion: "Again"))
        try await waitUntil { !running && bench.flow.step == .acceptance }
    }

    // MARK: Input the project cannot take

    /// The new plan replaces the round, and the lead was asked before this came. It is refused, so the owner keeps the text.
    func testNothingIsAddedToAPlanThatIsBeingRewritten() async throws {
        let bench = try await atAcceptance(plan: twoRounds)
        bench.flows.acceptRound(bench.id)
        XCTAssertEqual(bench.flow.currentRound, 1)
        let latch = AsyncStream<Void>.makeStream(), answers = bench.runner.script, plan = twoRounds
        bench.runner.script = { request in
            for await _ in latch.stream {}
            return request.prompt.contains("要求修改") ? plan : try await answers(request)
        }
        bench.flows.requestPlanChange(bench.id, note: "Another way")
        let tasks = bench.flow.plan?.tasks
        reports = []
        XCTAssertFalse(bench.flows.addTask(bench.id, member: .codex, goal: "LATE-TASK"))
        XCTAssertFalse(bench.flows.supplementTask(bench.id, member: .codex, text: "ADDED"))
        bench.flows.handOverQuotaWork(bench.id, from: .codex, to: .claude)
        XCTAssertEqual(said.count, 3)
        for report in said { guard case .planInRevision = report else { return XCTFail("Expected the reason, got \(report)") } }
        XCTAssertEqual(bench.flow.plan?.tasks, tasks)
        latch.continuation.finish()
        try await waitUntil { !running }
        XCTAssertEqual(bench.flow.step, .plan)
        XCTAssertTrue(bench.flows.supplementTask(bench.id, member: .codex, text: "ADDED"), "The new plan is there.")
    }

    func testEveryRoundThatWaitsForTheRunningJobGoesOn() async throws {
        let bench = try await atAcceptance()
        let folder = root.appendingPathComponent("second", isDirectory: true)
        try write("Original fixture", to: folder.appendingPathComponent("sample.txt"))
        let other = try XCTUnwrap(bench.flows.create(title: "Fixture project two", folder: folder.path, members: [.claude, .codex], reviewLevel: .standard))
        func step(_ id: UUID) -> FlowStep? { bench.state.archive.projectFlows.first { $0.id == id }?.step }
        bench.flows.chooseLead(other, agent: .claude)
        try await waitUntil { !running }
        bench.flows.confirmPlan(other, reviewLevel: .standard)
        try await waitUntil { !running && step(other) == .acceptance }
        let question = hold(bench.runner) { $0.prompt.contains("HOW-GOES") }
        bench.flows.ask(bench.id, member: .codex, question: "HOW-GOES") { _ in }
        XCTAssertTrue(bench.flows.addTask(bench.id, member: .claude, goal: "LATE-A"))
        XCTAssertTrue(bench.flows.addTask(other, member: .claude, goal: "LATE-B"))
        question.finish()
        try await waitUntil { !running && step(bench.id) == .acceptance && step(other) == .acceptance }
        XCTAssertEqual(writes(bench, "LATE-A"), 1)
        XCTAssertEqual(writes(bench, "LATE-B"), 1)
    }

    func testAFailedPlanChangeStillLeavesTheRoundOpenForInput() async throws {
        let bench = try await atAcceptance(plan: twoRounds)
        bench.flows.acceptRound(bench.id)
        bench.runner.script = { _ in throw CocoaError(.fileReadUnknown) }
        bench.flows.requestPlanChange(bench.id, note: "Another way")
        try await waitUntil { !running }
        XCTAssertTrue(bench.flows.supplementTask(bench.id, member: .codex, text: "ADDED"))
    }

    func testATaskForAFinishedProjectIsRefusedWithAReason() async throws {
        let bench = try await atAcceptance()
        bench.runner.script = { _ in throw CocoaError(.fileReadUnknown) }
        bench.flows.acceptRound(bench.id)
        try await waitUntil { !running }
        XCTAssertTrue(bench.flow.lacksSummary)
        XCTAssertFalse(bench.flows.addTask(bench.id, member: .codex, goal: "LATE-TASK"))
        guard case .noOpenRound? = said.last else { return XCTFail("Expected the reason, got \(reports)") }
    }

    /// A lead can list a task of a later round first. Waiting for it would never end.
    func testATaskDoesNotWaitForALaterRound() {
        let first = FlowRound(key: "one", title: "One", goal: "1"), later = FlowRound(key: "two", title: "Two", goal: "2")
        let far = FlowTask(key: "far", roundKey: "two", title: "Far", member: .claude, goal: "2")
        var near = FlowTask(key: "near", roundKey: "one", title: "Near", member: .codex, goal: "1", dependencies: ["far"])
        let base = FlowTask(key: "base", roundKey: "one", title: "Base", member: .claude, goal: "1")
        func ready(_ tasks: [FlowTask]) -> [String] {
            let plan = FlowPlan(objective: "", scope: "", deliverables: [], acceptance: [], rounds: [first, later], tasks: tasks)
            return ProjectFlowEngine.readyTasks(in: first, plan: plan, active: [], maxParallel: 1).map(\.key)
        }
        XCTAssertEqual(ready([far, near]), ["near"])
        near.dependencies = ["far", "base"]
        XCTAssertEqual(ready([far, base, near]), ["base"])
    }

    /// The lead may number the tasks of each round from one again.
    func testAKeyUsedAgainInALaterRoundDoesNotBlockTheTask() throws {
        let text = """
        {"rounds":[{"key":"r1","title":"One","goal":"1"},{"key":"r2","title":"Two","goal":"2"}],
         "tasks":[{"key":"t1","round":"r1","title":"First","member":"codex","goal":"1"},
                  {"key":"t1","round":"r2","title":"Next","member":"codex","goal":"2","dependencies":["t1"]}]}
        """
        var plan = try ProjectFlowEngine.parsePlan(text, members: [.claude, .codex])
        plan.tasks[0].status = .done
        XCTAssertEqual(ProjectFlowEngine.readyTasks(in: plan.rounds[1], plan: plan, active: [], maxParallel: 1).map(\.title), ["Next"])
    }

    /// Requirements the owner added follow the task to everyone who judges it, and into a new plan.
    func testEveryoneInvolvedHearsOfAnAddedRequirement() {
        var task = FlowTask(key: "a", roundKey: "one", title: "A", member: .codex, goal: "Goal")
        task.supplements = ["ADDED"]
        var flow = ProjectFlow(title: "P", folder: "/p", members: [.claude, .codex])
        flow.lead = .claude
        flow.planRequests = ["Change it"]
        flow.plan = FlowPlan(objective: "", scope: "", deliverables: [], acceptance: [], rounds: [FlowRound(key: "one", title: "One", goal: "1")], tasks: [task])
        XCTAssertTrue(ProjectFlowEngine.taskReviewPrompt(task, reviewer: .claude, names: [:]).contains("ADDED"))
        XCTAssertTrue(ProjectFlowEngine.adjudicationPrompt(task, lead: .claude, names: [:]).contains("ADDED"))
        XCTAssertTrue(ProjectFlowEngine.planPrompt(flow, discussion: "", names: [:], ownerName: "O").contains("ADDED"))
    }

    // MARK: Reminders

    /// A project the app was closed in has no mark of its own, so only a host that knows nothing runs can point to it.
    func testAStoppedProjectIsPointedOut() async throws {
        let bench = try await atAcceptance()
        func reasons(running: Bool) -> [AttentionReason] {
            AttentionBuilder.items(state: bench.state.archive, cli: [:], projectRunning: running).filter { $0.target == .project(bench.id) }.map(\.reason)
        }
        let waiting = reasons(running: false)
        XCTAssertEqual(waiting, [.roundFinished(project: "Fixture project", round: "Fixture round")])
        bench.state.archive.projectFlows[0].plan?.rounds[0].status = .accepted
        XCTAssertTrue(bench.flow.lacksSummary && !bench.flow.paused)
        XCTAssertEqual(reasons(running: false), [.projectStopped(project: "Fixture project")])
        XCTAssertEqual(reasons(running: true), [])
        XCTAssertEqual(AttentionBuilder.items(state: bench.state.archive, cli: [:]).filter { $0.target == .project(bench.id) }, [])
        for status in [FlowRoundStatus.executing, .checking] {
            bench.state.archive.projectFlows[0].step = .executing
            bench.state.archive.projectFlows[0].plan?.rounds[0].status = status
            XCTAssertEqual(reasons(running: false), [.projectStopped(project: "Fixture project")])
        }
        let shown = Workstation.Attention(state: bench.state.archive, cli: [:], ruling: [:], projectRunning: false).visible
        let item = try XCTUnwrap(shown.first { $0.target == .project(bench.id) })
        Workstation.Attention.ignore(item, in: bench.state, cli: [:], ruling: [:])
        XCTAssertFalse(Workstation.Attention(state: bench.state.archive, cli: [:], ruling: [:], projectRunning: false).visible.contains(item))
    }

    func testAnIgnoredStoppedProjectStaysIgnoredWhileAnotherRuns() async throws {
        let bench = try await atAcceptance()
        bench.state.archive.projectFlows[0].step = .executing
        bench.state.archive.projectFlows[0].plan?.rounds[0].status = .executing
        let cli: [Executor: OfficialCLIStatus] = [.claude: .notLoggedIn]
        func attention(_ running: Bool) -> Workstation.Attention {
            Workstation.Attention(state: bench.state.archive, cli: cli, ruling: [:], projectRunning: running)
        }
        let stopped = try XCTUnwrap(attention(false).visible.first { $0.target == .project(bench.id) })
        Workstation.Attention.ignore(stopped, in: bench.state, cli: cli, ruling: [:])
        XCTAssertFalse(attention(false).visible.contains(stopped))
        let other = try XCTUnwrap(attention(true).visible.first { $0.target == .settings })
        Workstation.Attention.ignore(other, in: bench.state, cli: cli, ruling: [:])
        XCTAssertFalse(attention(false).visible.contains(stopped), "Nothing about the stopped project changed.")
    }
}

/// Lets some copies through and fails after that; a removal can fail as well.
private final class CopyFailure: FileManager, @unchecked Sendable {
    #if os(Windows)
    var release: (() -> Void)?
    override func moveItem(at source: URL, to destination: URL) throws {
        try super.moveItem(at: source, to: destination)
        if removalFails && destination.deletingLastPathComponent().lastPathComponent == "discarded" {
            release = try WindowsFileFixture.denyDeletion(of: destination.appendingPathComponent("work/kept/keep.txt"))
        }
    }
    deinit { release?() }
    #endif
    var copiesLeft = Int.max
    var removalFails = false
    override func copyItem(at source: URL, to destination: URL) throws {
        guard copiesLeft > 0 else { throw CocoaError(.fileWriteOutOfSpace) }
        copiesLeft -= 1
        try super.copyItem(at: source, to: destination)
    }
    override func removeItem(at url: URL) throws {
        if removalFails, url.lastPathComponent != "preparing" { throw CocoaError(.fileWriteNoPermission) }
        try super.removeItem(at: url)
    }
}
