#if os(Windows)
import AIROOMFiles
@testable import AIROOMCore
import Foundation
import XCTest

/// Use private test storage throughout. Moving a folder back and reopening
/// the project are intentionally two different decisions.
@MainActor
final class WindowsProjectRecycleTests: XCTestCase {
    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("pr-\(UUID())", isDirectory: true)
    private var data: URL { root.appendingPathComponent("state", isDirectory: true) }
    private var bin: WorkspaceRecycleBin { WorkspaceRecycleBin(root: data) }
    private func record(_ id: UUID) -> URL { data.appendingPathComponent(".pending-project-\(id)") }
    private let draft = Data("未驗收的內容".utf8)

    override func tearDown() async throws {
        if fm.fileExists(atPath: root.path) { try WorkspaceCopies().remove(root) }
    }

    private func coordinator(_ state: SealedState) -> ProjectFlowCoordinator {
        let destination = bin
        return ProjectFlowCoordinator(state: state, services: ProjectFlowServices(
            runner: ScriptedRunner(), workspace: root, quotaWaits: RecordingQuotaWaits(), activity: ActivityState(),
            moveToTrash: { _ = try WorkspaceRecyclePolicy.move($0, to: destination) }))
    }

    private struct Fixture {
        let store: LocalStateStore
        let flow: ProjectFlow
        let room: TeamRoom
        let original, backup: URL
        let held: WorkspaceRecycleBin.Item
    }

    private func deleted(legacy: Bool = false) throws -> Fixture {
        let state = try SealedState(SavedState(), root: data)
        let store = try XCTUnwrap(state.persistence)
        let source = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        let projects = coordinator(state)
        let id = try XCTUnwrap(projects.create(title: "Review", folder: source.path,
                                              members: [.claude, .codex], reviewLevel: .standard))
        let flow = try XCTUnwrap(state.archive.projectFlows.first)
        let room = try XCTUnwrap(state.archive.rooms.first { $0.id == flow.roomID })
        let original = legacy ? data.appendingPathComponent("flows/\(id)", isDirectory: true)
                              : try WorkspacePaths.project(data, id, create: true)
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        try draft.write(to: original.appendingPathComponent("draft.txt"))
        try store.save(state.archive)
        let backup = try store.backup()
        XCTAssertTrue(projects.delete(id))
        XCTAssertFalse(fm.fileExists(atPath: original.path))
        XCTAssertTrue(fm.fileExists(atPath: record(id).path))
        let held = try XCTUnwrap(bin.contents().first { $0.original.path == original.path })
        XCTAssertEqual(try Data(contentsOf: held.location.appendingPathComponent("draft.txt")), draft)
        return Fixture(store: store, flow: flow, room: room, original: original, backup: backup, held: held)
    }

    func testReopenFromTrashThenRecoverBothLegacyAndReservedProjectsAfterRestart() throws {
        for legacy in [false, true] {
            let f = try deleted(legacy: legacy)
            let state = try SealedState(f.store.load(), root: data)
            let flows = coordinator(state)
            XCTAssertTrue(try flows.interruptedProjects().isEmpty)
            XCTAssertThrowsError(try flows.restoreInterruptedProject(f.flow.id))
            XCTAssertNil(try f.store.verifyRecycledProject(f.held, in: state.archive, restoring: true))
            try bin.restore(f.held.id)
            let row = try XCTUnwrap(flows.interruptedProjects().first)
            XCTAssertEqual(row.copies?.path, f.original.path)
            XCTAssertFalse(row.canDismiss)
            XCTAssertThrowsError(try flows.dismissInterruptedProject(row))
            state.archive.settings.userName = "subsequent edit"
            try flows.restoreInterruptedProject(f.flow.id)
            let saved = try f.store.load()
            XCTAssertEqual(saved.projectFlows.first?.id, f.flow.id)
            XCTAssertEqual(saved.projectFlows.first?.paused, true)
            XCTAssertTrue(saved.rooms.contains(f.room))
            XCTAssertEqual(saved.settings.userName, "subsequent edit")
            XCTAssertEqual(try Data(contentsOf: f.original.appendingPathComponent("draft.txt")), draft)
            XCTAssertFalse(fm.fileExists(atPath: record(f.flow.id).path))
            XCTAssertThrowsError(try flows.restoreInterruptedProject(f.flow.id))
        }
    }

