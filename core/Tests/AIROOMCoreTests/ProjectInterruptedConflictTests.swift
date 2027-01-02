import AIROOMFiles
import Foundation
import XCTest
#if os(Windows)
import WinSDK
#endif
@testable import AIROOMCore

/// A task and a previous sibling are each within budget. The task's
/// interrupted merge would exceed it, and one path has a third version.
final class ProjectInterruptedConflictTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private let project = Foundation.UUID(), round = Foundation.UUID(), task = Foundation.UUID()
    private var owner: URL { root.appendingPathComponent("owner") }
    private let path = "x.txt"
    private typealias Review = RoundLimitReview

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(Foundation.UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: owner, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { if let root { try fm.removeItem(at: root) } }

    private func put(_ text: String?, _ folder: URL, _ name: String = "x.txt") throws {
        let url = folder.appendingPathComponent(name)
        if let text { try Data(text.utf8).write(to: url) }
        else if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
    }
    private func read(_ folder: URL, _ name: String = "x.txt") -> String? {
        try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }
    private func open() throws -> ProjectWorkspace {
        let project = root.appendingPathComponent("flows/\(project.uuidString)")
        func staging(_ name: String) throws -> WorkspaceStaging {
            try WorkspaceStaging(storage: project.appendingPathComponent(name), maximumFiles: 3, maximumBytes: 100)
        }
        return try ProjectWorkspace(rounds: staging("rounds"), tasks: staging("tasks"))
    }
    private func model() -> ProjectFlow {
        var p = ProjectFlow(id: project, title: "Interruption", folder: owner.path, members: [.claude, .codex])
        p.lead = .claude
        p.paused = true
        p.step = .executing
        var r = FlowRound(key: "r", title: "Round", goal: "Edit")
        r.id = round
        r.status = .executing
        var t = FlowTask(id: task, key: "t", roundKey: "r", title: "Task", member: .codex, goal: "Edit")
        t.status = .running
        p.plan = FlowPlan(objective: "QA", scope: "", deliverables: [], acceptance: [], rounds: [r], tasks: [t])
        return p
    }
    private func review(_ ws: ProjectWorkspace) -> ProjectLimitRecovery {
        ProjectLimitRecovery(flow: model(), workspace: ws, root: root)
    }
    private func fixture(valid: Bool = false, initial: String? = "A", proposal: String? = "B",
                         current: String? = "C") throws -> ProjectWorkspace {
        try put(initial, owner)
        let ws = try open()
        let target = try ws.roundFolder(round, original: owner.path)
        let draft = try ws.taskFolder(task, round: round)
        try put(proposal, draft)
        try put(current, target)
        try put("new", draft, "pending")
        try put("previous", target, "sibling")
        for folder in [draft, target] { try put("same", folder, "partial") }
        if proposal == nil { try put("other", draft, "extra") }
        let mark = ws.tasks.stageDirectory(task).appendingPathComponent("write-back.json")
        if valid {
            let rows = try ws.tasks.changes(id: task).map { change -> [String: String] in
                ["path": change.path,
                 "before": change.kind == .added ? "" : ws.tasks.baselineDirectory(task).appendingPathComponent(change.path).path,
                 "after": change.kind == .deleted ? "" : draft.appendingPathComponent(change.path).path]
            }
            try JSONSerialization.data(withJSONObject: ["destination": target.path, "edits": rows]).write(to: mark)
        } else { try Data("{".utf8).write(to: mark) }
        return ws
    }

    private func recover(_ ws: ProjectWorkspace) throws -> InterruptedTaskMerge {
        var p = try XCTUnwrap(model().plan)
        p.tasks[0].addSupplement("Drop the uninstalled addition")
        let recovered = try FlowMergeRecovery(workspace: ws, round: p.rounds[0]).restore(&p, whole: true)
        XCTAssertEqual(recovered.count, 1)
        XCTAssertEqual(p.tasks[0].status, .fixing)
        return try XCTUnwrap(recovered.first)
    }

    private func verifyChoice(valid: Bool, choice: Review.Action) throws {
        let ws = try fixture(valid: valid), recovery = review(ws)
        let card = try XCTUnwrap(recovery.review())
        XCTAssertTrue(card.uncertain)
        XCTAssertTrue(card.conflicted)
        XCTAssertTrue(card.canUseRound)
        XCTAssertEqual(card.items.filter(\.conflict).map(\.path), [path])
        XCTAssertEqual(card.items.map(\.path), ["partial", path])
        let i = try XCTUnwrap(card.items.firstIndex { $0.conflict })
        XCTAssertEqual(card.items[i].proposed, 1)
        let target = ws.rounds.workingDirectory(round)
        XCTAssertEqual(read(card.backup, "before-\(i)"), "C")
        XCTAssertEqual(read(card.backup, "after-\(i)"), "A")
        XCTAssertEqual(read(card.backup, "proposed-\(i)"), "B")
        XCTAssertEqual(read(target), "C")
        XCTAssertEqual(read(owner), "A")
        try recovery.resolve(card, action: choice, indices: [])
        XCTAssertEqual(read(target), "C")
        let reopened = try open()
        try recover(reopened).finish(in: reopened.tasks)
        let draft = reopened.tasks.workingDirectory(task)
        let expected = choice == .useRound ? "C" : "B"
        XCTAssertEqual(read(draft), expected)
        XCTAssertEqual(read(reopened.tasks.baselineDirectory(task)), "C")
        XCTAssertEqual(read(draft, "pending"), "new")
        try put(nil, draft, "pending")
        try reopened.mergeTask(task, round: round, supplements: 1)
        XCTAssertEqual(try reopened.merged(task, round: round), 1)
        XCTAssertEqual(read(target), expected)
        XCTAssertEqual(read(owner), "A")
        try reopened.acceptRound(round, original: owner.path, reported: reopened.roundChanges(round))
        XCTAssertEqual(read(owner), expected)
        XCTAssertEqual(read(owner, "sibling"), "previous")
        XCTAssertEqual(read(owner, "partial"), "same")
        XCTAssertEqual(read(card.backup, "proposed-\(i)"), "B")
        XCTAssertEqual(read(card.backup, "before-\(i)"), "C")
    }

    func testBrokenRecordCanExplicitlyAdoptTheRoundThroughAcceptance() throws {
        try verifyChoice(valid: false, choice: .useRound)
    }
    func testValidRecordCannotAuthorizeUndoOfAThirdVersion() throws {
        try verifyChoice(valid: true, choice: .useProposal)
    }
}

