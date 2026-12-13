import Foundation
import XCTest
@testable import AIROOMCore

/// Quota waits that record what the project asked of them.
@MainActor
final class RecordingQuotaWaits: FlowQuotaWaiting {
    var unavailable: Set<MemberID> = []
    private(set) var cleared: [(UUID, Bool)] = []
    private(set) var waits: [(agent: MemberID, stage: String)] = []

    func clear(_ id: UUID, refreshingAccounts: Bool) { cleared.append((id, refreshingAccounts)) }
    func unavailableMembers(_ id: UUID) -> Set<MemberID> { unavailable }
    func recordWait(_ id: UUID, agent: MemberID, stage: String, message: String) { waits.append((agent, stage)) }
}

@MainActor
final class ProjectFlowCoordinatorTests: XCTestCase {
    private let plan = """
    {"rounds":[{"key":"one","title":"Fixture round","goal":"Update fixture"}],
     "tasks":[{"key":"edit","round":"one","title":"Edit the fixture","member":"codex",
               "goal":"Update the fixture","files":["sample.txt"]}]}
    """
    private lazy var activity = ActivityState()
    private var running: Bool {
        get { activity.flowRunning }
        set { activity.flowRunning = newValue }
    }
    private var progress: [String?] = []
    private var reports: [String?] = []
    private var posts: [(UUID, String)] = []
    private var trashed: [URL] = []
    private var beforeTrash: (() throws -> Void)?
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-flow-coordinator-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeCoordinator(_ state: SealedState, runner: ScriptedRunner,
                                 quotas: RecordingQuotaWaits) -> ProjectFlowCoordinator {
        ProjectFlowCoordinator(state: state, services: ProjectFlowServices(
            runner: runner, workspace: root, quotaWaits: quotas,
            activity: activity,
            post: { [unowned self] roomID, text, _ in posts.append((roomID, text)) },
            report: { [unowned self] in reports.append($0) },
            progress: { [unowned self] in progress.append($0) },
            moveToTrash: { [unowned self] url in
                try beforeTrash?()
                let aside = root.appendingPathComponent("trash/\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: aside.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: url, to: aside)
                trashed.append(url)
            }))
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), "Timed out waiting.", file: file, line: line)
    }

    private func makeSource() throws -> URL {
        let source = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("Original fixture".utf8).write(to: source.appendingPathComponent("sample.txt"))
        return source
    }

    func testAPlanRunsItsRoundInACopyAndWritesOnlyAfterAcceptance() async throws {
        let source = try makeSource()
        let state = try SealedState(SavedState(), root: root.appendingPathComponent("state", isDirectory: true))
        let runner = ScriptedRunner()
        runner.script = { [plan] request in
            if request.access == .stagedWrite {
                try Data("Changed in a task copy".utf8).write(to: URL(fileURLWithPath: request.settings.workspacePath)
                    .appendingPathComponent("sample.txt"))
                return "Updated the fixture."
            }
            return request.agent == .claude && request.prompt.contains("Fixture project") && request.access == .readFiles
                && !request.prompt.contains("Updated the fixture.") ? plan : "FIXTURE-REPORT"
        }
        let quotas = RecordingQuotaWaits()
        let flows = makeCoordinator(state, runner: runner, quotas: quotas)

        let id = try XCTUnwrap(flows.create(title: "Fixture project", folder: source.path, members: [.claude, .codex],
                                            reviewLevel: .standard))
        let roomID = try XCTUnwrap(state.archive.projectFlows.first?.roomID)
        flows.say(id, text: "  Read the brief.  ")
        XCTAssertEqual(posts.map(\.1), ["Read the brief."])
        XCTAssertEqual(posts.first?.0, roomID)

        flows.chooseLead(id, agent: .claude)
        try await waitUntil { !running }
        XCTAssertEqual(state.archive.projectFlows.first?.step, .plan)

        flows.confirmPlan(id, reviewLevel: .standard)
        XCTAssertEqual(quotas.cleared.map(\.1), [false])
        try await waitUntil { !running && state.archive.projectFlows.first?.step == .acceptance }
        XCTAssertEqual(state.archive.projectFlows.first?.plan?.tasks.first?.status, .done)
        XCTAssertEqual(flows.roundChanges(id).map(\.path), ["sample.txt"])
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("sample.txt"), encoding: .utf8), "Original fixture")
        XCTAssertEqual(progress.last, .some(nil))

        flows.acceptRound(id)
        try await waitUntil { !running && state.archive.projectFlows.first?.step == .completed }
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("sample.txt"), encoding: .utf8), "Changed in a task copy")
        XCTAssertEqual(runner.requests.last?.access, .readOnly)
        XCTAssertFalse(state.archive.projectFlows.first?.completionReport.isEmpty ?? true)
    }

    func testCreatingNeedsAFolderAndTwoEnabledMembers() throws {
        let source = try makeSource()
        let state = try SealedState(SavedState(), root: root.appendingPathComponent("state", isDirectory: true))
        let flows = makeCoordinator(state, runner: ScriptedRunner(), quotas: RecordingQuotaWaits())
        XCTAssertNil(flows.create(title: "", folder: root.appendingPathComponent("missing").path,
                                  members: [.claude, .codex], reviewLevel: .standard))
        XCTAssertNil(flows.create(title: "", folder: source.path, members: [.claude], reviewLevel: .standard))
        XCTAssertEqual(reports.count, 2)
        XCTAssertTrue(state.archive.projectFlows.isEmpty)

        let id = try XCTUnwrap(flows.create(title: "", folder: source.path, members: [.claude, .codex], reviewLevel: .fast))
        XCTAssertEqual(state.archive.projectFlows.first?.title, "project")
        running = true
        XCTAssertFalse(flows.canDelete)
        XCTAssertFalse(flows.delete(id))
        running = false
        XCTAssertTrue(flows.canDelete)
        XCTAssertTrue(flows.delete(id))
        XCTAssertTrue(state.archive.projectFlows.isEmpty)
        XCTAssertFalse(state.archive.rooms.contains { $0.projectID == id })
        XCTAssertTrue(trashed.isEmpty, "No copies were made, so nothing goes to the Trash.")
    }

    private func makeDeletionFixture() throws -> (SealedState, LocalStateStore, ProjectFlowCoordinator, UUID, URL) {
        let source = try makeSource()
        let stateRoot = root.appendingPathComponent("state", isDirectory: true)
        let state = try SealedState(SavedState(), root: stateRoot)
        let store = try XCTUnwrap(state.persistence)
        let flows = makeCoordinator(state, runner: ScriptedRunner(), quotas: RecordingQuotaWaits())
        let id = try XCTUnwrap(flows.create(title: "Keep", folder: source.path, members: [.claude, .codex], reviewLevel: .standard))
        let copies = stateRoot.appendingPathComponent("flows/\(id.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
        let work = copies.appendingPathComponent("draft.txt")
        try Data("Unaccepted work".utf8).write(to: work)
        try store.save(state.archive)
        return (state, store, flows, id, work)
    }

    func testRecoveryBeforeTrashReopensOnlyTheDeletedProject() throws {
        let (state, store, _, id, work) = try makeDeletionFixture()
        let flow = try XCTUnwrap(state.archive.projectFlows.first)
        let room = try XCTUnwrap(state.archive.rooms.first { $0.id == flow.roomID })
        XCTAssertTrue(try store.projectJournal.begin(flow, room: room))
        XCTAssertTrue(try store.projectJournal.pending(in: state.archive).isEmpty)
        var deleted = state.archive
        deleted.projectFlows.removeAll { $0.id == id }
        deleted.rooms.removeAll { $0.id == room.id }
        try store.save(deleted)
        let reopened = try SealedState(store.load(), root: store.root)
        reopened.archive.settings.userName = "more recent"
        let recovery = makeCoordinator(reopened, runner: ScriptedRunner(), quotas: RecordingQuotaWaits())
        XCTAssertEqual(try recovery.interruptedProjects().map(\.id), [id])
        try recovery.restoreInterruptedProject(id)
        let disk = try store.load()
        XCTAssertTrue(disk.projectFlows.contains { $0.id == id && $0.paused })
        XCTAssertTrue(disk.rooms.contains(room))
        XCTAssertEqual(disk.settings.userName, "more recent")
        XCTAssertEqual(try Data(contentsOf: work), Data("Unaccepted work".utf8))
        XCTAssertThrowsError(try recovery.restoreInterruptedProject(id))
        XCTAssertTrue(try recovery.interruptedProjects().isEmpty)
        XCTAssertTrue(trashed.isEmpty)
    }

    func testAfterTrashRequiresTheOriginalDirectoryAndNeverMovesTwice() throws {
        let (_, store, flows, id, work) = try makeDeletionFixture()
        let fm = FileManager.default
        var pending: (URL, Data)?
        beforeTrash = {
            let receipt = try XCTUnwrap(try fm.contentsOfDirectory(at: store.root, includingPropertiesForKeys: nil)
                .first { $0.lastPathComponent.hasPrefix(".pending-project-") })
            pending = (receipt, try Data(contentsOf: receipt))
        }
        XCTAssertTrue(flows.delete(id))
        let (file, bytes) = try XCTUnwrap(pending)
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        // Recreate the instant after the move and before the journal was cleared.
        try bytes.write(to: file)
        let reopened = try SealedState(store.load(), root: store.root)
        let recovery = makeCoordinator(reopened, runner: ScriptedRunner(), quotas: RecordingQuotaWaits())
        let item = try XCTUnwrap(try recovery.interruptedProjects().first)
        XCTAssertNil(item.copies)
        let target = work.deletingLastPathComponent()
        let original = try XCTUnwrap(try fm.contentsOfDirectory(at: root.appendingPathComponent("trash"),
                                                               includingPropertiesForKeys: nil).first)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        try Data([99]).write(to: work)
        XCTAssertThrowsError(try recovery.restoreInterruptedProject(id))
        XCTAssertEqual(try Data(contentsOf: work), Data([99]))
        try fm.moveItem(at: target, to: root.appendingPathComponent("unrelated"))
        try fm.createSymbolicLink(at: target, withDestinationURL: original)
        XCTAssertThrowsError(try recovery.restoreInterruptedProject(id))
        try fm.removeItem(at: target)
        try fm.moveItem(at: original, to: target)
        try recovery.restoreInterruptedProject(id)
        XCTAssertEqual(try Data(contentsOf: work), Data("Unaccepted work".utf8))
        XCTAssertEqual(try store.load().projectFlows.map(\.id), [id])
        XCTAssertEqual(trashed.count, 1)
    }

    func testDeleteRequiresWritableStorageBeforeMovingAnyCopies() throws {
        let (state, store, flows, id, work) = try makeDeletionFixture()
        let original = state.archive
        state.storageAvailable = false
        XCTAssertFalse(flows.canDelete)
        XCTAssertFalse(flows.delete(id))
        XCTAssertEqual(state.archive, original)
        XCTAssertEqual(try store.load().projectFlows.map(\.id), [id])
        XCTAssertEqual(try Data(contentsOf: work), Data("Unaccepted work".utf8))
        XCTAssertTrue(trashed.isEmpty)
    }

    // A nonempty directory at the state file's location prevents atomic replacement.
    private func blockWrites(in stateRoot: URL) throws {
        let file = stateRoot.appendingPathComponent("state.aesgcm")
        let saved = stateRoot.appendingPathComponent("saved")
        try FileManager.default.moveItem(at: file, to: saved)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        try Data("block".utf8).write(to: file.appendingPathComponent("block"))
    }

    func testDeleteKeepsTheProjectAndCopiesWhenSavingFails() throws {
        let (state, store, flows, id, work) = try makeDeletionFixture()
        try blockWrites(in: store.root)
        XCTAssertTrue(flows.canDelete)
        XCTAssertFalse(flows.delete(id))
        XCTAssertEqual(state.archive.projectFlows.map(\.id), [id])
        XCTAssertTrue(state.archive.rooms.contains { $0.projectID == id })
        XCTAssertEqual(try Data(contentsOf: work), Data("Unaccepted work".utf8))
        XCTAssertTrue(trashed.isEmpty)
    }

    func testDeleteKeepsTheRecordWhenTheCopiesCannotBeInspected() throws {
        let (state, store, flows, id, work) = try makeDeletionFixture()
        let parent = store.root.appendingPathComponent("flows")
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: parent.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path) }
        XCTAssertFalse(flows.delete(id))
        XCTAssertEqual(state.archive.projectFlows.map(\.id), [id])
        XCTAssertEqual(try store.load().projectFlows.map(\.id), [id])
        XCTAssertTrue(trashed.isEmpty)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
        XCTAssertEqual(try Data(contentsOf: work), Data("Unaccepted work".utf8))
    }

    func testDeleteWarnsWithCopyLocationIfMovingAndRestoringTheRecordBothFail() throws {
        let (state, store, flows, id, work) = try makeDeletionFixture()
        let original = state.archive
        beforeTrash = { [unowned self] in
            try blockWrites(in: store.root)
            throw CocoaError(.fileWriteNoPermission)
        }
        XCTAssertFalse(flows.delete(id))
        XCTAssertEqual(state.archive, original)
        XCTAssertEqual(try Data(contentsOf: work), Data("Unaccepted work".utf8))
        let warning = try XCTUnwrap(reports.last ?? nil)
        XCTAssertTrue(warning.contains("請勿結束 App"))
        XCTAssertTrue(warning.contains(work.deletingLastPathComponent().path))
    }

    func testDeletingMovesTheCopiesToTheTrashInsteadOfErasingThem() throws {
        let source = try makeSource()
        let stateRoot = root.appendingPathComponent("state", isDirectory: true)
        let state = try SealedState(SavedState(), root: stateRoot)
        let flows = makeCoordinator(state, runner: ScriptedRunner(), quotas: RecordingQuotaWaits())
        let id = try XCTUnwrap(flows.create(title: "Copies", folder: source.path, members: [.claude, .codex], reviewLevel: .standard))
        let copies = stateRoot.appendingPathComponent("flows/\(id.uuidString)", isDirectory: true)
        let work = copies.appendingPathComponent("tasks/unaccepted", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try Data("Unaccepted work".utf8).write(to: work.appendingPathComponent("sample.txt"))
        let store = try XCTUnwrap(state.persistence)
        try store.save(state.archive)
        beforeTrash = {
            XCTAssertTrue(try store.load().projectFlows.isEmpty)
            XCTAssertFalse(try store.load().rooms.contains { $0.projectID == id })
            XCTAssertEqual(state.archive.projectFlows.map(\.id), [id])
            XCTAssertTrue(state.archive.rooms.contains { $0.projectID == id })
        }

        XCTAssertTrue(flows.delete(id))
        XCTAssertTrue(try store.load().projectFlows.isEmpty)
        XCTAssertFalse(try store.load().rooms.contains { $0.projectID == id })
        XCTAssertEqual(trashed.map(\.standardizedFileURL), [copies.standardizedFileURL])
        XCTAssertFalse(FileManager.default.fileExists(atPath: copies.path))
        let aside = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("trash"), includingPropertiesForKeys: nil)
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(aside.first).appendingPathComponent("tasks/unaccepted/sample.txt"), encoding: .utf8),
                       "Unaccepted work")
        XCTAssertTrue(state.archive.projectFlows.isEmpty)
    }

    func testAFailedMoveToTheTrashKeepsTheProjectAndItsCopies() throws {
        let (state, store, flows, id, work) = try makeDeletionFixture()
        let roomID = try XCTUnwrap(state.archive.projectFlows.first?.roomID)
        beforeTrash = { throw CocoaError(.fileWriteNoPermission) }
        reports.removeAll()

        XCTAssertFalse(flows.delete(id))
        XCTAssertEqual(try store.load().projectFlows.map(\.id), [id])
        XCTAssertTrue(try store.load().rooms.contains { $0.id == roomID })
        XCTAssertEqual(state.archive.projectFlows.map(\.id), [id])
        XCTAssertTrue(state.archive.rooms.contains { $0.id == roomID })
        XCTAssertEqual(try Data(contentsOf: work), Data("Unaccepted work".utf8))
        XCTAssertEqual(reports.count, 1)
        XCTAssertTrue(reports.first??.hasPrefix("專案副本沒有移到垃圾桶") ?? false)
    }

    func testAQuotaFailureRecordsAWaitAndPausesTheProject() async throws {
        let source = try makeSource()
        let state = try SealedState(SavedState(), root: root.appendingPathComponent("state", isDirectory: true))
        let runner = ScriptedRunner()
        runner.script = { _ in throw NativeCLIError.processFailed("You've hit your usage limit.") }
        let quotas = RecordingQuotaWaits()
        let flows = makeCoordinator(state, runner: runner, quotas: quotas)
        let id = try XCTUnwrap(flows.create(title: "Quota", folder: source.path, members: [.claude, .codex], reviewLevel: .standard))

        flows.chooseLead(id, agent: .codex)
        try await waitUntil { !running }
        XCTAssertEqual(quotas.waits.map(\.agent), [.codex])
        XCTAssertEqual(state.archive.projectFlows.first?.paused, true)
        XCTAssertEqual(state.archive.projectFlows.first?.step, .leader)
    }

    func testADisputedReviewIsRuledByTheLeadAndTheTaskGoesOn() async throws {
        let source = try makeSource()
        let third = MemberID(rawValue: "m-th0001")
        var saved = SavedState()
        saved.members.append(MemberCard(agent: third, executor: .claude))
        let state = try SealedState(saved, root: root.appendingPathComponent("state", isDirectory: true))
        let reviews = Counter(), leadReads = Counter()
        let runner = ScriptedRunner()
        runner.script = { [plan] request in
            if request.prompt.contains("逐條裁定") {
                return #"{"rulings":[{"finding":"f1","verdict":"author","reason":"The brief asks for no header."}]}"#
            }
            if request.access == .stagedWrite {
                guard request.prompt.contains("Add a header line") else {
                    try Data("Changed in a task copy".utf8).write(to: URL(fileURLWithPath: request.settings.workspacePath)
                        .appendingPathComponent("sample.txt"))
                    return "Updated the fixture."
                }
                return "Left it as is.\nAIROOM_DISPUTES: {\"disputes\":[{\"finding\":\"f1\",\"reason\":\"No header was asked for.\"}]}"
            }
            if request.agent == third {
                return reviews.next() == 1
                    ? #"{"verdict":"fail","summary":"Needs a header","findings":[{"severity":"should-fix","location":"sample.txt","request":"Add a header line"}]}"#
                    : #"{"verdict":"pass","summary":"Fine"}"#
            }
            return request.access == .readFiles && leadReads.next() == 1 ? plan : "FIXTURE-REPORT"
        }
        let flows = makeCoordinator(state, runner: runner, quotas: RecordingQuotaWaits())
        var rulingsSeen: [[UUID: MemberID]] = []
        flows.onLeadRulingsChange = { rulingsSeen.append($0) }
        let id = try XCTUnwrap(flows.create(title: "Fixture project", folder: source.path, members: [.claude, .codex, third],
                                            reviewLevel: .deep))
        flows.chooseLead(id, agent: .claude)
        try await waitUntil { !running }
        flows.confirmPlan(id, reviewLevel: .deep)
        try await waitUntil { !running && state.archive.projectFlows.first?.step == .acceptance }

        let task = try XCTUnwrap(state.archive.projectFlows.first?.plan?.tasks.first)
        XCTAssertEqual(task.status, .done)
        XCTAssertEqual(task.reviewer, third)
        XCTAssertEqual(task.rulings.map(\.verdict), [.author])
        XCTAssertEqual(task.rulings.first?.judge, .claude)
        XCTAssertEqual(task.returns, 0, "a ruling for the author gives the return back")
        XCTAssertEqual(reviews.count, 2)
        XCTAssertEqual(rulingsSeen.first, [task.id: .claude])
        XCTAssertTrue(flows.leadRulings.isEmpty)
        let room = try XCTUnwrap(state.archive.rooms.first { $0.projectID == id })
        XCTAssertTrue(room.entries.contains { $0.agent == .claude && $0.body.contains("【裁定") && $0.body.contains("The brief asks for no header.") },
                      "the lead's ruling is recorded in the meeting room")
        XCTAssertEqual(flows.roundChanges(id).map(\.path), ["sample.txt"])
    }
}

/// A thread-safe count of calls, for scripted runners.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func next() -> Int { lock.withLock { value += 1; return value } }
}
