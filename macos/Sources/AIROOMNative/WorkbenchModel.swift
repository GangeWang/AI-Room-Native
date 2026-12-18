import Combine
import Foundation
import SwiftUI
import AIROOMCore
import AIROOMAppleStorage
import AIROOMApplePDF

@MainActor
final class WorkbenchModel: ObservableObject {
    fileprivate let archiveStore: ArchiveStore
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
    private let status: WorkbenchStatus
    private let activity: AgentActivity
    private var sharedStateChanges: AnyCancellable?

    var archive: SavedState { archiveStore.archive }
    var storage: StorageStatus { archiveStore.storage }

    func card(_ agent: MemberID) -> MemberCard? { archiveStore.card(agent) }

    /// Members who can be asked to take part (their card is switched on).
    var enabledMemberIDs: [MemberID] { archiveStore.enabledMemberIDs }

    func executor(of agent: MemberID) -> Executor { archiveStore.executor(of: agent) }

    var statusMessage: String? {
        get { status.message }
        set { status.message = newValue }
    }
    var busyAgents: Set<MemberID> { activity.busyAgents }
    var roundtableRunning: Bool { activity.roundtableRunning }
    var roomRunning: Bool { activity.roomRunning }
    var liveActive: Bool { activity.liveActive }

    /// Replaces the data with a backup or an import.
    private let backups: BackupCenter
    /// The update reminder (see UpdateReminder.swift).
    let updates: UpdateReminders
    /// A newer release on GitHub the owner hasn't skipped.
    var availableUpdate: ReleaseInfo? { updates.available }
    var updateChecking: Bool { updates.checking }
    /// The result of the last check the owner asked for.
    var updateStatus: String? { updates.status?.text }
    /// Whether each official CLI is installed and signed in.
    let cliAccounts = OfficialCLIAccountChecks()
    var officialCLIStatuses: [Executor: OfficialCLIStatus] { cliAccounts.statuses }
    /// Live model catalogs reported by each official CLI (refreshed on launch).
    let modelCatalogs: ModelCatalogLoader
    var modelCatalogLoading: Set<Executor> { modelCatalogs.loading }
    /// Member card to open on the members page (from a needs-attention item).
    @Published var focusedMember: MemberID?
    /// Bumped by Settings… (⌘,) in the app menu; the window then shows the settings page.
    @Published var settingsRequest = 0

    private func t(_ key: String) -> String { status.text(key, language: archive.settings.language) }
    private var persistence: LocalStateStore? { archiveStore.persistence }
    fileprivate let startsBackgroundWork: Bool
    /// Where this app keeps its data (Application Support/AIROOMNative), if storage is available.
    var stateRoot: URL? { persistence?.root }
    /// Decrypted member portraits and avatars, by attachment id.
    fileprivate var memberImages: [UUID: NSImage] = [:]
    private let workspace: URL
    /// False until the encrypted state has been decrypted (which may wait for
    /// a Keychain approval). Nothing is written before then.
    @Published var stateLoaded = false