extension ProjectInterruptedConflictTests {
    /// The task recreated an existing file while the round edited it in place.
    /// Their contents match, but only x.txt needs a choice.
    private func mixedFiles() throws -> ProjectWorkspace {
        try put("old", owner, "partial")
        let ws = try fixture(valid: true)
        let work = ws.rounds.workingDirectory(round)
        #if os(Windows)
        try markDownload(ws.tasks.baselineDirectory(task), named: "partial")
        try markDownload(work, named: "partial")
        #else
        let draft = ws.tasks.workingDirectory(task)
        try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: work.appendingPathComponent("partial").path)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: draft.appendingPathComponent("partial").path)
        #endif
        return ws
    }

    private func details(_ folder: URL, _ name: String = "partial") throws -> Data {
        let file = folder.appendingPathComponent(name)
        #if os(Windows)
        return try RecoveryIntegrity.undoDetails(file)
        #else
        let attributes = try fm.attributesOfItem(atPath: file.path)
        return Data(try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).stringValue.utf8)
        #endif
    }

    func testMatchingContentsArchiveTheRoundPermissionsWithoutReplacingTheDraft() throws {
        let ws = try mixedFiles(), recovery = review(ws)
        let work = ws.rounds.workingDirectory(round), draft = ws.tasks.workingDirectory(task)
        let current = try details(work), member = try details(draft)
        XCTAssertNotEqual(current, member)
        let card = try XCTUnwrap(recovery.review())
        XCTAssertEqual(card.items.map(\.path), ["partial", path])
        XCTAssertEqual(card.items.filter(\.conflict).map(\.path), [path])
        XCTAssertTrue(card.canUseRound)
        XCTAssertTrue(card.canUseProposal)
        XCTAssertEqual(read(card.backup, "before-0"), "same")
        XCTAssertEqual(try details(card.backup, "before-0"), current)
        XCTAssertEqual(read(card.backup, "after-0"), "old")
        XCTAssertNil(read(card.backup, "proposed-0"))
        XCTAssertEqual(read(card.backup, "proposed-1"), "B")
        XCTAssertThrowsError(try recovery.resolve(card, action: .withdraw, indices: []))
        try recovery.resolve(card, action: .useRound, indices: [])
        try recover(ws).finish(in: ws.tasks)
        XCTAssertEqual(read(draft), "C")
        XCTAssertEqual(read(draft, "partial"), "same")
        XCTAssertEqual(try details(draft), member)
        XCTAssertEqual(try details(work), current)
        XCTAssertEqual(read(draft, "pending"), "new")
        XCTAssertEqual(read(owner, "partial"), "old")
    }

    func testChangingOnlyMatchingDraftMetadataRequiresNewConfirmation() throws {
        let ws = try mixedFiles(), flow = model()
        let recovery = ProjectLimitRecovery(flow: flow, workspace: ws, root: root)
        let work = ws.rounds.workingDirectory(round), draft = ws.tasks.workingDirectory(task)
        let card = try XCTUnwrap(recovery.review())
        XCTAssertEqual(try recovery.review(reusing: card)?.backup, card.backup)
        let previous = try details(draft)
        #if os(Windows)
        try markDownload(draft, named: "partial")
        #else
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: draft.appendingPathComponent("partial").path)
        #endif
        let updated = try details(draft)
        XCTAssertNotEqual(previous, updated)
        XCTAssertEqual(read(draft, "partial"), read(work, "partial"))
        XCTAssertThrowsError(try recovery.resolve(card, action: .useRound, indices: []))
        assertUnchanged(ws)
        let reopened = try open()
        let next = ProjectLimitRecovery(flow: flow, workspace: reopened, root: root)
        let renewed = try XCTUnwrap(next.review(reusing: card))
        XCTAssertNotEqual(renewed.backup, card.backup)
        try next.resolve(renewed, action: .useProposal, indices: [])
        try recover(reopened).finish(in: reopened.tasks)
        XCTAssertEqual(read(draft), "B")
        XCTAssertEqual(read(work), "C")
        XCTAssertEqual(try details(draft), updated)
        XCTAssertEqual(try details(renewed.backup, "before-0"), try details(work))
    }

    #if !os(Windows)
    func testMatchingRoundModeChangeInvalidatesOnlyTheOldAnswer() throws {
        let ws = try mixedFiles(), recovery = review(ws)
        let work = ws.rounds.workingDirectory(round)
        let card = try XCTUnwrap(recovery.review())
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: work.appendingPathComponent("partial").path)
        XCTAssertThrowsError(try recovery.resolve(card, action: .useProposal, indices: []))
        assertUnchanged(ws)
        let next = try XCTUnwrap(recovery.review(reusing: card))
        XCTAssertNotEqual(next.backup, card.backup)
        XCTAssertNotEqual(try details(card.backup, "before-0"), try details(work))
        XCTAssertEqual(try details(next.backup, "before-0"), try details(work))
        try recovery.resolve(next, action: .useRound, indices: [])
        try recover(ws).finish(in: ws.tasks)
        XCTAssertEqual(read(ws.tasks.workingDirectory(task)), "C")
    }

    func testMatchingPathCannotLeaveTheReviewedRoundThroughALink() throws {
        let ws = try mixedFiles(), recovery = review(ws)
        let card = try XCTUnwrap(recovery.review())
        let file = ws.rounds.workingDirectory(round).appendingPathComponent("partial")
        let outside = root.appendingPathComponent("outside")
        try fm.moveItem(at: file, to: outside)
        try fm.createSymbolicLink(at: file, withDestinationURL: outside)
        XCTAssertThrowsError(try recovery.resolve(card, action: .useRound, indices: []))
        XCTAssertThrowsError(try recovery.review(reusing: card))
        assertUnchanged(ws)
        XCTAssertEqual(read(root, "outside"), "same")
        XCTAssertEqual(try details(root, "outside"), try details(card.backup, "before-0"))
    }
    #endif
}