    func testOnlyCompletedPermanentRemovalClearsItsVerifiedRecordAfterRetry() throws {
        for legacy in [false, true] {
            let f = try deleted(legacy: legacy)
            let saved = try f.store.load()
            let journal = f.store.projectJournal
            let first = try XCTUnwrap(f.store.verifyRecycledProject(f.held, in: saved, restoring: false))
            XCTAssertThrowsError(try first.finish())
            // Interrupt after the permanent action renamed the payload.
            let partial = f.held.location.deletingLastPathComponent().appendingPathComponent("removing", isDirectory: true)
            try fm.moveItem(at: f.held.location, to: partial)
            let current = try XCTUnwrap(bin.contents(includeSizes: false).first)
            XCTAssertFalse(current.canRestore)
            XCTAssertTrue(try journal.pending(in: saved).isEmpty)
            XCTAssertThrowsError(try bin.restore(current.id))
            XCTAssertThrowsError(try first.finish())
            XCTAssertTrue(fm.fileExists(atPath: record(f.flow.id).path))
            let retried = try XCTUnwrap(f.store.verifyRecycledProject(current, in: saved, restoring: false))
            try bin.remove(current.id)
            try retried.finish()
            XCTAssertFalse(fm.fileExists(atPath: record(f.flow.id).path))
            XCTAssertTrue(try journal.pending(in: saved).isEmpty)
        }
    }

    func testBackupCanRejoinOnlyItsOwnCopiesWithoutOverwritingNewerState() throws {
        for legacy in [false, true] {
            let f = try deleted(legacy: legacy)
            var archive = try f.store.restore(from: f.backup)
            archive.projectFlows[0].title = "renamed after restoring"
            archive.projectFlows[0].paused = true
            archive.settings.userName = "new edit"
            try f.store.save(archive)
            let verified = try XCTUnwrap(f.store.verifyRecycledProject(f.held, in: archive, restoring: true))
            XCTAssertThrowsError(try verified.finish())
            try bin.restore(f.held.id)
            try verified.finish()
            XCTAssertFalse(fm.fileExists(atPath: record(f.flow.id).path))
            XCTAssertEqual(try Data(contentsOf: f.original.appendingPathComponent("draft.txt")), draft)
            let latest = try f.store.load()
            XCTAssertEqual(latest.projectFlows, archive.projectFlows)
            XCTAssertEqual(latest.rooms, archive.rooms)
            XCTAssertEqual(latest.settings.userName, "new edit")
            XCTAssertTrue(try f.store.projectJournal.pending(in: latest).isEmpty)
            let reopened = try SealedState(latest, root: data)
            XCTAssertTrue(coordinator(reopened).delete(f.flow.id))
            let next = try XCTUnwrap(bin.contents().first { $0.original.path == f.original.path })
            XCTAssertNotEqual(next.id, f.held.id)
            let nextRecord = try Data(contentsOf: record(f.flow.id))
            XCTAssertThrowsError(try verified.finish())
            XCTAssertEqual(try Data(contentsOf: record(f.flow.id)), nextRecord)
        }
    }

    func testBackupWithReusedNameMismatchedIdentityOrAmbiguousRoomCannotClaimCopies() throws {
        for legacy in [false, true] {
            let f = try deleted(legacy: legacy)
            let state = try f.store.restore(from: f.backup)
            let room = try XCTUnwrap(state.rooms.firstIndex { $0.id == f.room.id })
            let sealed = try Data(contentsOf: record(f.flow.id))
            let changes: [(inout SavedState) -> Void] = [
                { $0.projectFlows[0].id = UUID() },
                { $0.projectFlows[0].folder += "-different" },
                { $0.projectFlows[0].createdAt.addTimeInterval(1) },
                { $0.projectFlows[0].roomID = UUID() },
                { $0.rooms[room].projectID = UUID() },
                { $0.rooms[room].id = UUID() },
                { $0.rooms[room].readFolder += "-different" },
                { $0.rooms.remove(at: room) },
                { $0.rooms.append(f.room) },
                { $0.projectFlows.append(f.flow) },
                { $0.projectFlows.append(ProjectFlow(title: "Another", folder: f.flow.folder, members: [])) }
            ]
            for change in changes {
                var conflicting = state
                change(&conflicting)
                XCTAssertThrowsError(try f.store.verifyRecycledProject(f.held, in: conflicting, restoring: true))
            }
            XCTAssertEqual(try Data(contentsOf: record(f.flow.id)), sealed)
            XCTAssertEqual(try Data(contentsOf: f.held.location.appendingPathComponent("draft.txt")), draft)
            XCTAssertFalse(fm.fileExists(atPath: f.original.path))
        }
    }

