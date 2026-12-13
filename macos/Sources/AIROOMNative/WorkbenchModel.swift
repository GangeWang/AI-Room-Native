import Combine
import Foundation
import SwiftUI
import AIROOMCore
import AIROOMApplePDF

@MainActor
final class WorkbenchModel: ObservableObject {
    private let archiveStore: ArchiveStore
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
    let commandRoom: CommandRoomStore
    private let status: WorkbenchStatus
    private let activity: AgentActivity
    private var sharedStateChanges: AnyCancellable?

    var archive: SavedState {
        get { archiveStore.archive }
        set { archiveStore.archive = newValue }
    }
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
    var roundtableRunning: Bool {
        get { activity.roundtableRunning }
        set { activity.roundtableRunning = newValue }
    }
    var roomRunning: Bool {
        get { activity.roomRunning }
        set { activity.roomRunning = newValue }
    }
    var liveActive: Bool {
        get { activity.liveActive }
        set { activity.liveActive = newValue }
    }

    /// Replaces the data with a backup or an import.
    private let restorer: StateRestorer
    /// The update reminder (see UpdateReminder.swift).
    let updates: UpdateReminders
    /// A newer release on GitHub the owner hasn't skipped.
    var availableUpdate: ReleaseInfo? { updates.available }
    var updateChecking: Bool { updates.checking }
    /// The result of the last check the owner asked for.
    var updateStatus: String? { updates.status }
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
    private let startsBackgroundWork: Bool
    /// Where this app keeps its data (Application Support/AIROOMNative), if storage is available.
    var stateRoot: URL? { persistence?.root }
    private let runner: any CLIRunning
    /// Decrypted member portraits and avatars, by attachment id.
    private var memberImages: [UUID: NSImage] = [:]
    private let workspace: URL
    /// False until the encrypted state has been decrypted (which may wait for
    /// a Keychain approval). Nothing is written before then.
    @Published var stateLoaded = false

    init(store: LocalStateStore? = try? LocalStateStore(), startsBackgroundWork: Bool = true,
         deskWorkspace: DeskWorkspace? = nil, runner: any CLIRunning = CLIProcessRunner(),
         quotaReader: any AccountQuotaReading = AccountQuotaReader()) {
        let status = WorkbenchStatus()
        self.status = status
        let notify: @MainActor (String, String) -> Void = startsBackgroundWork ? Notifier.post : { _, _ in }
        let archiveStore = ArchiveStore(persistence: store, runner: runner, status: status)
        self.archiveStore = archiveStore
        self.startsBackgroundWork = startsBackgroundWork
        self.runner = runner
        let root = store?.root ?? FileManager.default.temporaryDirectory
        let workspace = LocalStateStore.workspace(in: root)
        self.workspace = workspace
        let activity = AgentActivity()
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
                                          runner: runner, workspace: workspace, lounge: lounge, notify: notify)
        let projectFlow = ProjectFlowStore(archiveStore: archiveStore, activity: activity, status: status,
                                           runner: runner, workspace: workspace, quotas: quotas, lounge: lounge, notify: notify)
        self.projectFlow = projectFlow
        self.legacyProjects = LegacyProjectStore(archiveStore: archiveStore, activity: activity, status: status,
                                                 runner: runner, notify: notify)
        self.automation = AutomationStore(archiveStore: archiveStore, activity: activity, status: status,
                                          quotas: quotas, lounge: lounge, live: live, notify: notify)
        let memberLife = MemberLifeStore(archiveStore: archiveStore, activity: activity, status: status,
                                         runner: runner, workspace: workspace, notify: notify)
        self.memberLife = memberLife
        self.modelCatalogs = ModelCatalogLoader(runner: runner)
        self.restorer = StateRestorer(language: { archiveStore.archive.settings.language })
        self.updates = UpdateReminders(currentVersion: Self.bundleVersion,
                                       language: { archiveStore.archive.settings.language },
                                       report: { status.message = $0 })
        self.members = MemberRoster(state: archiveStore, activity: activity.state, report: { status.message = $0 })
        self.desk = DeskStore(archiveStore: archiveStore, activity: activity, status: status, runner: runner,
                              workspace: workspace, deskWorkspace: deskWorkspace, notify: notify)
        self.commandRoom = CommandRoomStore(archiveStore: archiveStore, activity: activity, quotas: quotas, runner: runner,
                                            dataFolder: root.appendingPathComponent("command-rooms", isDirectory: true),
                                            prepareProject: { [weak projectFlow] title, folder, members in
                                                projectFlow?.prepareFlow(title: title, folder: folder, members: members, reviewLevel: .standard)
                                            },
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
        restorer.onChange = { [weak self] in self?.objectWillChange.send() }
        archiveStore.loadInBackground { [weak self] result in self?.finishLoading(result) }
    }