extension ProjectInterruptedConflictTests {
    private func assertUnchanged(_ ws: ProjectWorkspace) {
        XCTAssertTrue(ws.tasks.wasInterrupted(task))
        XCTAssertEqual(read(ws.tasks.workingDirectory(task)), "B")
        XCTAssertEqual(read(ws.tasks.baselineDirectory(task)), "A")
        XCTAssertEqual(read(ws.rounds.workingDirectory(round)), "C")
        XCTAssertEqual(read(owner), "A")
    }

    func testNeitherOldActionNorPartialAnswerCanAcceptAConflict() throws {
        let ws = try fixture(), recovery = review(ws)
        let card = try XCTUnwrap(recovery.review())
        for action: Review.Action in [.withdraw, .keep, .reduce] {
            XCTAssertThrowsError(try recovery.resolve(card, action: action, indices: []))
        }
        XCTAssertThrowsError(try recovery.resolve(card, action: .useProposal, indices: [0]))
        XCTAssertThrowsError(try recovery.resolve(card, action: .useRound, indices: [0]))
        assertUnchanged(ws)
        XCTAssertEqual(try recovery.review(reusing: card)?.backup, card.backup)
        XCTAssertTrue(try XCTUnwrap(review(open()).review()).conflicted)
    }

    func testProposalWithSameLengthCannotChangeBehindTheDialog() throws {
        let ws = try fixture(), recovery = review(ws)
        let prior = try XCTUnwrap(recovery.review())
        try put("D", ws.tasks.workingDirectory(task))
        XCTAssertThrowsError(try recovery.resolve(prior, action: .useRound, indices: []))
        let next = try XCTUnwrap(recovery.review(reusing: prior))
        XCTAssertNotEqual(prior.backup, next.backup)
        XCTAssertEqual(read(prior.backup, "proposed-1"), "B")
        XCTAssertEqual(read(next.backup, "proposed-1"), "D")
        XCTAssertEqual(read(ws.rounds.workingDirectory(round)), "C")
        XCTAssertEqual(read(owner), "A")
    }

