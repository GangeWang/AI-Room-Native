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
    private var progress: [ProjectProgress?] = []
    private var reports: [ProjectReport?] = []
    private var notices: [ProjectNotice] = []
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
            post: { [unowned self] roomID, text, _ in
                posts.append((roomID, text))
                return true
            },
            report: { [unowned self] in reports.append($0) },
            progress: { [unowned self] in progress.append($0) },
            notify: { [unowned self] in notices.append($0) },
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

    func testTaskEditsRejectMissingOrOverlongInputWithoutStoringAPrefix() throws {
        var project = ProjectFlow(title: "Project", folder: root.path, members: [.claude, .codex])
        project.step = .executing
        let round = FlowRound(key: "one", title: "First", goal: "Test")
        project.plan = FlowPlan(objective: "Plan", scope: "Test", deliverables: [], acceptance: [],
                               rounds: [round], tasks: [])
        let state = try SealedState(SavedState(projectFlows: [project]), root: root)
        let engine = makeCoordinator(state, runner: ScriptedRunner(), quotas: RecordingQuotaWaits())
        let unit = "👩‍💻"
        let goal = String(repeating: unit, count: 4_000)
        let note = String(repeating: unit, count: 2_000)
        XCTAssertFalse(engine.supplementTask(project.id, member: .codex, text: "No task"))
        XCTAssertFalse(engine.addTask(project.id, member: .codex, goal: "  "))
        XCTAssertFalse(engine.addTask(project.id, member: .codex, goal: goal + unit))
        XCTAssertEqual(state.saves, 0)
        XCTAssertTrue(engine.addTask(project.id, member: .codex, goal: goal))
        XCTAssertFalse(engine.supplementTask(project.id, member: .codex, text: " "))
        XCTAssertFalse(engine.supplementTask(project.id, member: .codex, text: note + unit))
        XCTAssertTrue(engine.supplementTask(project.id, member: .codex, text: note))
        let tasks = try XCTUnwrap(state.archive.projectFlows[0].plan?.tasks)
        XCTAssertTrue(tasks.map(\.goal) == [goal], "Only the 4,000-character task may be recorded")
        XCTAssertTrue(tasks.map(\.supplements) == [[note]], "Only the 2,000-character supplement may be recorded")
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
        XCTAssertTrue(flows.say(id, text: "  Read the brief.  "))
        XCTAssertEqual(posts.map(\.1), ["Read the brief."])
        XCTAssertEqual(posts.first?.0, roomID)

        flows.chooseLead(id, agent: .claude)
        try await waitUntil { !running }
        XCTAssertEqual(state.archive.projectFlows.first?.step, .plan)

        flows.confirmPlan(id, reviewLevel: .standard)
        XCTAssertEqual(quotas.cleared.map(\.1), [false])
        try await waitUntil { !running && state.archive.projectFlows.first?.step == .acceptance }
        XCTAssertEqual(state.archive.projectFlows.first?.plan?.tasks.first?.status, .done)
        XCTAssertEqual(try flows.roundChanges(id).map(\.path), ["sample.txt"])
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("sample.txt"), encoding: .utf8), "Original fixture")
        XCTAssertEqual(progress.last, .some(nil))

        flows.acceptRound(id)
        try await waitUntil { !running && state.archive.projectFlows.first?.step == .completed }
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("sample.txt"), encoding: .utf8), "Changed in a task copy")
        XCTAssertEqual(runner.requests.last?.access, .readOnly)
        XCTAssertFalse(state.archive.projectFlows.first?.completionReport.isEmpty ?? true)

        let lead = state.archive.memberName(.claude)
        let worker = state.archive.memberName(.codex)
        let task = try XCTUnwrap(state.archive.projectFlows.first?.plan?.tasks.first)
        XCTAssertEqual(progress.compactMap { event -> ProjectStage? in
            guard case .stage(let stage) = event else { return nil }
            return stage
        }, [.planning(lead: lead), .runningRound(1), .reporting(lead: lead), .summarizing(lead: lead)])
        XCTAssertTrue(progress.contains(.tasks([task.id: .working(member: worker, task: "Edit the fixture")])))
        XCTAssertEqual(progress.last, .some(nil))
        XCTAssertEqual(notices, [.planReady(project: "Fixture project"),
                                 .awaitingAcceptance(project: "Fixture project", round: "Fixture round"),
                                 .completed(project: "Fixture project")])
    }

    func testReturningARoundRecordsTheOpinionAndAddsAFixTask() async throws {
        let source = try makeSource()
        let state = try SealedState(SavedState(), root: root.appendingPathComponent("state", isDirectory: true))
        let runner = ScriptedRunner()
        let leadReads = Counter()
        runner.script = { [plan] request in
            request.access == .readFiles && request.agent == .claude && leadReads.next() == 1 ? plan : "FIXTURE-REPORT"
        }
        let flows = makeCoordinator(state, runner: runner, quotas: RecordingQuotaWaits())
        let id = try XCTUnwrap(flows.create(title: "Fixture project", folder: source.path, members: [.claude, .codex], reviewLevel: .fast))
        flows.chooseLead(id, agent: .claude)
        try await waitUntil { !running }
        flows.confirmPlan(id, reviewLevel: .fast)
        try await waitUntil { !running && state.archive.projectFlows.first?.step == .acceptance }

        flows.returnRound(id, opinion: "Add the tea list")
        let room = try XCTUnwrap(state.archive.rooms.first { $0.projectID == id })
        XCTAssertEqual(room.title, "專案：Fixture project")
        XCTAssertEqual(room.entries.last?.body, "【驗收 · Fixture round】駁回：Add the tea list")
        let fix = try XCTUnwrap(state.archive.projectFlows.first?.plan?.tasks.last)
        XCTAssertEqual(fix.title, "依驗收意見修正")
        XCTAssertEqual(fix.member, .codex)
        XCTAssertEqual(fix.goal, "Add the tea list")
        try await waitUntil { !running && state.archive.projectFlows.first?.step == .acceptance }
    }

    func testCreatingNeedsAFolderAndTwoEnabledMembers() throws {
        let source = try makeSource()
        let state = try SealedState(SavedState(), root: root.appendingPathComponent("state", isDirectory: true))
        let flows = makeCoordinator(state, runner: ScriptedRunner(), quotas: RecordingQuotaWaits())
        XCTAssertNil(flows.create(title: "", folder: root.appendingPathComponent("missing").path,
                                  members: [.claude, .codex], reviewLevel: .standard))
        XCTAssertNil(flows.create(title: "", folder: source.path, members: [.claude], reviewLevel: .standard))
        XCTAssertEqual(reports.count, 2)
        guard case .missingFolder? = reports.first ?? nil,
              case .tooFewMembers? = reports.last ?? nil else { return XCTFail("Wrong project creation rejection") }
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
        let rows = try recovery.interruptedProjects()
        XCTAssertEqual(rows.map(\.id), [id])
        let recoverable = try XCTUnwrap(rows.first)
        XCTAssertFalse(recoverable.canDismiss)
        XCTAssertThrowsError(try recovery.dismissInterruptedProject(recoverable))
        try recovery.restoreInterruptedProject(id)
        let disk = try store.load()
        XCTAssertTrue(disk.projectFlows.contains { $0.id == id && $0.paused })
        XCTAssertTrue(disk.rooms.contains(room))
        XCTAssertEqual(disk.settings.userName, "more recent")
        XCTAssertEqual(reopened.archive.projectFlows, disk.projectFlows, "shown at once, and kept by the next save")
        XCTAssertEqual(reopened.archive.rooms, disk.rooms)
        XCTAssertEqual(try Data(contentsOf: work), Data("Unaccepted work".utf8))
        XCTAssertThrowsError(try recovery.restoreInterruptedProject(id))
        XCTAssertTrue(try recovery.interruptedProjects().isEmpty)
        XCTAssertTrue(trashed.isEmpty)
    }

    private struct PendingDeletion {
        let state: SealedState
        let store: LocalStateStore
        let recovery: ProjectFlowCoordinator
        let item: InterruptedProject
        let flow: ProjectFlow
        let file: URL
        let work: URL
    }

    private func afterTrash() throws -> PendingDeletion {
        let (state, store, flows, id, work) = try makeDeletionFixture()
        let flow = try XCTUnwrap(state.archive.projectFlows.first)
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
        XCTAssertEqual(item.id, id)
        XCTAssertNil(item.copies)
        XCTAssertTrue(item.canDismiss)
        return PendingDeletion(state: reopened, store: store, recovery: recovery, item: item,
                               flow: flow, file: file, work: work)
    }

    func testDismissingOnlyClearsTheConfirmedReceiptAndLeavesTrashAndArchiveUntouched() throws {
        let pending = try afterTrash()
        let journal = pending.store.projectJournal
        let fm = FileManager.default
        var other = pending.flow
        other.id = UUID() // Two records with the same title.
        let folder = try WorkspacePaths.project(pending.store.root, other.id, create: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        XCTAssertTrue(try journal.begin(other, room: nil))
        let disk = pending.store.root.appendingPathComponent("state.aesgcm")
        let stateBytes = try Data(contentsOf: disk)
        let archive = pending.state.archive
        let trash = root.appendingPathComponent("trash")
        let moved = try XCTUnwrap(try fm.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil).first)
        let source = URL(fileURLWithPath: pending.flow.folder).appendingPathComponent("sample.txt")
        let sourceBytes = try Data(contentsOf: source)
        XCTAssertEqual(try pending.recovery.interruptedProjects().count, 2)
        try pending.recovery.dismissInterruptedProject(pending.item)
        XCTAssertFalse(fm.fileExists(atPath: pending.file.path))
        XCTAssertFalse(fm.fileExists(atPath: pending.work.deletingLastPathComponent().path))
        XCTAssertEqual(try pending.recovery.interruptedProjects().map(\.id), [other.id])
        XCTAssertEqual(try journal.verifiedCopies(other.id), folder)
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent("draft.txt")), Data("Unaccepted work".utf8))
        XCTAssertEqual(try Data(contentsOf: source), sourceBytes)
        XCTAssertEqual(try Data(contentsOf: disk), stateBytes)
        XCTAssertEqual(pending.state.archive, archive)
        XCTAssertEqual(trashed.count, 1)
    }

    func testDismissAfterAnotherActionClearedTheReceiptSucceedsWithoutWriting() throws {
        let pending = try afterTrash()
        let file = pending.store.root.appendingPathComponent("state.aesgcm")
        let original = try Data(contentsOf: file)
        try pending.store.projectJournal.clear(pending.item.id)
        try pending.recovery.dismissInterruptedProject(pending.item)
        XCTAssertTrue(try pending.recovery.interruptedProjects().isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(trashed.count, 1)
    }

    func testDismissDoesNotMistakeAnUnreadableReceiptForAMissingOne() throws {
        let pending = try afterTrash()
        let original = try Data(contentsOf: pending.file)
        final class RefusingProtector: StateProtector {
            var attempts = 0
            func seal(_ plaintext: Data) throws -> Data { throw StateProtectionError.encryptionUnavailable }
            func open(_ ciphertext: Data) throws -> Data {
                attempts += 1
                // The key is missing, but the receipt still exists.
                throw CocoaError(.fileNoSuchFile)
            }
        }
        let protector = RefusingProtector()
        let unavailable = ProjectDeletionJournal(root: pending.store.root, protector: protector, write: { _, _ in
            XCTFail("Dismissing a receipt should never write to the store.")
        })
        XCTAssertThrowsError(try unavailable.dismiss(pending.item, in: pending.state.archive)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileNoSuchFile)
        }
        XCTAssertEqual(protector.attempts, 1)
        XCTAssertEqual(try Data(contentsOf: pending.file), original)
        XCTAssertEqual(try pending.recovery.interruptedProjects(), [pending.item])
    }

    func testDismissDuringAProjectReportsBusyAndCanBeRetriedWhenIdle() throws {
        let pending = try afterTrash()
        running = true
        XCTAssertThrowsError(try pending.recovery.dismissInterruptedProject(pending.item)) { error in
            XCTAssertEqual(error as? ProjectDismissalError, .projectRunning)
        }
        XCTAssertEqual(try pending.recovery.interruptedProjects(), [pending.item])
        running = false
        try pending.recovery.dismissInterruptedProject(pending.item)
        XCTAssertTrue(try pending.recovery.interruptedProjects().isEmpty)
    }

    func testDismissRechecksActivityStorageAndProjectMembership() throws {
        let pending = try afterTrash()
        running = true
        XCTAssertThrowsError(try pending.recovery.dismissInterruptedProject(pending.item))
        running = false
        pending.state.storageAvailable = false
        XCTAssertThrowsError(try pending.recovery.dismissInterruptedProject(pending.item)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteNoPermission)
        }
        pending.state.storageAvailable = true
        pending.state.archive.projectFlows.append(pending.flow)
        XCTAssertThrowsError(try pending.recovery.dismissInterruptedProject(pending.item))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pending.file.path))
    }

    func testDismissRejectsAReplacementReceiptEvenForTheSameIDAndTitle() throws {
        let pending = try afterTrash()
        let folder = pending.work.deletingLastPathComponent()
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        XCTAssertTrue(try pending.store.projectJournal.begin(pending.flow, room: nil))
        try fm.moveItem(at: folder, to: root.appendingPathComponent("replacement"))
        let replacement = try XCTUnwrap(try pending.recovery.interruptedProjects().first)
        XCTAssertTrue(replacement.canDismiss)
        XCTAssertThrowsError(try pending.recovery.dismissInterruptedProject(pending.item))
        XCTAssertEqual(try pending.recovery.interruptedProjects(), [replacement])
        try pending.recovery.dismissInterruptedProject(replacement)
    }

    func testFailedDismissReportsTheWriteErrorAndCanBeRetried() throws {
        let pending = try afterTrash()
        do {
            #if os(Windows)
            // Keep the receipt readable but deny deletion until the retry.
            let release = try WindowsFileFixture.denyDeletion(of: pending.file)
            defer { release() }
            #else
            let fm = FileManager.default
            let path = pending.store.root.path
            try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path)
            defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }
            #endif
            XCTAssertThrowsError(try pending.recovery.dismissInterruptedProject(pending.item)) { error in
                #if os(Windows)
                XCTAssertEqual((error as NSError).domain, "Win32")
                XCTAssertEqual((error as NSError).code, WindowsFileFixture.sharingViolation)
                #else
                XCTAssertEqual((error as? POSIXError)?.code, .EACCES)
                #endif
            }
            XCTAssertEqual(try pending.recovery.interruptedProjects(), [pending.item])
        }
        try pending.recovery.dismissInterruptedProject(pending.item)
        XCTAssertTrue(try pending.recovery.interruptedProjects().isEmpty)
    }

    func testAfterTrashRequiresTheOriginalDirectoryAndNeverMovesTwice() throws {
        let pending = try afterTrash()
        let (recovery, id, work, store) = (pending.recovery, pending.item.id, pending.work, pending.store)
        let fm = FileManager.default
        let target = work.deletingLastPathComponent()
        let original = try XCTUnwrap(try fm.contentsOfDirectory(at: root.appendingPathComponent("trash"),
                                                               includingPropertiesForKeys: nil).first)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        try Data([99]).write(to: work)
        XCTAssertFalse(try XCTUnwrap(recovery.interruptedProjects().first).canDismiss)
        XCTAssertThrowsError(try recovery.dismissInterruptedProject(pending.item))
        XCTAssertThrowsError(try recovery.restoreInterruptedProject(id))
        XCTAssertEqual(try Data(contentsOf: work), Data([99]))
        try fm.moveItem(at: target, to: root.appendingPathComponent("unrelated"))
        try fm.createSymbolicLink(at: target, withDestinationURL: original)
        XCTAssertFalse(try XCTUnwrap(recovery.interruptedProjects().first).canDismiss)
        XCTAssertThrowsError(try recovery.dismissInterruptedProject(pending.item))
        XCTAssertThrowsError(try recovery.restoreInterruptedProject(id))
        try fm.removeItem(at: target)
        try fm.moveItem(at: original, to: target)
        XCTAssertThrowsError(try recovery.dismissInterruptedProject(pending.item))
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
        XCTAssertTrue(try store.projectJournal.pending(in: SavedState()).isEmpty, "no receipt is left for a deletion that did not happen")
        XCTAssertEqual(state.archive.projectFlows.map(\.id), [id])
        XCTAssertTrue(state.archive.rooms.contains { $0.projectID == id })
        XCTAssertEqual(try Data(contentsOf: work), Data("Unaccepted work".utf8))
        XCTAssertTrue(trashed.isEmpty)
    }

    func testDeleteKeepsTheRecordWhenTheCopiesCannotBeInspected() throws {
        let (state, store, flows, id, work) = try makeDeletionFixture()
        let parent = store.root.appendingPathComponent("flows")
        let files = FileManager.default
        #if os(Windows)
        // A non-directory at the expected parent blocks inspection. Keep the real copies intact.
        let held = store.root.appendingPathComponent("held-flows")
        try files.moveItem(at: parent, to: held)
        try Data([1]).write(to: parent, options: .withoutOverwriting)
        #else
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: parent.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path) }
        #endif
        XCTAssertFalse(flows.delete(id))
        XCTAssertEqual(state.archive.projectFlows.map(\.id), [id])
        XCTAssertEqual(try store.load().projectFlows.map(\.id), [id])
        XCTAssertTrue(trashed.isEmpty)
        #if os(Windows)
        XCTAssertEqual(try Data(contentsOf: parent), Data([1]))
        try files.removeItem(at: parent)
        try files.moveItem(at: held, to: parent)
        #else
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
        #endif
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
        guard case let .restoringDeletionFailed(copies, cause) = warning else {
            return XCTFail("Expected failure to write the restored project record")
        }
        XCTAssertEqual(copies.path, work.deletingLastPathComponent().path)
        XCTAssertFalse(cause.localizedDescription.isEmpty)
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
        guard case .movingCopiesFailed? = reports.first ?? nil else {
            return XCTFail("Expected rollback after a failed move to the Trash")
        }
    }

    func testPausedJobRetainsTheSavedStageAndTaskCallsKeepTheirOwnLabels() async throws {
        let state = try SealedState(SavedState(), root: root.appendingPathComponent("state"))
        let runner = ScriptedRunner()
        runner.script = { _ in throw NativeCLIError.processFailed("You've hit your usage limit.") }
        let quotas = RecordingQuotaWaits()
        let context = ProjectFlowContext(state: state, services: ProjectFlowServices(
            runner: runner, workspace: root, quotaWaits: quotas, activity: activity,
            progress: { [unowned self] in progress.append($0) }))
        let id = UUID(), first = UUID(), second = UUID()
        let task = ProjectTaskActivity.reviewing(member: "Pat", task: "One")
        context.begin(.runningRound(2))
        context.setActivity(first, task)
        context.setActivity(second, task)
        context.setActivity(first, nil)
        context.show(.pauseRequested)
        for stage in ["", "Review task"] {
            do {
                _ = try await context.call(id, agent: .codex, prompt: "Review", folder: root.path, access: .readOnly, stage: stage)
                XCTFail("Expected the quota error")
            } catch { XCTAssertTrue(QuotaSignal.isQuotaFailure(error.localizedDescription)) }
        }
        context.end()
        XCTAssertEqual(quotas.waits.map(\.stage), ["目前的任務做完後就暫停，不再派新任務。", "Review task"])
        XCTAssertEqual(progress, [.stage(.runningRound(2)), .tasks([first: task]), .tasks([first: task, second: task]),
                                  .tasks([second: task]), .stage(.pauseRequested), nil])
    }

    func testAnExistingProjectCannotDispatchAnUnsupportedLead() async throws {
        let source = try makeSource()
        let state = try SealedState(SavedState(), root: root.appendingPathComponent("state", isDirectory: true))
        let runner = ScriptedRunner()
        let quotas = RecordingQuotaWaits()
        let flows = makeCoordinator(state, runner: runner, quotas: quotas)
        let id = try XCTUnwrap(flows.create(title: "Old", folder: source.path, members: [.claude, .codex], reviewLevel: .standard))
        // A supported member belonged to this project before a newer app changed the program.
        let index = try XCTUnwrap(state.archive.members.firstIndex { $0.agent == .codex })
        let data = try JSONEncoder().encode(state.archive.members[index])
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["executor"] = "Future Model 23"
        state.archive.members[index] = try JSONDecoder().decode(MemberCard.self, from: JSONSerialization.data(withJSONObject: object))
        state.archive.settings.language = .english
        flows.chooseLead(id, agent: .codex)
        try await waitUntil { !running }
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertTrue(quotas.waits.isEmpty)
        XCTAssertEqual(state.archive.projectFlows.first?.calls, 0)
        guard case .paused(let detail)? = reports.last ?? nil else { return XCTFail("Expected an unsupported lead report") }
        XCTAssertTrue(detail.contains("Future Model 23"))
        XCTAssertTrue(detail.contains("paused"))
        XCTAssertFalse(detail.contains("codex-cli"))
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
        let name = state.archive.memberName(.codex)
        XCTAssertEqual(quotas.waits.map(\.stage), ["\(name) 正在寫方案……"])
        XCTAssertEqual(progress, [.stage(.planning(lead: name)), nil])
        guard case .paused(let detail)? = reports.last ?? nil else { return XCTFail("Expected a quota failure") }
        XCTAssertTrue(detail.contains("usage limit"))
        XCTAssertEqual(state.archive.projectFlows.first?.paused, true)
        XCTAssertEqual(state.archive.projectFlows.first?.step, .leader)
    }

    func testRepairedReviewsRequestOneCorrectionThenWaitForAcceptance() async throws {
        let source = try makeSource()
        let state = try SealedState(SavedState(), root: root.appendingPathComponent("state", isDirectory: true))
        let reads = Counter()
        let runner = ScriptedRunner()
        runner.script = { [plan] request in
            if request.access == .stagedWrite {
                let sample = URL(fileURLWithPath: request.settings.workspacePath).appendingPathComponent("sample.txt")
                let corrected = request.prompt.contains(#"把 "Hello" 改成 "Hi"。"#)
                try Data((corrected ? "Hi" : "Hello").utf8).write(to: sample)
                return "Updated the fixture."
            }
            switch reads.next() {
            case 1: return plan
            case 2: return #"{"verdict":"changes","summary":"替換 "Hello"。","findings":[{"request":"把 "Hello" 改成 "Hi"。"}]}"#
            case 3: return "```json \r\n{\"verdict\":\"pass\",\"summary\":\"OK\r\nchecked\"}\r\n```"
            default: return "FIXTURE-REPORT"
            }
        }
        let flows = makeCoordinator(state, runner: runner, quotas: RecordingQuotaWaits())
        let id = try XCTUnwrap(flows.create(title: "Fixture project", folder: source.path,
                                           members: [.claude, .codex], reviewLevel: .deep))
        flows.chooseLead(id, agent: .claude)
        try await waitUntil { !running }
        flows.confirmPlan(id, reviewLevel: .deep)
        try await waitUntil { !running }

        let flow = try XCTUnwrap(state.archive.projectFlows.first)
        let task = try XCTUnwrap(flow.plan?.tasks.first)
        XCTAssertEqual(flow.step, .acceptance)
        XCTAssertEqual(task.status, .done)
        XCTAssertEqual(task.returns, 1)
        let writes = runner.requests.filter { $0.access == .stagedWrite }
        XCTAssertEqual(writes.count, 2)
        XCTAssertEqual(writes.first?.settings.workspacePath, writes.last?.settings.workspacePath)
        XCTAssertTrue(try XCTUnwrap(writes.last).prompt.contains(#"把 "Hello" 改成 "Hi"。"#))
        XCTAssertEqual(try flows.roundChanges(id).map(\.path), ["sample.txt"])
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("sample.txt"), encoding: .utf8),
                       "Original fixture")
    }

    func testUnreadableReviewPausesAndRetriesOnlyTheReview() async throws {
        try await checkUnreadableReview("不通過", previousReturns: 0)
    }

    func testUnreadableReviewCannotMergeAtReturnLimit() async throws {
        try await checkUnreadableReview("verdict: changes", previousReturns: ProjectFlowEngine.maxReturns)
    }

    func testMissingReviewVerdictDoesNotStartAnotherWrite() async throws {
        try await checkUnreadableReview(#"{"summary":"未通過"}"#, previousReturns: 0)
    }

    func testUnreadableReviewerTextStaysWithTheFailedTaskAcrossReload() async throws {
        try await checkUnreadableReview("  未通過 🫖\n[review-output] 100% \"quoted\"\r\nend  ", previousReturns: 1)
    }

    private func checkUnreadableReview(_ invalid: String, previousReturns: Int) async throws {
        let source = try makeSource()
        let state = try SealedState(SavedState(), root: root.appendingPathComponent("state", isDirectory: true))
        let reads = Counter()
        let runner = ScriptedRunner()
        runner.script = { [plan] request in
            if request.access == .stagedWrite {
                let sample = URL(fileURLWithPath: request.settings.workspacePath).appendingPathComponent("sample.txt")
                try Data("Changed in a task copy".utf8).write(to: sample)
                return "Updated the fixture."
            }
            let read = reads.next()
            if read == 1 { return plan }
            if read <= previousReturns + 1 {
                return #"{"verdict":"changes","summary":"Fix the header","findings":["Add header"]}"#
            }
            if read == previousReturns + 2 { return invalid }
            return #"{"verdict":"pass","summary":"Rechecked"}"#
        }
        let flows = makeCoordinator(state, runner: runner, quotas: RecordingQuotaWaits())
        let id = try XCTUnwrap(flows.create(title: "Fixture project", folder: source.path,
                                           members: [.claude, .codex], reviewLevel: .deep))
        flows.chooseLead(id, agent: .claude)
        try await waitUntil { !running }
        flows.confirmPlan(id, reviewLevel: .deep)
        try await waitUntil { !running }

        let paused = try XCTUnwrap(state.archive.projectFlows.first)
        let failed = try XCTUnwrap(paused.plan?.tasks.first)
        XCTAssertTrue(paused.paused)
        XCTAssertEqual(paused.step, .executing)
        XCTAssertEqual(failed.status, .failed)
        XCTAssertEqual(failed.failedAt, .reviewing)
        XCTAssertEqual(failed.returns, previousReturns)
        XCTAssertEqual(failed.openFindings.map(\.request), previousReturns == 0 ? [] : ["Add header"])
        let message = ArchiveText.reviewFailed.text(in: state.archive.settings.language)
        XCTAssertEqual(failed.error, message + "\n" + invalid)
        XCTAssertTrue(try flows.roundChanges(id).isEmpty)
        XCTAssertEqual(reads.count, previousReturns + 2)
        XCTAssertEqual(runner.requests.filter { $0.access == .stagedWrite }.count, previousReturns + 1)
        guard case .paused(let detail)? = reports.last ?? nil else { return XCTFail("Expected a recoverable pause") }
        XCTAssertEqual(detail, message)
        XCTAssertFalse(state.archive.rooms.flatMap(\.entries).contains { $0.body.contains(invalid) })

        // SealedState counts persist calls. Explicitly round-trip the paused
        // record on disk and resume it through a new coordinator.
        let disk = try XCTUnwrap(state.persistence)
        try disk.save(state.archive)
        state.archive = try disk.load()
        XCTAssertEqual(state.archive.projectFlows.first?.plan?.tasks.first?.error, message + "\n" + invalid)
        let restored = makeCoordinator(state, runner: runner, quotas: RecordingQuotaWaits())
        let next = runner.requests.count
        restored.resume(id)
        try await waitUntil { !running }
        let retried = try XCTUnwrap(runner.requests.dropFirst(next).first)
        XCTAssertEqual(retried.access, .readFiles)
        XCTAssertEqual(retried.agent, failed.reviewer)
        XCTAssertFalse(retried.prompt.contains(invalid))
        XCTAssertEqual(retried.settings.workspacePath, runner.requests[next - 1].settings.workspacePath)
        XCTAssertEqual(runner.requests.filter { $0.access == .stagedWrite }.count, previousReturns + 1)
        let resumed = try XCTUnwrap(state.archive.projectFlows.first)
        XCTAssertEqual(resumed.step, .acceptance)
        XCTAssertEqual(resumed.plan?.tasks.first?.status, .done)
        XCTAssertNil(resumed.plan?.tasks.first?.error)
        XCTAssertEqual(try restored.roundChanges(id).map(\.path), ["sample.txt"])
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("sample.txt"), encoding: .utf8),
                       "Original fixture")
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
        state.onSave = { saved in
            guard let task = saved.projectFlows.first?.plan?.tasks.first, let room = saved.rooms.first(where: { $0.projectID != nil }) else { return }
            XCTAssertEqual(room.entries.filter { $0.body.contains("【裁定") }.count, task.rulings.count, "The ruling and its record are one save.")
        }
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
        XCTAssertEqual(try flows.roundChanges(id).map(\.path), ["sample.txt"])
    }
}

/// A thread-safe count of calls, for scripted runners.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func next() -> Int { lock.withLock { value += 1; return value } }
}