    private func startAutomationTimer() {
        automation.start { [weak self] now in self?.projectFlow.flowQuotaTick(now: now) }
    }

    /// The window was opened (or the app brought forward): the first time each day, one member greets.
    func windowOpened(now: Date = .now) {
        checkForUpdates(manual: false, now: now)
        lounge.handleWindowOpened(now: now)
    }

    private func finishLoading(_ result: Result<SavedState, Error>) {
        defer { stateLoaded = true }
        switch result {
        case .success(let loaded):
            archiveStore.acceptLoadedState(loaded)
        case .failure(let error):
            // Never overwrite encrypted history with an empty default state.
            archiveStore.storageAvailable = false
            statusMessage = "無法解密本機資料，已停止寫入：\(error.localizedDescription) / Keychain unlock failed"
        }
        lounge.selectInitialRoom()

        // A previous process may have died while streaming. Never promote an
        // unconfirmed response into another member's shared context.
        StateRecovery.interruptUnfinishedWork(in: &archive, reason: "Interrupted by app restart")
        commandRoom.recoverAfterLaunch()
        if archiveStore.storageAvailable { persistence?.prepareWorkspace() }
        desk.loadAfterLaunch()
        if archiveStore.storageAvailable { persist() }
        guard startsBackgroundWork else { return }
        if archiveStore.storageAvailable { startAutomationTimer(); windowOpened() }
        refreshModelCatalogs()
        // Every CLI request is counted for 用量與額度 (AIROOM's own receipts, not the bill).
        runner.observer = { agent, event in
            Task { @MainActor [weak self] in
                self?.archive.calls.record(event, agent: agent, day: LocalAutomation.dayKey(.now))
            }
        }
        // 開工前檢查: know up front who is ready, signed out or missing.
        for executor in Executor.allCases { checkVendorCLIAccount(for: executor) }
    }

    /// AIROOM's own call count for everyone running on a program.
    func callUsage(_ executor: Executor, day: String? = nil) -> CallUsage {
        archive.members.filter { $0.executor == executor }
            .map { archive.calls.usage($0.agent, day: day) }.reduce(CallUsage(), +)
    }

    func updateSettings(_ edit: (inout NativeSettings) -> Void) {
        edit(&archive.settings)
        persist()
    }

    // MARK: Files a work copy leaves out

    /// Everything a copy of `folder` would leave out, released files included (each row
    /// shows whether it is released), scanned off the main thread.
    nonisolated func survey(folder: String) async -> Result<[WithheldFile], Error> {
        await Task.detached(priority: .utility) {
            Result { try WorkspaceStaging.survey(URL(fileURLWithPath: (folder as NSString).expandingTildeInPath), releases: ReleasedFiles()) }
        }.value
    }

    func isReleased(_ file: WithheldFile) -> Bool { archive.settings.isReleased(file) }