    func testReplacementTaskDirectoryCannotReuseTheSameAnswer() throws {
        let ws = try fixture(), recovery = review(ws)
        let card = try XCTUnwrap(recovery.review())
        let draft = ws.tasks.workingDirectory(task)
        let former = root.appendingPathComponent("former")
        try fm.moveItem(at: draft, to: former)
        try fm.copyItem(at: former, to: draft)
        XCTAssertThrowsError(try recovery.resolve(card, action: .useRound, indices: []))
        assertUnchanged(ws)
    }

    func testCurrentAndBaselineAreBothPinnedBeforeApproval() throws {
        let ws = try fixture(), recovery = review(ws)
        let card = try XCTUnwrap(recovery.review())
        try put("R", ws.rounds.workingDirectory(round))
        XCTAssertThrowsError(try recovery.resolve(card, action: .useProposal, indices: []))
        try put("C", ws.rounds.workingDirectory(round))
        try put("X", ws.tasks.baselineDirectory(task))
        XCTAssertThrowsError(try recovery.resolve(card, action: .useRound, indices: []))
        XCTAssertEqual(read(owner), "A")
    }

    func testDamagedProposedBackupCannotAuthorizeReplacingTheDraft() throws {
        let ws = try fixture(), recovery = review(ws)
        let card = try XCTUnwrap(recovery.review())
        try put("D", card.backup, "proposed-1")
        XCTAssertThrowsError(try recovery.resolve(card, action: .useRound, indices: []))
        XCTAssertNotEqual(try recovery.review(reusing: card)?.backup, card.backup)
        assertUnchanged(ws)
    }

