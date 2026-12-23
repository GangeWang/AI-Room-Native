import Combine
import Foundation
import SwiftUI
import AIROOMCore
import AIROOMAppleStorage
import AIROOMApplePDF

@MainActor
final class WorkbenchModel: ObservableObject {
    let lifecycle: WorkstationStore
    let archiveStore: ArchiveStore
    let live: LiveStore
    let desk: DeskStore
    let quotas: AccountQuotaStore
    let lounge: LoungeStore
    let automation: AutomationStore
    let roundtable: RoundtableStore
    let projectFlow: ProjectFlowStore
    let legacyProjects: LegacyProjectStore
    let memberLife: MemberLifeStore
    /// Adding, editing, resetting and removing members.
    let members: MemberRoster
    let preferences: WorkstationSettings
    let commandRoom: CommandRoomStore
    let status: WorkbenchStatus
    let activity: AgentActivity

    /// Export, preview and file management use the same backup center as the desk.
    private let backups: BackupCenter
    let updates: ServiceStore<UpdateReminders>
    let cliAccounts: ServiceStore<OfficialCLIAccountChecks>
    let modelCatalogs: ServiceStore<ModelCatalogLoader>
    /// Member card to open on the members page (from a needs-attention item).
    @Published var focusedMember: MemberID?
    /// Bumped by Settings… (⌘,) in the app menu; the window then shows the settings page.
    @Published var settingsRequest = 0