    convenience init(store: LocalStateStore? = try? LocalStateStore(), startsBackgroundWork: Bool = true,
         deskWorkspace: DeskWorkspace? = nil, runner: any CLIRunning = CLIProcessRunner(),
         quotaReader: any AccountQuotaReading = AccountQuotaReader(),
         draftScheduler: (any DraftSaveScheduling)? = nil) {
        let status = WorkbenchStatus()
        let archiveStore = ArchiveStore(persistence: store, runner: runner, status: status)
        self.init(archiveStore: archiveStore, activity: AgentActivity(), status: status,
                  startsBackgroundWork: startsBackgroundWork, runner: runner, deskWorkspace: deskWorkspace,
                  quotaReader: quotaReader, draftScheduler: draftScheduler)
    }

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
         startsBackgroundWork: Bool, runner: any CLIRunning, deskWorkspace: DeskWorkspace? = nil,
         quotaReader: any AccountQuotaReading = AccountQuotaReader(),
         draftScheduler: (any DraftSaveScheduling)? = nil) {
        self.status = status
        let notify: @MainActor (String, String) -> Void = startsBackgroundWork ? Notifier.post : { _, _ in }
        self.archiveStore = archiveStore
        self.startsBackgroundWork = startsBackgroundWork
        let root = archiveStore.persistence?.root ?? FileManager.default.temporaryDirectory
        let workspace = LocalStateStore.workspace(in: root)
        self.workspace = workspace
        self.activity = activity
        let quotas = AccountQuotaStore(archiveStore: archiveStore, reader: quotaReader)
        self.quotas = quotas
        let live = LiveStore(archiveStore: archiveStore, activity: activity, quotas: quotas,
                             status: status, runner: runner, workspace: workspace)
        self.live = live
        let lounge = LoungeStore(archiveStore: archiveStore, activity: activity, status: status,
                                 runner: runner, workspace: workspace, notify: notify)
        self.lounge = lounge
        self.roundtable = RoundtableStore(archiveStore: archiveStore, activity: activity, status: status,
                                          session: lounge.session)
        let projectFlow = ProjectFlowStore(archiveStore: archiveStore, activity: activity, status: status,
                                           runner: runner, workspace: workspace, quotas: quotas, lounge: lounge.session, notify: notify)
        self.projectFlow = projectFlow
        self.legacyProjects = LegacyProjectStore(archiveStore: archiveStore, activity: activity, status: status,
                                                 runner: runner, notify: notify)
        let schedules = lounge.session.makeAutomation(activeRoomID: { [weak lounge] in lounge?.activeRoom?.id },
                                                      enqueueLive: live.session.engine.enqueueScheduledMessage,
                                                      quotas: quotas.accounts)
        self.automation = AutomationStore(archiveStore: archiveStore, activity: activity, engine: schedules)
        let memberLife = MemberLifeStore(archiveStore: archiveStore, activity: activity, status: status,
                                         runner: runner, workspace: workspace, notify: notify)
        self.memberLife = memberLife
        self.modelCatalogs = ModelCatalogLoader(runner: runner)
        self.updates = UpdateReminders(currentVersion: Self.bundleVersion,
                                       language: { archiveStore.archive.settings.language },
                                       report: { status.message = $0?.text })
        self.members = MemberRoster(state: archiveStore.state, activity: activity.state, report: {
            status.message = MemberPresentation(language: archiveStore.archive.settings.language).text($0)
        })
        self.preferences = WorkstationSettings(state: archiveStore.state)
        let (desk, backups) = DeskStore.make(archiveStore: archiveStore, activity: activity, status: status,
                                             runner: runner, workspace: workspace, deskWorkspace: deskWorkspace,
                                             draftScheduler: draftScheduler, notify: notify)
        self.desk = desk
        self.backups = backups
        self.commandRoom = CommandRoomStore(archiveStore: archiveStore, activity: activity, quotas: quotas, runner: runner,
                                            dataFolder: root.appendingPathComponent("command-rooms", isDirectory: true),
                                            prepareProject: projectFlow.session.prepareUpgrade,
                                            selectProject: { [weak projectFlow] id in projectFlow?.selectedFlowID = id },
                                            notify: notify)
        // Existing views still observe the workbench. Forward each child's
        // will-change event synchronously while these property bridges exist.
        sharedStateChanges = Publishers.Merge4(archiveStore.objectWillChange, activity.objectWillChange,
                                               status.objectWillChange, quotas.objectWillChange)
            .merge(with: projectFlow.$leadRulings.dropFirst().map { _ in () })
            .merge(with: memberLife.$proposingMemory.dropFirst().map { _ in () })
            .sink { [weak self] _ in self?.objectWillChange.send() }
        modelCatalogs.onChange = { [weak self] in self?.objectWillChange.send() }
        cliAccounts.onChange = { [weak self] in self?.objectWillChange.send() }
        updates.onChange = { [weak self] in self?.objectWillChange.send() }
        backups.onChange = { [weak self] in self?.objectWillChange.send() }
        archiveStore.loadInBackground { [weak self] result in self?.finishLoading(result) }
    }

    fileprivate func startAutomationTimer() {
        automation.start(beforeSchedules: projectFlow.session.quotaWaits.tick)
    }

    /// The window was opened (or the app brought forward): the first time each day, one member greets.
    func windowOpened(now: Date = .now) {
        checkForUpdates(manual: false, now: now)
        lounge.handleWindowOpened(now: now)
    }

    private func finishLoading(_ result: Result<SavedState, Error>) {
        LaunchSequence.run(result, state: archiveStore.state, startsBackgroundWork: startsBackgroundWork,
                           steps: WorkbenchLaunchSteps(model: self))
    }

    /// AIROOM's own call count for everyone running on a program.
    func callUsage(_ executor: Executor, day: String? = nil) -> CallUsage {
        Workstation.usage(executor, day: day, in: archive)
    }

    // MARK: Files a work copy leaves out

    /// Everything a copy of `folder` would leave out, released files included (each row
    /// shows whether it is released), scanned off the main thread.
    nonisolated func survey(folder: String) async -> Result<[WithheldFile], Error> {
        await Task.detached(priority: .utility) {
            Result { try WorkspaceStaging.survey(URL(fileURLWithPath: (folder as NSString).expandingTildeInPath), releases: ReleasedFiles()) }
        }.value
    }

    /// The CLI's live catalog; Claude falls back to its family aliases if the query failed.
    func modelChoices(for agent: MemberID) -> [ModelChoice] { modelCatalogs.choices(for: executor(of: agent)) }

    /// New models appear without an app update: each CLI is asked again on
    /// launch and whenever the user picks "Refresh model list".
    func refreshModelCatalogs(_ agents: [Executor] = Executor.allCases) {
        modelCatalogs.refresh(agents, settings: archive.settings)
    }

    func updateMember(_ member: MemberCard) { members.updateMember(member) }

    /// Back to the card's starting point; see `MemberRoster.resetMember`.
    func resetMember(_ agent: MemberID) {
        guard storage.canEdit, let member = card(agent) else { return }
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
        guard storage.canPersist, let persistence else { return nil }
        switch AttachmentImporter(persistence: persistence)
            .importMemberImage(url, decodes: { NSImage(data: $0) != nil }) {
        case .success(let attachment): return attachment
        case .failure(let failure): statusMessage = MemberPresentation.imageFailure(failure); return nil
        }
    }

    /// A member's uploaded picture, decrypted once.
    func memberImage(_ attachment: ChatAttachment?) -> NSImage? {
        guard let attachment else { return nil }
        if let cached = memberImages[attachment.id] { return cached }
        guard let data = try? persistence?.loadAttachment(id: attachment.id), let image = NSImage(data: data) else { return nil }
        memberImages[attachment.id] = image
        return image
    }

    func memberName(_ agent: MemberID) -> String { archive.memberName(agent) }

    // MARK: Workstation: login, stop-all, attention
    var attentionItems: [AttentionItem] {
        Workstation.Attention(state: archive, cli: officialCLIStatuses, ruling: projectFlow.leadRulings).visible
    }
    /// Ignored reminders that would otherwise still show.
    var ignoredAttentionCount: Int {
        Workstation.Attention(state: archive, cli: officialCLIStatuses, ruling: projectFlow.leadRulings).ignoredCount
    }

    /// Hides one reminder until its content changes; nothing it points to is answered or changed.
    func ignoreAttention(_ item: AttentionItem) {
        Workstation.Attention.ignore(item, in: archiveStore.state, cli: officialCLIStatuses, ruling: projectFlow.leadRulings)
    }

    func showIgnoredAttention() {
        Workstation.Attention.showIgnored(in: archiveStore.state)
    }

    var anythingRunning: Bool { activity.anythingRunning }

    /// 全部中止: stops every member's current work. Nothing is resent.
    func stopAll() {
        Workstation.stopAll(desk: desk.work, lounge: lounge.session, roundtable: roundtable.work,
                            legacy: legacyProjects.work, project: projectFlow.session.coordinator,
                            live: live.session.engine, finishCommands: commandRoom.hub.stopAll)
    }

    /// Opens the official CLI's own login in Terminal; AIROOM never sees credentials.
    func openOfficialLogin(for agent: Executor) {
        // DeepSeek Harness keeps its API key in its own settings, not a terminal login.
        if agent == .deepseek || agent == .zcode { openVendorDesktop(executor: agent); return }
        do {
            let binary = try CommandPlan.resolveExecutable(agent: agent, settings: archive.settings)
            NSWorkspace.shared.open(try LoginScript.write(agent: agent, executable: binary))
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func backup() { backups.backup() }
    func backupFiles() -> [BackupFile] { backups.backupFiles() }
    func previewBackup(_ file: URL) -> Result<BackupSummary, Error> { backups.previewBackup(file) }
    func deleteBackup(_ file: URL) { backups.deleteBackup(file) }

    var canRestore: Bool {
        Workstation.canRestore(loaded: stateLoaded, hasStore: persistence != nil, running: anythingRunning,
                               obsShowInProgress: live.obs.showInProgress, proposingMemory: !memberLife.proposingMemory.isEmpty)
    }

    /// The unverified safety copy the owner is asked about before a restore goes on.
    var unverifiedSafetyCopy: URL? { backups.unverifiedCopy }

    func restore(from file: URL) {
        backups.replace(from: .backup(file), using: WorkbenchRestoreHost(model: self))
    }

    func confirmUnverifiedRestore() { backups.confirm(using: WorkbenchRestoreHost(model: self)) }

    func cancelUnverifiedRestore() { backups.cancel() }

    func exportPortable(to file: URL, password: String) -> Bool {
        backups.exportPortable(to: file, password: password)
    }

    func openPortable(_ file: URL, password: String) -> Result<PortableExport, Error> {
        backups.openPortable(file, password: password)
    }

    func importPortable(_ export: PortableExport) {
        backups.replace(from: .portable(export), using: WorkbenchRestoreHost(model: self))
    }
}

/// Bound only while finishing a launch. The runner outlives these steps.
@MainActor
struct WorkbenchLaunchSteps: LaunchSteps {
    let model: WorkbenchModel

    func reportLoadFailure(_ error: Error) {
        model.statusMessage = "無法解密本機資料，已停止寫入：\(error.localizedDescription) / Keychain unlock failed"
    }

    func selectInitialRoom() { model.lounge.selectInitialRoom() }
    func recoverCommands() { model.commandRoom.recoverAfterLaunch() }
    func loadDesk() { model.desk.loadAfterLaunch() }
    func startAutomationTimer() { model.startAutomationTimer() }
    func windowOpened() { model.windowOpened() }
    func refreshModelCatalogs() { model.refreshModelCatalogs() }

    func installCallObserver() { model.archiveStore.state.installCallObserver(whileAlive: model) }

    func checkAccount(for executor: Executor) { model.checkVendorCLIAccount(for: executor) }
    func didFinishLoading() { model.stateLoaded = true }
}

/// Exists only for a synchronous restore. Storage and confirmation rules
/// stay in BackupCenter, while these stores and images belong to the app.
@MainActor
private struct WorkbenchRestoreHost: RestoreHost {
    let model: WorkbenchModel

    var canRestore: Bool { model.canRestore }

    func reloadCommands() { model.commandRoom.reloadAfterRestore() }

    func reloadAfterRestore() {
        model.lounge.reloadAfterRestore()
        model.legacyProjects.reloadAfterRestore()
        model.memberLife.reloadAfterRestore()
        model.roundtable.selectedRoundtableID = nil
        model.projectFlow.selectedFlowID = nil
        model.memberImages.removeAll()
        model.desk.reloadAfterRestore()
    }

    func startBackgroundWorkIfAllowed() {
        if model.startsBackgroundWork { model.startAutomationTimer() }
    }
}