    func testDamagedJournalAndMatchingProposalReuseBackupBeforeAndAfterPublish() throws {
        let ws = try fixture(current: "B")
        let parent = root.appendingPathComponent("round-recovery")
        for _ in 0..<4 {
            XCTAssertThrowsError(try review(open()).review { throw CocoaError(.fileWriteOutOfSpace) })
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: parent.path).count, 1)
        }
        let ready = try XCTUnwrap(review(ws).review())
        XCTAssertTrue(ready.uncertain)
        XCTAssertFalse(ready.conflicted)
        XCTAssertEqual(try review(open()).review()?.backup, ready.backup)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: parent.path).count, 1)
        XCTAssertEqual(read(ws.tasks.workingDirectory(task)), "B")
        XCTAssertEqual(read(ws.rounds.workingDirectory(round)), "B")
        XCTAssertEqual(read(owner), "A")
    }

    func testSameThreeVersionsAfterRelaunchDoNotDuplicateCompletedArchive() throws {
        let ws = try fixture()
        let ready = try XCTUnwrap(review(ws).review())
        let first = try XCTUnwrap(TransactionFiles().entry(at: ready.backup))
        let second = try XCTUnwrap(review(open()).review())
        XCTAssertEqual(first, try TransactionFiles().entry(at: second.backup))
        XCTAssertEqual(ready.backup, second.backup)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.appendingPathComponent("round-recovery").path).count, 1)
        assertUnchanged(ws)
    }

    func testInterruptedThreeVersionBackupResumesOnlyTheSameQuestion() throws {
        let ws = try fixture()
        let parent = root.appendingPathComponent("round-recovery")
        for _ in 0..<4 {
            XCTAssertThrowsError(try review(open()).review { throw CocoaError(.fileWriteOutOfSpace) })
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: parent.path).count, 1)
            assertUnchanged(ws)
        }
        let old = try XCTUnwrap(fm.contentsOfDirectory(atPath: parent.path).first)
        let reopened = try open(), recovery = review(reopened)
        let ready = try XCTUnwrap(recovery.review())
        XCTAssertEqual(ready.backup.lastPathComponent, old)
        XCTAssertEqual(read(ready.backup, "before-1"), "C")
        XCTAssertEqual(read(ready.backup, "after-1"), "A")
        XCTAssertEqual(read(ready.backup, "proposed-1"), "B")
        let report = RoundBackupInventory(root: root).retained(for: project)
        XCTAssertEqual(report.backups.count, 1)
        XCTAssertTrue(try XCTUnwrap(report.backups.first).complete)
        try recovery.resolve(ready, action: .useProposal, indices: [])
        try recover(try open()).finish(in: ws.tasks)
        XCTAssertEqual(read(ws.tasks.workingDirectory(task)), "B")
        XCTAssertEqual(read(owner), "A")
    }

    func testMissingCompletionMarkerCannotAuthorizeEitherVersion() throws {
        let ws = try fixture(), recovery = review(ws)
        let card = try XCTUnwrap(recovery.review())
        try put(nil, card.backup, "complete")
        XCTAssertThrowsError(try recovery.resolve(card, action: .useProposal, indices: []))
        XCTAssertNotEqual(try recovery.review(reusing: card)?.backup, card.backup)
        assertUnchanged(ws)
    }

    func testInterruptedAlignmentDoesNotReinstallAnOldProposal() throws {
        let ws = try fixture(), recovery = review(ws)
        let card = try XCTUnwrap(recovery.review())
        try recovery.resolve(card, action: .useRound, indices: [])
        let merge = try recover(ws)
        XCTAssertThrowsError(try merge.finish(in: ws.tasks, checkpoint: { step in
            if step == .baselineSaved { throw CancellationError() }
        }))
        XCTAssertEqual(read(ws.tasks.baselineDirectory(task)), "C")
        XCTAssertEqual(read(ws.tasks.workingDirectory(task)), "B")
        let next = try open()
        try recover(next).finish(in: next.tasks)
        XCTAssertEqual(read(next.tasks.workingDirectory(task)), "C")
        XCTAssertFalse(next.tasks.wasInterrupted(task))
        XCTAssertEqual(read(card.backup, "proposed-1"), "B")
        XCTAssertEqual(read(owner), "A")
    }

    func testLaterMemberEditCannotBeErasedByAnOlderChoice() throws {
        let ws = try fixture(), recovery = review(ws)
        let card = try XCTUnwrap(recovery.review())
        try recovery.resolve(card, action: .useRound, indices: [])
        let draft = ws.tasks.workingDirectory(task)
        try put("later", draft)
        try recover(ws).finish(in: ws.tasks)
        XCTAssertEqual(read(draft), "later")
        XCTAssertEqual(read(ws.tasks.baselineDirectory(task)), "C")
        XCTAssertEqual(read(card.backup, "proposed-1"), "B")
        XCTAssertEqual(read(owner), "A")
    }

    func testConflictWithMissingRoundFileKeepsDeletionAndAllOtherChanges() throws {
        let ws = try fixture(current: nil), recovery = review(ws)
        let work = ws.rounds.workingDirectory(round)
        try put("s", work, "second")
        let card = try XCTUnwrap(recovery.review())
        XCTAssertNil(card.items.first(where: \.conflict)?.current)
        XCTAssertEqual(read(card.backup, "after-1"), "A")
        XCTAssertEqual(read(card.backup, "proposed-1"), "B")
        try recovery.resolve(card, action: .useRound, indices: [])
        try recover(ws).finish(in: ws.tasks)
        let draft = ws.tasks.workingDirectory(task)
        XCTAssertNil(read(draft))
        try put(nil, draft, "pending")
        try ws.mergeTask(task, round: round, supplements: 1)
        XCTAssertEqual(read(owner), "A")
        try ws.acceptRound(round, original: owner.path, reported: ws.roundChanges(round))
        XCTAssertNil(read(owner))
        XCTAssertEqual(read(owner, "second"), "s")
    }

    func testDeletionProposalAndMissingOriginalAreRepresentedSeparately() throws {
        let ws = try fixture(proposal: nil), recovery = review(ws)
        let card = try XCTUnwrap(recovery.review())
        XCTAssertTrue(card.conflicted)
        XCTAssertNil(card.items.first(where: \.conflict)?.proposed)
        XCTAssertFalse(card.canUseRound)
        XCTAssertThrowsError(try recovery.resolve(card, action: .useRound, indices: []))
        try recovery.resolve(card, action: .useProposal, indices: [])
        try recover(ws).finish(in: ws.tasks)
        let draft = ws.tasks.workingDirectory(task)
        XCTAssertNil(read(draft))
        XCTAssertEqual(read(ws.rounds.workingDirectory(round)), "C")
        try put(nil, draft, "extra")
        try ws.mergeTask(task, round: round, supplements: 1)
        try ws.acceptRound(round, original: owner.path, reported: ws.roundChanges(round))
        XCTAssertNil(read(owner))
        XCTAssertEqual(read(owner, "pending"), "new")
    }

    func testConflictingAdditionIsNotAnUndoAndAppearsInTheDeletionNotice() throws {
        let ws = try fixture(initial: nil), recovery = review(ws)
        let card = try XCTUnwrap(recovery.review())
        let item = try XCTUnwrap(card.items.first { $0.conflict })
        XCTAssertNil(item.replacement)
        XCTAssertEqual(item.current, 1)
        XCTAssertEqual(item.proposed, 1)
        let data = try Data(contentsOf: card.backup.appendingPathComponent("files.json"))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try XCTUnwrap(manifest["files"] as? [[String: Any]])
        XCTAssertEqual(rows[1]["proposed"] as? String, "proposed-1")
        XCTAssertEqual(rows[1]["conflict"] as? Bool, true)
        let inventory = RoundBackupInventory(root: root).retained(for: project)
        XCTAssertEqual(inventory.backups.count, 1)
        XCTAssertTrue(try XCTUnwrap(inventory.backups.first).complete)
        XCTAssertTrue(RoundBackupInventory(root: root).retained(for: Foundation.UUID()).backups.isEmpty)
        XCTAssertThrowsError(try recovery.resolve(card, action: .withdraw, indices: []))
        try recovery.resolve(card, action: .useRound, indices: [])
        try recover(ws).finish(in: ws.tasks)
        XCTAssertEqual(read(ws.tasks.workingDirectory(task)), "C")
        XCTAssertNil(read(owner))
    }

    func testExistingDirectResumeDoesNotChooseWithoutTheOwner() throws {
        let ws = try fixture(valid: true)
        XCTAssertThrowsError(try ws.merged(task, round: round))
        XCTAssertThrowsError(try ws.tasks.unwindInterruptedMerge(task, round: ws.rounds, roundID: round))
        assertUnchanged(ws)
    }
}

