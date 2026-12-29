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
        let original: URL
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
        XCTAssertTrue(projects.delete(id))
        XCTAssertFalse(fm.fileExists(atPath: original.path))
        XCTAssertTrue(fm.fileExists(atPath: record(id).path))
        let held = try XCTUnwrap(bin.contents().first { $0.original.path == original.path })
        XCTAssertEqual(try Data(contentsOf: held.location.appendingPathComponent("draft.txt")), draft)
        return Fixture(store: store, flow: flow, room: room, original: original, held: held)
    }

    func testReopenFromTrashThenRecoverBothLegacyAndReservedProjectsAfterRestart() throws {
        for legacy in [false, true] {
            let f = try deleted(legacy: legacy)
            let state = try SealedState(f.store.load(), root: data)
            let flows = coordinator(state)
            XCTAssertTrue(try flows.interruptedProjects().isEmpty)
            XCTAssertThrowsError(try flows.restoreInterruptedProject(f.flow.id))
            try f.store.verifyRecycledProject(f.held, in: state.archive, restoring: true)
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

    func testOnlyFinishedPermanentRemovalMakesTheRecordDismissible() throws {
        let f = try deleted()
        let saved = try f.store.load()
        let journal = f.store.projectJournal
        // Simulate interruption after the permanent action renamed the payload.
        let partial = f.held.location.deletingLastPathComponent().appendingPathComponent("removing", isDirectory: true)
        try fm.moveItem(at: f.held.location, to: partial)
        let current = try XCTUnwrap(bin.contents(includeSizes: false).first)
        XCTAssertFalse(current.canRestore)
        XCTAssertTrue(try journal.pending(in: saved).isEmpty)
        XCTAssertThrowsError(try bin.restore(current.id))
        try f.store.verifyRecycledProject(current, in: saved, restoring: false)
        try bin.remove(current.id)
        let gone = try XCTUnwrap(journal.pending(in: saved).first)
        XCTAssertTrue(gone.canDismiss)
        XCTAssertNil(gone.copies)
        try journal.dismiss(gone, in: saved)
        XCTAssertFalse(fm.fileExists(atPath: record(f.flow.id).path))
        XCTAssertTrue(try journal.pending(in: saved).isEmpty)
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
