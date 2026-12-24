import AIROOMCore
import Foundation
@testable import AIROOMNative
import AIROOMWording

// Focused store tests supply their own state, callbacks and service doubles.
// The application always binds these stores to the single WorkstationHost.

extension AccountQuotaStore {
    convenience init(archiveStore: ArchiveStore, reader: any AccountQuotaReading) {
        self.init(accounts: AccountQuotas(state: archiveStore.state, reader: reader))
    }
}

extension RoundtableStore {
    convenience init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus, session: LoungeSession) {
        self.init(archiveStore: archiveStore, activity: activity, status: status, session: session,
                  engine: session.makeRoundtable())
    }
}

extension MemberLifeStore {
    convenience init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
                     runner: any CLIRunning, workspace: URL, notify: @escaping @MainActor (String, String) -> Void) {
        let ui = WorkbenchPresentation(archiveStore, status: status, notify: notify)
        let engine = MemberLifeEngine(state: archiveStore.state, services: MemberLifeServices(
            runner: runner, workspace: workspace, activity: activity.state,
            report: { ui.report(.member($0)) }, notify: { ui.notify(.memoryProposal($0)) }))
        self.init(archiveStore: archiveStore, engine: engine)
    }
}

extension LegacyProjectStore {
    convenience init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
                     runner: any CLIRunning, notify: @escaping @MainActor (String, String) -> Void) {
        let ui = WorkbenchPresentation(archiveStore, status: status, notify: notify)
        let engine = LegacyProjectEngine(state: archiveStore.state, services: LegacyProjectServices(
            runner: runner, activity: activity.state,
            report: { ui.report(.legacyProject($0)) }, notify: { ui.notify(.project($0)) }))
        self.init(archiveStore: archiveStore, activity: activity, engine: engine)
    }
}

extension ProjectFlowStore {
    convenience init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
                     runner: any CLIRunning, workspace: URL, quotas: AccountQuotaStore, lounge: LoungeSession,
                     notify: @escaping @MainActor (String, String) -> Void) {
        let ui = WorkbenchPresentation(archiveStore, status: status, notify: notify)
        let session = ProjectSession(state: archiveStore.state, runner: runner, workspace: workspace,
                                     activity: activity.state, quotas: quotas.accounts, lounge: lounge,
                                     report: { ui.report(.project($0)) },
                                     progress: { ui.report(.projectProgress($0)) },
                                     notify: { ui.notify(.project($0)) })
        self.init(archiveStore: archiveStore, activity: activity, status: status, session: session,
                  quotas: quotas, lounge: lounge)
        ui.projects = self
    }
}

extension CommandRoomStore {
    convenience init(archiveStore: ArchiveStore, activity: AgentActivity, quotas: AccountQuotaStore, runner: any CLITaskRunning, dataFolder: URL,
                     socketFolder: URL = CommandRoomHub.defaultSocketFolder,
                     worktree: CommandWorktree = CommandWorktree(),
                     toolExecutable: @escaping () -> URL? = CommandRoomHub.bundledTool,
                     makeCommander: @escaping (Executor, URL, AgentSessionPlan, String, String, NativeSettings) throws -> any CommanderSession
                     = CommandRoomServices.agentSession,
                     delivery: CommandRoomDelivery = CommandRoomDelivery(),
                     moveAside: (@Sendable (URL) throws -> Void)? = nil,
                     prepareProject: @escaping (String, String, [MemberID]) -> ProjectFlowDraft? = { _, _, _ in nil },
                     selectProject: @escaping (UUID) -> Void = { _ in },
                     notify: @escaping @MainActor (String, String) -> Void) {
        let hub = CommandRoomHub(archiveStore: archiveStore.state, activity: activity.state, quotas: quotas.accounts,
                                 runner: runner, dataFolder: dataFolder, socketFolder: socketFolder, worktree: worktree,
                                 toolExecutable: toolExecutable, makeCommander: makeCommander, delivery: delivery,
                                 moveAside: moveAside, prepareProject: prepareProject, selectProject: selectProject,
                                 notify: { notice in
                                     let message = notice.message
                                     notify(message.title, message.body)
                                 })
        self.init(archiveStore: archiveStore, hub: hub)
    }
}

extension LoungeStore {
    convenience init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus, runner: any CLIRunning,
                     workspace: URL, notify: @escaping @MainActor (String, String) -> Void = { _, _ in }) {
        let ui = WorkbenchPresentation(archiveStore, status: status, notify: notify)
        let session = LoungeSession(state: archiveStore.state, services: LoungeRoomServices(
            runner: runner, workspace: workspace, activity: activity.state,
            report: { ui.report(.room($0)) }, progress: { ui.report(.roomProgress($0)) },
            notify: { ui.notify(.room($0, $1)) }))
        self.init(archiveStore: archiveStore, activity: activity, status: status, session: session,
                  selection: LoungeSelection(archiveStore.archive.rooms.first?.id))
        ui.lounge = self
    }
}

extension DeskStore {
    static func make(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
                     runner: any CLIRunning, workspace: URL, deskWorkspace: DeskWorkspace? = nil,
                     draftScheduler: (any DraftSaveScheduling)? = nil, loadDrafts: Bool = false,
                     notify: @escaping @MainActor (String, String) -> Void = { _, _ in })
        -> (desk: DeskStore, backups: BackupCenter) {
        let ui = WorkbenchPresentation(archiveStore, status: status, notify: notify)
        let session = DeskSession(state: archiveStore.state, composer: archiveStore,
                                  services: DeskServices(runner: runner, workspace: workspace, activity: activity.state,
                                                         report: { ui.report(.desk($0)) },
                                                         notify: { ui.notify(.desk($0)) }),
                                  deskWorkspace: deskWorkspace, scheduler: draftScheduler,
                                  reportBackup: { ui.report(.backup($0)) })
        let desk = DeskStore(archiveStore: archiveStore, activity: activity, session: session)
        if loadDrafts { session.editing.loadAfterLaunch() }
        return (desk, session.backups)
    }
}

extension LiveStore {
    convenience init(archiveStore: ArchiveStore, activity: AgentActivity, quotas: AccountQuotaStore,
                     status: WorkbenchStatus, runner: any CLIRunning, workspace: URL, obs: OBSController? = nil, bodyExecutable: @escaping () -> URL? = {
                         Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("airoom-body")
                     }, bodyServices: LiveBodyServices = LiveBodyServices(), quotaNow: @escaping () -> Date = { .now }) {
        let obs = obs ?? OBSController()
        let box = StageBox()
        let engine = LiveSession.show(state: archiveStore.state, activity: activity.state, quotas: quotas.accounts,
                                      runner: runner, workspace: workspace, stage: { box.stage.director },
                                      broadcast: obs.director, bodyExecutable: bodyExecutable, bodyServices: bodyServices,
                                      quotaNow: quotaNow, report: { status.message = LivePresentation(language: archiveStore.archive.settings.language).text($0) })
        self.init(archiveStore: archiveStore, activity: activity, engine: engine, stageBox: box, obs: obs)
    }
}