extension ProjectInterruptedConflictTests {
    func testChoosingTheRoundAndThenReducingThatSamePathCannotReviveEitherCopy() throws {
        let ws = try fixture(initial: nil), recovery = review(ws)
        let work = ws.rounds.workingDirectory(round)
        try put("later", work, "second")
        let choice = try XCTUnwrap(recovery.review())
        try recovery.resolve(choice, action: .useRound, indices: [])
        let reopenedReview = review(try open())
        let reduction = try XCTUnwrap(reopenedReview.review())
        XCTAssertFalse(reduction.conflicted)
        let index = try XCTUnwrap(reduction.items.firstIndex { $0.path == path })
        try reopenedReview.resolve(reduction, action: .reduce, indices: [index])
        let reopened = try open()
        try recover(reopened).finish(in: reopened.tasks)
        let member = reopened.tasks.workingDirectory(task)
        XCTAssertNil(read(member))
        try put(nil, member, "pending")
        try reopened.mergeTask(task, round: round, supplements: 1)
        try reopened.acceptRound(round, original: owner.path, reported: reopened.roundChanges(round))
        XCTAssertNil(read(owner))
        XCTAssertEqual(read(owner, "second"), "later")
        XCTAssertEqual(read(choice.backup, "proposed-1"), "B")
        XCTAssertEqual(read(reduction.backup, "before-0"), "C")
    }