    /// Lets one file's current content into work copies made from now on (or takes that back).
    func setReleased(_ file: WithheldFile, in folder: String, _ released: Bool) {
        guard file.reason.releasable, let digest = file.digest else { return }
        updateSettings { settings in
            settings.releasedFiles.removeAll { $0.digest == digest }
            if released { settings.releasedFiles.append(ReleasedFile(folder: folder, path: file.path, digest: digest)) }
        }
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
    func resetMember(_ agent: MemberID) { members.resetMember(agent) }

    /// Adds a member from a template (or blank) and returns their id.
    @discardableResult
    func addMember(template: MemberTemplate?, executor: Executor, name: String) -> MemberID? {
        members.addMember(template: template, executor: executor, name: name)
    }

    func removeMember(_ agent: MemberID) {
        guard members.removeMember(agent) else { return }
        archiveStore.chatDrafts[agent] = nil
        archiveStore.chatAttachments[agent] = nil
    }

    /// Switches the program a member runs on; their CLI conversations start afresh.
    func setExecutor(_ executor: Executor, for agent: MemberID) { members.setExecutor(executor, for: agent) }

    /// Copies a picked picture into the encrypted store for a member's portrait or avatar.
    func storeMemberImage(_ url: URL) -> ChatAttachment? {
        guard storage == .saved, let persistence else { return nil }
        switch AttachmentImporter(persistence: persistence)
            .importMemberImage(url, language: archive.settings.language, decodes: { NSImage(data: $0) != nil }) {
        case .success(let attachment): return attachment
        case .failure(let failure): statusMessage = failure.message; return nil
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
    var attentionItems: [AttentionItem] { AttentionBuilder.visible(allAttentionItems, dismissed: archive.attentionDismissals) }
    private var allAttentionItems: [AttentionItem] {
        // A dispute the lead is still ruling on isn't the owner's yet.
        AttentionBuilder.items(state: archive, cli: officialCLIStatuses)
            .filter { item in !projectFlow.leadRulings.keys.contains { item.id == "flow-dispute-\($0)" } }
    }
    /// Ignored reminders that would otherwise still show.
    var ignoredAttentionCount: Int { allAttentionItems.count - attentionItems.count }

    /// Hides one reminder until its content changes; nothing it points to is answered or changed.
    func ignoreAttention(_ item: AttentionItem) {
        guard archiveStore.canEdit else { return }
        archive.attentionDismissals = AttentionBuilder.dismissing(item, among: allAttentionItems, dismissed: archive.attentionDismissals)
        persist()
    }

    func showIgnoredAttention() {
        archive.attentionDismissals = [:]
        persist()
    }

    var anythingRunning: Bool { activity.anythingRunning }

    /// 全部中止: stops every member's current work. Nothing is resent.
    func stopAll() {
        for agent in busyAgents { desk.stop(agent: agent) }
        if roomRunning { lounge.stopRoom() }
        if roundtableRunning { roundtable.stopRoundtable() }
        if legacyProjects.projectBusy { legacyProjects.stopProject() }
        if projectFlow.flowRunning { projectFlow.stopFlow() }
        if liveActive { live.stopLiveShow() }
        commandRoom.stopAll()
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

    func backup() {
        guard storage == .saved, let persistence else { return }
        do { let file = try persistence.backup(); statusMessage = "\(t("備份完成")): \(file.path)" }
        catch { statusMessage = "\(t("備份失敗")): \(error.localizedDescription)" }
    }

    func backupFiles() -> [BackupFile] { persistence?.backups() ?? [] }

    /// Reads a backup without changing anything; an error means it can't be restored here.
    func previewBackup(_ file: URL) -> Result<BackupSummary, Error> {
        guard let persistence else { return .failure(WorkspaceError.missing("Application Support/AIROOMNative")) }
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        return Result { try persistence.preview(file) }
    }

    func deleteBackup(_ file: URL) {
        guard storage == .saved, let persistence else { return }
        do { try persistence.deleteBackup(file); statusMessage = t("備份已刪除。") }
        catch { statusMessage = "\(t("刪除失敗")): \(error.localizedDescription)" }
    }

    var canRestore: Bool {
        stateLoaded && persistence != nil && !anythingRunning && !live.obs.showInProgress && memberLife.proposingMemory.isEmpty
    }

    /// The unverified safety copy the owner is asked about before a restore goes on.
    var unverifiedSafetyCopy: URL? { restorer.unverifiedCopy }

    /// The current data is backed up first. Schedules and member chat are paused so nothing
    /// from the restored data starts on its own.
    func restore(from file: URL) {
        replaceState(from: .backup(file))
    }

    func confirmUnverifiedRestore() {
        guard let (source, copy) = restorer.takePendingConfirmation() else { return }
        replaceState(from: source, confirmedUnverifiedCopy: copy)
    }

    /// After a cancel, edits stay in memory and the unverified copy is kept.
    func cancelUnverifiedRestore() {
        guard let copy = restorer.cancelPendingConfirmation() else { return }
        archiveStore.enableMemoryOnlyEditing()
        statusMessage = StudioI18n.t("已取消。接下來的修改只留在這次開啟的 App，不會寫入；原本的資料保留在備份 \(copy.lastPathComponent)。",
                                     "Cancelled. Changes from now on stay in this session and are not saved; the original data is kept in the backup \(copy.lastPathComponent).",
                                     archive.settings.language)
    }

    private func replaceState(from source: StateRestorer.Source, confirmedUnverifiedCopy: URL? = nil) {
        guard let persistence, canRestore else { return }
        let drafts = archiveStore.pendingBackupDrafts()
        switch restorer.replace(from: source, in: persistence, drafts: drafts, confirmedUnverifiedCopy: confirmedUnverifiedCopy) {
        case .restored(let restored, let paused, let message):
            adopt(restored, paused: paused, done: message)
        case .needsConfirmation(let message):
            // Suspend both saving and editing while the owner decides, including on retries.
            archiveStore.suspendSavingForRestore(preserving: drafts)
            statusMessage = message
        case .failed(let message):
            // A confirmed replace that fails leaves the same memory-only state as a cancel.
            if confirmedUnverifiedCopy != nil { archiveStore.enableMemoryOnlyEditing() }
            statusMessage = message
        }
    }

    private func adopt(_ restored: SavedState, paused: Bool, done: String) {
        archiveStore.discardPendingDrafts()
        archive = restored
        archiveStore.storageAvailable = true
        commandRoom.reloadAfterRestore()
        persistence?.prepareWorkspace()
        lounge.reloadAfterRestore()
        roundtable.selectedRoundtableID = nil
        projectFlow.selectedFlowID = nil
        memberImages.removeAll()
        desk.reloadAfterRestore()
        persist()
        if startsBackgroundWork { startAutomationTimer() }
        statusMessage = done + (paused ? t("排程與成員閒聊已暫停，需要時到「排程與直播」重新打開。") : "")
    }

    /// Writes everything, attachments included, to a file sealed with the password.
    func exportPortable(to file: URL, password: String) -> Bool {
        guard storage == .saved, let persistence else {
            statusMessage = StudioI18n.t("目前無法儲存，未匯出檔案。", "Saving is unavailable. No file was exported.", archive.settings.language)
            return false
        }
        do {
            try persistence.exportPortable(to: file, password: password)
            statusMessage = "\(t("匯出完成")): \(file.path)"
            return true
        } catch { statusMessage = "\(t("匯出失敗")): \(error.localizedDescription)"; return false }
    }

    /// Decrypts an export to look at; nothing changes.
    func openPortable(_ file: URL, password: String) -> Result<PortableExport, Error> {
        guard let persistence else { return .failure(WorkspaceError.missing("Application Support/AIROOMNative")) }
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        return Result { try persistence.openPortable(file, password: password) }
    }

    func importPortable(_ export: PortableExport) {
        replaceState(from: .portable(export))
    }

    private func persist() { archiveStore.persist() }
}
