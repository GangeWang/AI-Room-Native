import Combine
import Foundation
import SwiftUI
import AIROOMCore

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
    private let status: WorkbenchStatus
    private let activity: AgentActivity
    private var sharedStateChanges: AnyCancellable?

    var archive: SavedState {
        get { archiveStore.archive }
        set { archiveStore.archive = newValue }
    }
    var storageAvailable: Bool { archiveStore.storageAvailable }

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

    /// A newer release on GitHub the owner hasn't skipped (see UpdateReminder.swift).
    @Published var availableUpdate: ReleaseInfo?
    @Published var updateChecking = false
    /// The result of the last check the owner asked for.
    @Published var updateStatus: String?
    @Published var officialCLIStatuses: [Executor: OfficialCLIStatus] = [:]
    /// Live model catalogs reported by each official CLI (refreshed on launch).
    @Published var modelCatalogs: [Executor: [ModelChoice]] = [:]
    @Published var modelCatalogLoading: Set<Executor> = []
    /// Desk topics a member is reading for memory proposals.
    @Published var proposingMemory: Set<UUID> = []
    /// Member card to open on the members page (from a needs-attention item).
    @Published var focusedMember: MemberID?
    /// Bumped by Settings… (⌘,) in the app menu; the window then shows the settings page.
    @Published var settingsRequest = 0

    private func t(_ key: String) -> String { status.text(key, language: archive.settings.language) }
    private var persistence: LocalStateStore? { archiveStore.persistence }
    private let startsBackgroundWork: Bool
    private let notify: @MainActor (String, String) -> Void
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
        self.notify = notify
        let archiveStore = ArchiveStore(persistence: store, runner: runner, status: status)
        self.archiveStore = archiveStore
        self.startsBackgroundWork = startsBackgroundWork
        self.runner = runner
        let root = store?.root ?? FileManager.default.temporaryDirectory
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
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
        self.desk = DeskStore(archiveStore: archiveStore, activity: activity, status: status, runner: runner,
                              workspace: workspace, deskWorkspace: deskWorkspace, notify: notify)
        // Existing views still observe the workbench. Forward each child's
        // will-change event synchronously while these property bridges exist.
        sharedStateChanges = Publishers.Merge4(archiveStore.objectWillChange, activity.objectWillChange,
                                               status.objectWillChange, quotas.objectWillChange)
            .merge(with: projectFlow.$leadRulings.dropFirst().map { _ in () })
            .sink { [weak self] _ in self?.objectWillChange.send() }
        archiveStore.loadInBackground { [weak self] result in self?.finishLoading(result) }
    }

    private func startAutomationTimer() {
        automation.start { [weak self] now in self?.projectFlow.flowQuotaTick(now: now) }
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
        for roomIndex in archive.rooms.indices {
            for entryIndex in archive.rooms[roomIndex].entries.indices
                where archive.rooms[roomIndex].entries[entryIndex].delivery == .inProgress {
                archive.rooms[roomIndex].entries[entryIndex].delivery = .interrupted
                archive.rooms[roomIndex].entries[entryIndex].body = "Interrupted by app restart; previous result was not confirmed."
            }
        }
        legacyProjects.recoverInterruptedRuns()
        if storageAvailable {
            try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        }
        desk.loadAfterLaunch()
        if storageAvailable { persist() }
        guard startsBackgroundWork else { return }
        if storageAvailable { startAutomationTimer(); windowOpened() }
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
    func modelChoices(for agent: MemberID) -> [ModelChoice] {
        let executor = executor(of: agent)
        let live = modelCatalogs[executor] ?? []
        if executor == .deepseek { return DeepSeekHarness.models }
        if executor == .zcode { return ZCode.modelChoices() }
        return live.isEmpty && executor == .claude ? ModelCatalog.claude : live
    }

    /// New models appear without an app update: each CLI is asked again on
    /// launch and whenever the user picks "Refresh model list".
    func refreshModelCatalogs(_ agents: [Executor] = Executor.allCases) {
        let settings = archive.settings
        // DeepSeek's two models are fixed by DeepSeek Harness's official route.
        for agent in agents where agent != .deepseek && agent != .zcode && !modelCatalogLoading.contains(agent) {
            modelCatalogLoading.insert(agent)
            Task {
                do {
                    let models = agent == .claude ? try await runner.claudeModels(settings: settings)
                        : agent == .antigravity ? try await runner.antigravityModels(settings: settings)
                        : try await runner.codexModels(settings: settings)
                    if !models.isEmpty { modelCatalogs[agent] = models }
                } catch {
                    // Keep the previous list; the picker still offers the CLI default.
                }
                modelCatalogLoading.remove(agent)
            }
        }
    }

    func updateMember(_ member: MemberCard) {
        guard let idx = archive.members.firstIndex(where: { $0.id == member.id }) else { return }
        archive.members[idx] = member.normalized()
        persist()
    }

    /// Back to the card's starting point: persona, memories, life, pictures and defaults are
    /// cleared; an added member gets its template's name, intro and color again. The program stays.
    func resetMember(_ agent: MemberID) {
        guard storageAvailable, let index = memberIndex(agent) else { return }
        let old = archive.members[index]
        var fresh = agent.isBuiltIn ? MemberCard(id: old.id, agent: agent, executor: old.executor, enabled: old.enabled)
            : MemberCard.added(from: old.look, executor: old.executor)
        fresh.id = old.id; fresh.agent = agent; fresh.enabled = old.enabled
        archive.members[index] = fresh
        persist()
    }

    /// Adds a member from a template (or blank) and returns their id.
    @discardableResult
    func addMember(template: MemberTemplate?, executor: Executor, name: String) -> MemberID? {
        guard storageAvailable else { return nil }
        var card = MemberCard.added(from: template, executor: executor)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { card.name = trimmed }
        archive.addMember(card)
        persist()
        return card.agent
    }

    func removeMember(_ agent: MemberID) {
        guard storageAvailable else { return }
        guard activity.isDeskIdle(agent) else { statusMessage = t("這位成員正在工作，請先停止。"); return }
        do {
            try archive.removeMember(agent)
            archiveStore.chatDrafts[agent] = nil
            archiveStore.chatAttachments[agent] = nil
            persist()
        } catch { statusMessage = error.localizedDescription }
    }

    /// Switches the program a member runs on; their CLI conversations start afresh.
    func setExecutor(_ executor: Executor, for agent: MemberID) {
        guard storageAvailable else { return }
        guard activity.isDeskIdle(agent) else { statusMessage = t("這位成員正在工作，請先停止。"); return }
        archive.setExecutor(executor, for: agent)
        persist()
    }

    /// Copies a picked picture into the encrypted store for a member's portrait or avatar.
    func storeMemberImage(_ url: URL) -> ChatAttachment? {
        guard let persistence else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), data.count <= 8 * 1_048_576 else {
            statusMessage = t("圖片需在 8 MB 以內。"); return nil
        }
        guard let type = GeneratedImages.imageType(data), NSImage(data: data) != nil else {
            statusMessage = t("只支援 PNG、JPG 或 WebP 圖片。"); return nil
        }
        let attachment = ChatAttachment(fileName: url.lastPathComponent, kind: .image, mediaType: type.mediaType, byteCount: data.count)
        do { try persistence.storeAttachment(data, id: attachment.id) }
        catch { statusMessage = error.localizedDescription; return nil }
        return attachment
    }

    /// A member's uploaded picture, decrypted once.
    func memberImage(_ attachment: ChatAttachment?) -> NSImage? {
        guard let attachment else { return nil }
        if let cached = memberImages[attachment.id] { return cached }
        guard let data = try? persistence?.loadAttachment(id: attachment.id), let image = NSImage(data: data) else { return nil }
        memberImages[attachment.id] = image
        return image
    }

    private var ownerName: String { archive.settings.ownerName }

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
        guard storageAvailable else { return }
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
    }

    /// Opens the official CLI's own login in Terminal; AIROOM never sees credentials.
    func openOfficialLogin(for agent: Executor) {
        // DeepSeek Harness keeps its API key in its own settings, not a terminal login.
        if agent == .deepseek || agent == .zcode { openVendorDesktop(executor: agent); return }
        do {
            let binary = try CommandPlan.resolveExecutable(agent: agent, settings: archive.settings)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-login", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let script = folder.appendingPathComponent("\(agent.executableName)-login.command")
            try LoginScript.contents(agent: agent, executable: binary).write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            NSWorkspace.shared.open(script)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func backup() {
        do { guard let persistence else { return }; let file = try persistence.backup(); statusMessage = "\(t("備份完成")): \(file.path)" }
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
        do { try persistence?.deleteBackup(file); statusMessage = t("備份已刪除。") }
        catch { statusMessage = "\(t("刪除失敗")): \(error.localizedDescription)" }
    }

    var canRestore: Bool {
        stateLoaded && persistence != nil && !anythingRunning && !live.obs.showInProgress && proposingMemory.isEmpty
    }

    private enum RestoreSource {
        case backup(URL)
        case portable(PortableExport)
    }
    private var pendingRestore: RestoreSource?
    @Published private(set) var unverifiedSafetyCopy: URL?

    /// The current data is backed up first. Schedules and member chat are paused so nothing
    /// from the restored data starts on its own.
    func restore(from file: URL) {
        replaceState(from: .backup(file))
    }

    func confirmUnverifiedRestore() {
        guard let source = pendingRestore, let copy = unverifiedSafetyCopy else { return }
        cancelUnverifiedRestore()
        replaceState(from: source, confirmedUnverifiedCopy: copy)
    }

    func cancelUnverifiedRestore() {
        pendingRestore = nil
        unverifiedSafetyCopy = nil
    }

    private func replaceState(from source: RestoreSource, confirmedUnverifiedCopy: URL? = nil) {
        guard let persistence, canRestore else { return }
        let drafts = archiveStore.pendingBackupDrafts()
        do {
            var paused = false
            let prepare: (inout SavedState) -> Void = { paused = Self.prepareRestoredState(&$0) }
            let restored: SavedState
            let done: String
            switch source {
            case .backup(let file):
                let scoped = file.startAccessingSecurityScopedResource()
                defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                restored = try persistence.restore(from: file, confirmedUnverifiedCopy: confirmedUnverifiedCopy,
                                                   drafts: drafts, prepare: prepare)
                done = StudioI18n.t("恢復完成，請重新核對各 CLI 登入狀態。",
                                    "Restore complete. Check the CLI sign-ins on this Mac.", archive.settings.language)
            case .portable(let export):
                restored = try persistence.importPortable(export, confirmedUnverifiedCopy: confirmedUnverifiedCopy,
                                                          drafts: drafts, prepare: prepare)
                done = t("匯入完成，原本的資料已先備份。請在這台 Mac 重新登入各 CLI。")
            }
            let result = confirmedUnverifiedCopy == nil ? done :
                StudioI18n.t("資料替換完成，原始副本仍保存在備份清單。", "Data replaced. The raw copy is still in the backup list.", archive.settings.language)
            adopt(restored, paused: paused, done: result)
        } catch LocalBackupError.unverifiedSafetyBackup(let file) {
            // A previously scheduled draft save must not replace the unreadable file while the user decides.
            archiveStore.cancelDraftSave()
            archiveStore.storageAvailable = false
            pendingRestore = source
            unverifiedSafetyCopy = file
            statusMessage = LocalBackupError.unverifiedSafetyBackup(file).localizedDescription
        } catch {
            statusMessage = StudioI18n.t("無法替換目前資料", "Could not replace current data", archive.settings.language)
                + " · " + error.localizedDescription
        }
    }

    /// Prepare before the first write of the restored state.
    private static func prepareRestoredState(_ state: inout SavedState) -> Bool {
        let paused = state.autoChat.enabled || state.dailyOpening.enabled || state.schedules.contains(where: \.enabled)
        state.autoChat.enabled = false
        state.dailyOpening.enabled = false
        for index in state.schedules.indices { state.schedules[index].enabled = false }
        if state.rooms.isEmpty { state.rooms = [TeamRoom()] }
        return paused
    }

    private func adopt(_ restored: SavedState, paused: Bool, done: String) {
        archiveStore.discardPendingDrafts()
        archive = restored
        archiveStore.storageAvailable = true
        try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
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
        guard let persistence else { return false }
        do {
            try persistence.exportPortable(password: password).write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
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


// MARK: Member memory and daily life
extension WorkbenchModel {
    private func memberIndex(_ agent: MemberID) -> Int? { archive.members.firstIndex(where: { $0.agent == agent }) }

    /// Applies a change to a member's memory entries; refused (with a reason) when it breaks the limits.
    @discardableResult
    func editMemories(_ agent: MemberID, _ change: (inout [MemoryEntry]) -> Void) -> Bool {
        guard storageAvailable, let index = memberIndex(agent) else { return false }
        var entries = archive.members[index].memories
        change(&entries)
        entries.removeAll { $0.text.isEmpty }
        do { try MemberLife.validate(entries) }
        catch { statusMessage = error.localizedDescription; return false }
        archive.members[index].memories = entries
        persist()
        return true
    }

    func addMemory(_ agent: MemberID, text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        return editMemories(agent) { $0.append(MemoryEntry(text: text, source: .manual)) }
    }

    func updateMemory(_ agent: MemberID, id: UUID, text: String) -> Bool {
        editMemories(agent) { entries in
            guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard entries[i].text != text else { return }
            entries[i].text = text
            entries[i].updatedAt = .now
        }
    }

    func importMemories(_ agent: MemberID, _ candidates: [MemoryCandidate]) {
        guard storageAvailable, let index = memberIndex(agent) else { return }
        var entries = archive.members[index].memories
        do {
            let off = try MemberLife.add(candidates, source: .imported, to: &entries)
            archive.members[index].memories = entries
            persist()
            statusMessage = off > 0
                ? t("已匯入；其中 \(off) 條超過啟用上限，先關閉保存，精簡後可再打開。")
                : t("已匯入 \(candidates.count) 條記憶。")
        } catch { statusMessage = error.localizedDescription }
    }

    /// Asks the topic's member which facts are worth keeping; they wait on the card for the owner.
    func proposeMemories(topicID: UUID) {
        guard storageAvailable, let topic = archive.conversations.first(where: { $0.id == topicID }),
              activity.isDeskIdle(topic.agent), !proposingMemory.contains(topicID),
              let member = archive.members.first(where: { $0.agent == topic.agent }),
              topic.messages.contains(where: { $0.role == .assistant && !$0.body.isEmpty }) else { return }
        proposingMemory.insert(topicID)
        let prompt = MemberLife.proposalPrompt(member: member, topic: topic, ownerName: ownerName)
        let settings = archive.settings
        Task {
            defer { proposingMemory.remove(topicID) }
            do {
                let text = try await runner.run(agent: topic.agent, prompt: String(prompt.prefix(30_000)), settings: settings,
                                                fallbackWorkspace: workspace, onUpdate: { _ in })
                guard let index = memberIndex(topic.agent) else { return }
                let known = Set((archive.members[index].memories + archive.members[index].memoryProposals).map(\.text))
                let fresh = MemberLife.parseProposals(text).filter { !known.contains($0) }
                guard !fresh.isEmpty else { statusMessage = t("\(member.name) 覺得這個話題沒有需要長期記住的事。"); return }
                let origin = "\(member.name) · 話題「\(topic.title)」"
                archive.members[index].memoryProposals += fresh.map { MemoryEntry(text: $0, source: .proposed, origin: origin) }
                persist()
                statusMessage = t("\(member.name) 提議了 \(fresh.count) 條記憶，到「成員」頁確認。")
                notify(t("\(member.name) 提議了新的記憶"), fresh.joined(separator: "\n"))
            } catch {
                statusMessage = t("記憶提議沒有完成：\(error.localizedDescription)")
            }
        }
    }

    func resolveProposal(_ agent: MemberID, id: UUID, keep: Bool) {
        guard let index = memberIndex(agent),
              let proposal = archive.members[index].memoryProposals.first(where: { $0.id == id }) else { return }
        if keep {
            var entry = proposal
            entry.createdAt = .now
            guard editMemories(agent, { $0.append(entry) }) else { return }
        }
        archive.members[index].memoryProposals.removeAll { $0.id == id }
        persist()
    }

    /// Routine, quirks, relations and talkativeness, trimmed to their limits.
    func updateLife(_ agent: MemberID, _ change: (inout MemberCard) -> Void) {
        guard storageAvailable, let index = memberIndex(agent) else { return }
        var card = archive.members[index]
        change(&card)
        // Bounded but not reflowed, so typing a space between words still works; prompts trim.
        card.routine = card.routine.reduce(into: [:]) { result, item in
            let value = String(item.value.replacingOccurrences(of: "\n", with: " ").prefix(MemberLife.routineLimit))
            if RoutinePeriod(rawValue: item.key) != nil, !value.trimmingCharacters(in: .whitespaces).isEmpty { result[item.key] = value }
        }
        var seen = Set<String>()
        card.quirks = card.quirks.map { MemberLife.clean($0, max: MemberLife.quirkLimit) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(MemberLife.quirksMax).map { $0 }
        var related = Set<MemberID>()
        card.relations = card.relations.map { MemberRelation(agent: $0.agent, text: String($0.text.replacingOccurrences(of: "\n", with: " ").prefix(MemberLife.relationLimit))) }
            .filter { $0.agent != agent && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty && related.insert($0.agent).inserted }
        archive.members[index] = card
        persist()
    }

    /// The window was opened (or the app brought forward): the first time each day, one member greets.
    func windowOpened(now: Date = .now) {
        checkForUpdates(manual: false, now: now)
        lounge.handleWindowOpened(now: now)
    }

}