    func testAConflictChoiceCannotBeSentToAnOrdinaryQuestion() throws {
        let ws = try fixture(current: "B"), recovery = review(ws)
        let question = try XCTUnwrap(recovery.review())
        XCTAssertFalse(question.conflicted)
        for action: Review.Action in [.useRound, .useProposal] {
            XCTAssertThrowsError(try recovery.resolve(question, action: action, indices: []))
        }
        XCTAssertEqual(read(ws.rounds.workingDirectory(round)), "B")
        XCTAssertTrue(ws.tasks.wasInterrupted(task))
        XCTAssertEqual(read(owner), "A")
    }

    func testCancellingLeavesAPreviouslyVerifiedProposalOnDisk() throws {
        let ws = try fixture(), recovery = review(ws)
        let card = try XCTUnwrap(recovery.review())
        XCTAssertEqual(read(card.backup, "proposed-1"), "B")
        try put("D", ws.rounds.workingDirectory(round))
        let replacement = try XCTUnwrap(review(open()).review())
        XCTAssertNotEqual(card.backup, replacement.backup)
        XCTAssertEqual(read(card.backup, "before-1"), "C")
        XCTAssertEqual(read(replacement.backup, "before-1"), "D")
        XCTAssertEqual(read(card.backup, "after-1"), "A")
        XCTAssertEqual(read(ws.tasks.workingDirectory(task)), "B")
        XCTAssertEqual(read(owner), "A")
    }