    convenience init(store: LocalStateStore? = try? LocalStateStore(), startsBackgroundWork: Bool = true,
         deskWorkspace: DeskWorkspace? = nil, runner: any CLIRunning = CLIProcessRunner(),
         quotaReader: any AccountQuotaReading = AccountQuotaReader(),
         draftScheduler: (any DraftSaveScheduling)? = nil) {
        let status = WorkbenchStatus()
        let archiveStore = ArchiveStore(persistence: store, runner: runner, status: status)
        self.init(archiveStore: archiveStore, activity: AgentActivity(), status: status, obs: OBSController(),
                  startsBackgroundWork: startsBackgroundWork, deskWorkspace: deskWorkspace,
                  quotaReader: quotaReader, draftScheduler: draftScheduler)
    }

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus, obs: OBSController,
         startsBackgroundWork: Bool, deskWorkspace: DeskWorkspace? = nil,
         quotaReader: any AccountQuotaReading = AccountQuotaReader(),
         draftScheduler: (any DraftSaveScheduling)? = nil) {
        self.status = status
        let notify: @MainActor (String, String) -> Void = startsBackgroundWork ? Notifier.post : { _, _ in }
        self.archiveStore = archiveStore
        self.activity = activity
        let stageBox = StageBox()
        let ui = WorkbenchPresentation(archiveStore, status: status, notify: notify)
        let services = WorkstationServices(
            runner: archiveStore.state.runner, quotaReader: quotaReader,
            stage: { stageBox.stage.director }, broadcast: obs.director,
            bodyExecutable: { Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("airoom-body") },
            deskWorkspace: deskWorkspace, draftScheduler: draftScheduler)
        let host = WorkstationHost(state: archiveStore.state, activity: activity.state, services: services,
                                   composer: archiveStore, startsBackgroundWork: startsBackgroundWork,
                                   outlets: ui.outlets)
        lifecycle = WorkstationStore(host: host, activity: activity, obs: obs)
        let quotas = AccountQuotaStore(accounts: host.quotas)
        self.quotas = quotas
        live = LiveStore(archiveStore: archiveStore, activity: activity, engine: host.live, stageBox: stageBox, obs: obs)
        lounge = LoungeStore(archiveStore: archiveStore, activity: activity, status: status,
                             session: host.loungeSession, selection: host.selection)
        roundtable = RoundtableStore(archiveStore: archiveStore, activity: activity, status: status,
                                     session: host.loungeSession, engine: host.roundtable)
        projectFlow = ProjectFlowStore(archiveStore: archiveStore, activity: activity, status: status,
                                       session: host.projectSession, quotas: quotas, lounge: host.loungeSession)
        legacyProjects = LegacyProjectStore(archiveStore: archiveStore, activity: activity, engine: host.legacyProjects)
        automation = AutomationStore(archiveStore: archiveStore, activity: activity, engine: host.automation)
        memberLife = MemberLifeStore(archiveStore: archiveStore, engine: host.memberLife)
        desk = DeskStore(archiveStore: archiveStore, activity: activity, session: host.desk)
        backups = host.desk.backups
        commandRoom = CommandRoomStore(archiveStore: archiveStore, hub: host.commands)
        members = host.members
        preferences = host.preferences
        modelCatalogs = ServiceStore(host.modelCatalogs, changes: \.onChange)
        cliAccounts = ServiceStore(host.cliAccounts, changes: \.onChange)
        let reminders = UpdateReminders(currentVersion: Self.bundleVersion,
                                        language: { archiveStore.archive.settings.language },
                                        report: { status.message = $0?.text })
        updates = ServiceStore(reminders, changes: \.onChange)
        ui.model = self
        ui.lounge = lounge
        ui.projects = projectFlow
    }

    /// The window was opened (or the app brought forward): the first time each day, one member greets.
    func windowOpened(now: Date = .now) {
        guard !lifecycle.confirmingQuit else { return }
        checkForUpdates(manual: false, now: now)
        lounge.handleWindowOpened(now: now)
    }

    // MARK: Files a work copy leaves out

    /// Everything a copy of `folder` would leave out, released files included (each row
    /// shows whether it is released), scanned off the main thread.
    nonisolated func survey(folder: String) async -> Result<[WithheldFile], Error> {
        await Task.detached(priority: .utility) {
            Result { try WorkspaceStaging.survey(URL(fileURLWithPath: (folder as NSString).expandingTildeInPath), releases: ReleasedFiles()) }
        }.value
    }

    /// New models appear without an app update: each CLI is asked again on
    /// launch and whenever the user picks "Refresh model list".
    func refreshModelCatalogs(_ agents: [Executor] = Executor.allCases) {
        modelCatalogs.service.refresh(agents, settings: archiveStore.archive.settings)
    }

    func updateMember(_ member: MemberCard) { members.updateMember(member) }

    /// Back to the card's starting point; see `MemberRoster.resetMember`.
    func resetMember(_ agent: MemberID) {
        guard archiveStore.canEdit, let member = archiveStore.card(agent) else { return }
        memberLife.willReplacePersona(member.id)
        members.resetMember(agent)
    }

    /// Adds a member from a template (or blank) and returns their id.
    @discardableResult
    func addMember(template: MemberTemplate?, executor: Executor, name: String) -> MemberID? {
        members.addMember(template: template, executor: executor, name: name)
    }

    func removeMember(_ agent: MemberID) {
        guard members.removeMember(agent) else { return }
        desk.forgetRemovedMember(agent)
    }

    /// Switches the program a member runs on; their CLI conversations start afresh.
    func setExecutor(_ executor: Executor, for agent: MemberID) { members.setExecutor(executor, for: agent) }

    /// Copies a picked picture into the encrypted store for a member's portrait or avatar.
    func storeMemberImage(_ url: URL) -> ChatAttachment? {
        guard archiveStore.storage.canPersist, let persistence = archiveStore.persistence else { return nil }
        switch AttachmentImporter(persistence: persistence)
            .importMemberImage(url, decodes: { NSImage(data: $0) != nil }) {
        case .success(let attachment): return attachment
        case .failure(let failure): status.message = MemberPresentation(language: archiveStore.archive.settings.language).imageFailure(failure); return nil
        }
    }

    // MARK: Workstation: login, stop-all, attention
    /// Hides one reminder until its content changes; nothing it points to is answered or changed.
    func ignoreAttention(_ item: AttentionItem) {
        Workstation.Attention.ignore(item, in: archiveStore.state, cli: cliAccounts.service.statuses, ruling: projectFlow.leadRulings)
    }

    func showIgnoredAttention() {
        Workstation.Attention.showIgnored(in: archiveStore.state)
    }

    /// 全部中止: stops every member's current work. Nothing is resent.
    func stopAll() { lifecycle.host.stopAll() }

    /// Opens the official CLI's own login in Terminal; AIROOM never sees credentials.
    func openOfficialLogin(for agent: Executor) {
        // DeepSeek Harness keeps its API key in its own settings, not a terminal login.
        if agent == .deepseek || agent == .zcode { openVendorDesktop(executor: agent); return }
        do {
            let binary = try CommandPlan.resolveExecutable(agent: agent, settings: archiveStore.archive.settings)
            NSWorkspace.shared.open(try LoginScript.write(agent: agent, executable: binary, language: archiveStore.archive.settings.language))
        } catch {
            status.message = MemberPresentation(language: archiveStore.archive.settings.language).failure(error)
        }
    }

    func backup() { lifecycle.host.backup() }
    func backupFiles() -> [BackupFile] { backups.backupFiles() }
    func previewBackup(_ file: URL) -> Result<BackupSummary, Error> { backups.previewBackup(file) }
    func deleteBackup(_ file: URL) { backups.deleteBackup(file) }

    func restore(from file: URL) {
        lifecycle.host.restore(from: .backup(file))
    }

    func confirmUnverifiedRestore() { lifecycle.host.confirmRestore() }

    func cancelUnverifiedRestore() { lifecycle.host.cancelRestore() }

    func exportPortable(to file: URL, password: String) -> Bool {
        backups.exportPortable(to: file, password: password)
    }

    func openPortable(_ file: URL, password: String) -> Result<PortableExport, Error> {
        backups.openPortable(file, password: password)
    }

    func importPortable(_ export: PortableExport) {
        lifecycle.host.restore(from: .portable(export))
    }
}

/// After Core has restored the selection and before it reloads the desk drafts.
@MainActor
struct WorkbenchRestoreHost {
    let model: WorkbenchModel

    func resetEditors() {
        model.lounge.reloadAfterRestore()
        model.legacyProjects.reloadAfterRestore()
        model.memberLife.reloadAfterRestore()
        model.roundtable.selectedRoundtableID = nil
        model.projectFlow.selectedFlowID = nil
        model.archiveStore.memberImages.removeAll()
        model.desk.resetEditor()
    }
}