    func testAnUnverifiedSlotCannotExposeAnotherProjectsCardOrAuthorizeDismissal() throws {
        let good = try deleted(legacy: true)
        let bad = try deleted()
        let saved = try good.store.load()
        let journal = good.store.projectJournal
        let damaged = bad.held.location.deletingLastPathComponent().appendingPathComponent("receipt.json")
        let bytes = try Data(contentsOf: damaged)
        try Data([0]).write(to: damaged)
        XCTAssertEqual(try bin.listing().items.map(\.id), [good.held.id])
        XCTAssertEqual(try bin.listing().unavailable.count, 1)
        let pending = try journal.pending(in: saved)
        XCTAssertFalse(pending.contains { $0.id == good.flow.id })
        XCTAssertFalse(pending.contains { $0.canDismiss || $0.copies != nil })
        XCTAssertTrue(fm.fileExists(atPath: record(bad.flow.id).path))
        let cleanup = try XCTUnwrap(good.store.verifyRecycledProject(good.held, in: saved, restoring: false))
        try bin.remove(good.held.id)
        try cleanup.finish()
        XCTAssertFalse(fm.fileExists(atPath: record(good.flow.id).path))
        XCTAssertEqual(try Data(contentsOf: damaged), Data([0]))
        let other = try Data(contentsOf: record(bad.flow.id))
        XCTAssertThrowsError(try journal.begin(bad.flow, room: bad.room))
        XCTAssertEqual(try Data(contentsOf: record(bad.flow.id)), other)
        try bytes.write(to: damaged)
        XCTAssertTrue(try journal.pending(in: saved).isEmpty)
    }

    func testATargetedDamagedReceiptThrowsInsteadOfAuthorizingProjectCleanup() throws {
        for legacy in [false, true] {
            let f = try deleted(legacy: legacy)
            let archive = try f.store.restore(from: f.backup)
            let sealed = try Data(contentsOf: record(f.flow.id))
            let cleanup = try XCTUnwrap(f.store.verifyRecycledProject(f.held, in: archive, restoring: false))
            let slot = f.held.location.deletingLastPathComponent()
            let ticket = slot.appendingPathComponent("receipt.json")
            let original = try Data(contentsOf: ticket)
            try Data([0]).write(to: ticket)
            // A UI listing can omit a broken entry. Only a targeted lookup
            // can prove the selected copy has actually gone away.
            XCTAssertTrue(try bin.listing().unavailable.contains { $0.path == slot.path })
            XCTAssertThrowsError(try bin.listing(ids: [f.held.id], includeSizes: false)) {
                XCTAssertEqual($0 as? WorkspaceRecycleBin.Failure, .unsafe)
            }
            XCTAssertThrowsError(try bin.contents(ids: [f.held.id], includeSizes: false))
            XCTAssertThrowsError(try cleanup.finish())
            XCTAssertThrowsError(try f.store.projectJournal.requireRestoredCopies(f.flow.id, in: archive)) {
                XCTAssertFalse($0 is ProjectCopiesInTrash, "The damaged receipt is not a restore offer.")
            }
            XCTAssertEqual(try Data(contentsOf: record(f.flow.id)), sealed)
            XCTAssertEqual(try Data(contentsOf: f.held.location.appendingPathComponent("draft.txt")), draft)
            try original.write(to: ticket)
            XCTAssertEqual(try bin.listing(ids: [f.held.id]).items.map(\.id), [f.held.id])
            XCTAssertThrowsError(try f.store.projectJournal.requireRestoredCopies(f.flow.id, in: archive)) {
                XCTAssertTrue($0 is ProjectCopiesInTrash)
            }
            try bin.remove(f.held.id)
            try cleanup.finish()
            XCTAssertTrue(try bin.listing(ids: [f.held.id]).items.isEmpty)
            XCTAssertNoThrow(try f.store.projectJournal.requireRestoredCopies(f.flow.id, in: archive))
        }
    }