    func testWaitingForInputPinsTheStartingPointBeforeASiblingRuns() throws {
        let ws = try fixture(), recovery = review(ws)
        let card = try XCTUnwrap(recovery.review())
        try recovery.resolve(card, action: .useRound, indices: [])
        var p = try XCTUnwrap(model().plan)
        let waiting = FlowMergeRecovery(workspace: ws, round: p.rounds[0])
        let pending = try waiting.restore(&p, whole: true)
        XCTAssertEqual(p.tasks[0].status, .failed)
        XCTAssertEqual(pending.count, 1)
        try XCTUnwrap(pending.first).finish(in: ws.tasks)
        let draft = ws.tasks.workingDirectory(task)
        XCTAssertEqual(read(draft), "C")
        XCTAssertEqual(read(ws.tasks.baselineDirectory(task)), "C")
        XCTAssertTrue(ws.tasks.wasInterrupted(task))
        try put("D", ws.rounds.workingDirectory(round))
        XCTAssertTrue(try waiting.restore(&p, whole: true).isEmpty)
        XCTAssertEqual(p.tasks[0].status, .failed)
        XCTAssertTrue(ws.tasks.wasInterrupted(task))
        let next = try open()
        try recover(next).finish(in: next.tasks)
        try put(nil, draft, "pending")
        try next.mergeTask(task, round: round, supplements: 1)
        XCTAssertEqual(read(next.rounds.workingDirectory(round)), "D")
        XCTAssertEqual(read(owner), "A")
        try next.acceptRound(round, original: owner.path, reported: next.roundChanges(round))
        XCTAssertEqual(read(owner), "D")
        XCTAssertEqual(read(card.backup, "proposed-1"), "B")
    }
}
#if os(Windows)
extension ProjectInterruptedConflictTests {
    private func markDownload(_ folder: URL, named: String = "x.txt") throws {
        let file = folder.appendingPathComponent(named)
        let name = try XCTUnwrap(WindowsLandingPath.extended(file)) + ":Zone.Identifier"
        let handle = name.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_DELETE), nil,
                        DWORD(CREATE_ALWAYS), DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw CocoaError(.fileWriteUnknown) }
        defer { CloseHandle(handle) }
        let mark = Data("[ZoneTransfer]\r\nZoneId=3\r\n".utf8)
        var written: DWORD = 0
        let ok = mark.withUnsafeBytes { WriteFile(handle, $0.baseAddress, DWORD($0.count), &written, nil) }
        guard ok, written == mark.count else { throw CocoaError(.fileWriteUnknown) }
    }

    func testMarkedProposalCanOnlyBeKeptAndCannotRetireOnAnInvalidChoice() throws {
        let ws = try fixture(), recovery = review(ws)
        try markDownload(ws.tasks.workingDirectory(task))
        let card = try XCTUnwrap(recovery.review())
        XCTAssertTrue(card.fileProtection)
        XCTAssertFalse(card.canUseRound)
        XCTAssertTrue(card.canUseProposal)
        XCTAssertThrowsError(try recovery.resolve(card, action: .useRound, indices: []))
        assertUnchanged(ws)
        try recovery.resolve(card, action: .useProposal, indices: [])
        try recover(ws).finish(in: ws.tasks)
        XCTAssertEqual(read(ws.tasks.baselineDirectory(task)), "C")
        XCTAssertEqual(read(ws.tasks.workingDirectory(task)), "B")
        XCTAssertEqual(read(owner), "A")
    }

    func testReductionCannotDeleteAProtectedDraftAfterChoosingTheRound() throws {
        let ws = try fixture(initial: nil), recovery = review(ws)
        let work = ws.rounds.workingDirectory(round)
        try put("later", work, "second")
        let choice = try XCTUnwrap(recovery.review())
        try recovery.resolve(choice, action: .useRound, indices: [])
        let draft = ws.tasks.workingDirectory(task)
        let linked = root.appendingPathComponent("link")
        let old = try XCTUnwrap(WindowsLandingPath.extended(draft.appendingPathComponent(path)))
        let new = try XCTUnwrap(WindowsLandingPath.extended(linked))
        let made = new.withCString(encodedAs: UTF16.self) { name in
            old.withCString(encodedAs: UTF16.self) { CreateHardLinkW(name, $0, nil) }
        }
        XCTAssertTrue(made)
        let card = try XCTUnwrap(recovery.review())
        let i = try XCTUnwrap(card.items.firstIndex { $0.path == path })
        XCTAssertThrowsError(try recovery.resolve(card, action: .reduce, indices: [i]))
        XCTAssertEqual(read(work), "C")
        XCTAssertEqual(read(draft), "B")
        XCTAssertEqual(read(root, "link"), "B")
        try fm.removeItem(at: linked)
        let retry = try XCTUnwrap(recovery.review())
        try recovery.resolve(retry, action: .reduce, indices: [i])
        try recover(ws).finish(in: ws.tasks)
        XCTAssertNil(read(draft))
        XCTAssertNil(read(work))
    }

    func testMarkedBaselineCannotRetireWhenNeitherChoiceIsSafe() throws {
        let ws = try fixture(), recovery = review(ws)
        try markDownload(ws.tasks.baselineDirectory(task))
        let card = try XCTUnwrap(recovery.review())
        XCTAssertTrue(card.fileProtection)
        XCTAssertFalse(card.canUseRound)
        XCTAssertFalse(card.canUseProposal)
        for action: Review.Action in [.useRound, .useProposal] {
            XCTAssertThrowsError(try recovery.resolve(card, action: action, indices: []))
        }
        XCTAssertEqual(try recovery.review(reusing: card)?.backup, card.backup)
        assertUnchanged(ws)
    }
}
#endif
