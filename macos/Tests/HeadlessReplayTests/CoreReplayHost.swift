import Foundation
import XCTest
import AIROOMCore

/// Core-only side of DeskReplayTests. The fixture has one desk and no external services.
@MainActor
final class DeskReplayHost: LaunchSteps, RestoreHost {
    private final class Composer: DeskComposer {
        var chatDrafts: [MemberID: String] = [:]
        var chatAttachments: [MemberID: [ChatAttachment]] = [:]
    }

    private let composer = Composer()
    private let state: ArchiveState
    private let activity = ActivityState()
    private let desk: DeskEngine
    private let roster: MemberRoster
    private let editing: DeskDraftCoordinator
    private let backups: BackupCenter
    private(set) var loaded = false

    init(store: LocalStateStore, runner: FakeCLIRunner, clock: any DraftSaveScheduling) {
        state = ArchiveState(persistence: store, runner: runner)
        let services = DeskServices(runner: runner, workspace: store.workspace, activity: activity)
        desk = DeskEngine(state: state, services: services)
        roster = MemberRoster(state: state, activity: activity, report: { _ in })
        editing = DeskDraftCoordinator(engine: desk, composer: composer, scheduler: clock, report: { _ in })
        backups = BackupCenter(state: state, drafts: editing.drafts, report: { _ in })
        LaunchSequence.run(Result { try store.load() }, state: state, startsBackgroundWork: false, steps: self)
    }

    func observeWillChange(_ body: @escaping () -> Void) -> () -> Void {
        let archiveChanges = state.observeWillChange(body)
        let activityChanges = activity.observeWillChange(body)
        return {
            archiveChanges.cancel()
            activityChanges.cancel()
        }
    }

    var status: StorageStatus { state.storage }
    var preferences: WorkstationSettings { WorkstationSettings(state: state) }
    var pending: Bool { backups.unverifiedCopy != nil }
    var quitReason: QuitConfirmation.Reason? {
        QuitConfirmation.reason(storage: status, restoreQuestionPending: pending)
    }
    var busy: Bool { !activity.isDeskIdle(.claude) }
    var member: MemberCard? { state.card(.claude) }
    var draft: String {
        get { composer.chatDrafts[.claude] ?? "" }
        set { composer.chatDrafts[.claude] = newValue }
    }

    func draftChanged() { editing.drafts.changed(.claude) }
    func submit() { editing.submit(to: .claude) }
    func edit(_ card: MemberCard) { roster.updateMember(card) }
    func restore(_ file: URL) { backups.replace(from: .backup(file), using: self) }
    func cancelRestore() { backups.cancel() }
    func confirmRestore() { backups.confirm(using: self) }
    func stop() { desk.stop(agent: .claude) }

    // LaunchSteps. Reject fixtures outside the current baseline instead of simulating another feature.
    func reportLoadFailure(_ error: Error) {}
    func selectInitialRoom() { XCTAssertFalse(state.archive.rooms.isEmpty) }
    func recoverCommands() { XCTAssertEqual(state.archive.commandRooms, CommandRoomList()) }
    func loadDesk() { editing.loadAfterLaunch() }
    func startAutomationTimer() { XCTFail("Unexpected timer") }
    func windowOpened() { XCTFail("Unexpected window") }
    func refreshModelCatalogs() { XCTFail("Unexpected catalog lookup") }
    func installCallObserver() { XCTFail("Unexpected call observer") }
    func checkAccount(for executor: Executor) { XCTFail("Unexpected account access") }
    func didFinishLoading() { loaded = true }

    // RestoreHost. No live show, proposals, or command rooms in the replay.
    var canRestore: Bool {
        Workstation.canRestore(loaded: loaded, hasStore: state.persistence != nil,
                               running: activity.anythingRunning, obsShowInProgress: false, proposingMemory: false)
    }

    func reloadCommands() { XCTAssertEqual(state.archive.commandRooms, CommandRoomList()) }
    func reloadAfterRestore() { editing.reloadAfterRestore() }
    func startBackgroundWorkIfAllowed() {}
}