    func testOnlyMatchingRestorableCopiesOfferTheSettingsRecoveryPath() throws {
        let f = try deleted()
        let archive = try f.store.restore(from: f.backup)
        let journal = f.store.projectJournal
        func blocked(_ state: SavedState, restorable: Bool, line: UInt = #line) {
            XCTAssertThrowsError(try journal.requireRestoredCopies(f.flow.id, in: state), line: line) {
                XCTAssertEqual($0 is ProjectCopiesInTrash, restorable, line: line)
            }
            XCTAssertThrowsError(try journal.begin(f.flow, room: f.room, in: state), line: line) {
                XCTAssertEqual($0 is ProjectCopiesInTrash, restorable, line: line)
            }
        }
        blocked(archive, restorable: true)
        var different = archive
        different.projectFlows[0].folder += "-changed"
        blocked(different, restorable: false)
        try fm.createDirectory(at: f.original, withIntermediateDirectories: false)
        blocked(archive, restorable: false)
        try fm.removeItem(at: f.original)
        let partial = f.held.location.deletingLastPathComponent().appendingPathComponent("removing", isDirectory: true)
        try fm.moveItem(at: f.held.location, to: partial)
        blocked(archive, restorable: false)
        XCTAssertEqual(try Data(contentsOf: partial.appendingPathComponent("draft.txt")), draft)
        XCTAssertTrue(fm.fileExists(atPath: record(f.flow.id).path))
    }

    func testTwoRecycledCopiesCannotOfferRestoreEvenWhenTheFirstMatches() throws {
        for legacy in [false, true] {
            let f = try deleted(legacy: legacy)
            let archive = try f.store.restore(from: f.backup)
            let journal = f.store.projectJournal
            let ticket = record(f.flow.id)
            let prior = try Data(contentsOf: ticket)
            let otherDraft = Data("second generation".utf8)
            // Simulate a second generation with the same project and original path.
            try journal.clear(f.flow.id)
            try fm.createDirectory(at: f.original, withIntermediateDirectories: false)
            try otherDraft.write(to: f.original.appendingPathComponent("draft.txt"))
            XCTAssertTrue(try journal.begin(f.flow, room: f.room, in: archive))
            let other = try bin.move(f.original)
            let pair = try bin.contents(includeSizes: false).filter { $0.original.path == f.original.path }
            XCTAssertEqual(pair.count, 2)
            let first = try XCTUnwrap(pair.first)
            let second = try XCTUnwrap(pair.last)
            // Bind the genuine sealed record to the first result even if the dates
            // tie. A mismatched first identity would mask a missing count check.
            if first.id == f.held.id { try prior.write(to: ticket) }
            let sealed = try Data(contentsOf: ticket)
            XCTAssertNotNil(try f.store.verifyRecycledProject(first, in: archive, restoring: true))
            func checkOffer(_ expected: Bool, line: UInt = #line) {
                XCTAssertThrowsError(try journal.requireRestoredCopies(f.flow.id, in: archive), line: line) {
                    XCTAssertEqual($0 is ProjectCopiesInTrash, expected, line: line)
                }
                XCTAssertThrowsError(try journal.begin(f.flow, room: f.room, in: archive), line: line) {
                    XCTAssertEqual($0 is ProjectCopiesInTrash, expected, line: line)
                }
            }
            checkOffer(false)
            XCTAssertEqual(try Data(contentsOf: ticket), sealed)
            XCTAssertEqual(try Data(contentsOf: f.held.location.appendingPathComponent("draft.txt")), draft)
            XCTAssertEqual(try Data(contentsOf: other.appendingPathComponent("draft.txt")), otherDraft)
            XCTAssertFalse(fm.fileExists(atPath: f.original.path))

            let parked = root.appendingPathComponent("parked-\(second.id)", isDirectory: true)
            try fm.moveItem(at: second.location.deletingLastPathComponent(), to: parked)
            checkOffer(true)
            XCTAssertEqual(try Data(contentsOf: ticket), sealed)
        }
    }

    func testSuccessfulEraseDoesNotRetireANewerSealedReceiptForTheSameProject() throws {
        let f = try deleted()
        let file = record(f.flow.id)
        let cleanup = try XCTUnwrap(f.store.verifyRecycledProject(f.held, in: f.store.load(), restoring: false))
        try bin.remove(f.held.id)
        let protector = BackupTestProtector()
        let original = try protector.open(Data(contentsOf: file))
        var decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        var flow = try XCTUnwrap(decoded["flow"] as? [String: Any])
        flow["title"] = "another receipt"
        decoded["flow"] = flow
        let replacement = try protector.seal(JSONSerialization.data(withJSONObject: decoded))
        try replacement.write(to: file)
        XCTAssertThrowsError(try cleanup.finish())
        XCTAssertEqual(try Data(contentsOf: file), replacement)
    }

    func testOnlyTheSelectedDataRootMayBeAJunctionDuringProjectRecovery() throws {
        let f = try deleted()
        let alias = root.appendingPathComponent("selected-data", isDirectory: true)
        try WindowsFileFixture.junction(at: alias, to: data)
        let store = try LocalStateStore(root: alias, protector: BackupTestProtector())
        let archive = try store.restore(from: f.backup)
        let selected = WorkspaceRecycleBin(root: alias)
        let item = try XCTUnwrap(selected.contents().first)
        let parent = data.appendingPathComponent("flows", isDirectory: true)
        let moved = root.appendingPathComponent("outside", isDirectory: true)
        try fm.moveItem(at: parent, to: moved)
        try WindowsFileFixture.junction(at: parent, to: moved)
        XCTAssertThrowsError(try store.verifyRecycledProject(item, in: archive, restoring: true))
        XCTAssertEqual(try Data(contentsOf: item.location.appendingPathComponent("draft.txt")), draft)
        try WorkspaceCopies().remove(parent)
        try fm.moveItem(at: moved, to: parent)
        let cleanup = try XCTUnwrap(store.verifyRecycledProject(item, in: archive, restoring: true))
        try selected.restore(item.id)
        try cleanup.finish()
        XCTAssertFalse(fm.fileExists(atPath: record(f.flow.id).path))
        XCTAssertEqual(try Data(contentsOf: f.original.appendingPathComponent("draft.txt")), draft)
    }

    func testStaleDismissalAndAnotherDeletionCannotDiscardTheOnlyRecoveryRecord() throws {
        let f = try deleted()
        let saved = try f.store.load()
        let journal = f.store.projectJournal
        let sealed = try Data(contentsOf: record(f.flow.id))
        try bin.restore(f.held.id)
        let aside = root.appendingPathComponent("aside", isDirectory: true)
        try fm.moveItem(at: f.original, to: aside)
        let previous = try XCTUnwrap(journal.pending(in: saved).first)
        XCTAssertTrue(previous.canDismiss)
        try fm.moveItem(at: aside, to: f.original)
        try bin.move(f.original)
        XCTAssertThrowsError(try journal.dismiss(previous, in: saved))
        XCTAssertThrowsError(try journal.begin(f.flow, room: f.room))
        XCTAssertEqual(try Data(contentsOf: record(f.flow.id)), sealed)
    }

    func testAReplacementFolderAndAConflictingProjectCannotClaimTheOriginal() throws {
        let f = try deleted()
        let saved = try f.store.load()
        let journal = f.store.projectJournal
        try fm.createDirectory(at: f.original, withIntermediateDirectories: false)
        let replacement = f.original.appendingPathComponent("draft.txt")
        try Data([9]).write(to: replacement)
        XCTAssertThrowsError(try journal.restoring(f.flow.id, into: saved))
        let conflict = try XCTUnwrap(journal.pending(in: saved).first)
        XCTAssertNil(conflict.copies)
        XCTAssertFalse(conflict.canDismiss)
        XCTAssertThrowsError(try bin.restore(f.held.id)) {
            XCTAssertEqual($0 as? WorkspaceRecycleBin.Failure, .occupied)
        }
        XCTAssertEqual(try Data(contentsOf: replacement), Data([9]))
        try bin.move(f.original)
        let other = try XCTUnwrap(bin.contents().first { $0.id != f.held.id })
        for restore in [true, false] {
            XCTAssertThrowsError(try f.store.verifyRecycledProject(other, in: saved, restoring: restore))
        }
        var current = saved
        current.projectFlows.append(f.flow)
        XCTAssertThrowsError(try f.store.verifyRecycledProject(f.held, in: current, restoring: true))
        current = saved
        current.rooms.append(f.room)
        XCTAssertThrowsError(try f.store.verifyRecycledProject(f.held, in: current, restoring: true))
        XCTAssertEqual(try Data(contentsOf: f.held.location.appendingPathComponent("draft.txt")), draft)
    }

    func testMissingCorruptAndOtherProjectReceiptsRefuseRestoreAndErase() throws {
        let first = try deleted()
        let second = try deleted()
        let saved = try first.store.load()
        let url = record(first.flow.id)
        let original = try Data(contentsOf: url)
        let other = try Data(contentsOf: record(second.flow.id))
        try fm.removeItem(at: url)
        for invalid in [nil, Data([1]), other] as [Data?] {
            if let invalid { try invalid.write(to: url) }
            for restore in [true, false] {
                XCTAssertThrowsError(try first.store.verifyRecycledProject(first.held, in: saved, restoring: restore))
            }
        }
        try original.write(to: url)
        try first.store.verifyRecycledProject(first.held, in: saved, restoring: true)
        XCTAssertEqual(try bin.contents().count, 2)
        XCTAssertEqual(try Data(contentsOf: record(second.flow.id)), other)
    }
}
#endif
