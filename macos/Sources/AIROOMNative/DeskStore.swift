import AppKit
import Combine
import Foundation
import AIROOMCore

@MainActor
final class DeskStore: ObservableObject {
    private let archiveStore: ArchiveStore
    private let activity: AgentActivity
    private let status: WorkbenchStatus
    private let runner: any CLIRunning
    private let workspace: URL
    private let notify: @MainActor (String, String) -> Void
    private var sharedChanges: AnyCancellable?
    private var activeRuns: [MemberID: UUID] = [:]

    /// Pending task-copy changes and undo availability, per topic.
    @Published private(set) var deskChanges: [UUID: [FileChange]] = [:]
    @Published private(set) var deskUndoable: Set<UUID> = []
    @Published private(set) var deskRecoveryNotices: [UUID: DeskWorkspace.RecoveryNotice] = [:]

    private lazy var desk: DeskWorkspace? = persistence.flatMap {
        try? DeskWorkspace(root: $0.root.appendingPathComponent("desk", isDirectory: true))
    }

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
         runner: any CLIRunning, workspace: URL, deskWorkspace: DeskWorkspace? = nil,
         notify: @escaping @MainActor (String, String) -> Void = { _, _ in }) {
        self.archiveStore = archiveStore
        self.activity = activity
        self.status = status
        self.runner = runner
        self.workspace = workspace
        self.notify = notify
        if let deskWorkspace { self.desk = deskWorkspace }
        sharedChanges = Publishers.Merge(archiveStore.objectWillChange, activity.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private var archive: SavedState {
        get { archiveStore.archive }
        set { archiveStore.archive = newValue }
    }

    private var persistence: LocalStateStore? { archiveStore.persistence }
    private var storageAvailable: Bool { archiveStore.storageAvailable }
    private var statusMessage: String? {
        get { status.message }
        set { status.message = newValue }
    }
    private var ownerName: String { archive.settings.ownerName }
    var language: InterfaceLanguage { archive.settings.language }

    func card(_ agent: MemberID) -> MemberCard? { archiveStore.card(agent) }
    func isBusy(_ agent: MemberID) -> Bool { !activity.isDeskIdle(agent) }

    private func executor(of agent: MemberID) -> Executor { archiveStore.executor(of: agent) }
    private func memberName(_ agent: MemberID) -> String { archive.memberName(agent) }
    private func t(_ key: String) -> String { status.text(key, language: language) }
    private func persist() { archiveStore.persist() }

    func loadAfterLaunch() {
        reloadDeskDrafts()
        guard storageAvailable else { return }
        for topic in archive.conversations where topic.workFolder.isEmpty {
            try? desk?.recoverInterruptedRound(topic: topic.id, agent: topic.agent, original: topic.workFolder)
        }
    }

    func reloadAfterRestore() {
        reloadDeskDrafts()
        for agent in archive.members.map(\.agent) {
            if let topic = activeTopic(for: agent) { refreshDesk(topic.id) }
        }
    }

    var chatDrafts: [MemberID: String] {
        get { archiveStore.chatDrafts }
        set { archiveStore.chatDrafts = newValue }
    }
    var chatAttachments: [MemberID: [ChatAttachment]] {
        get { archiveStore.chatAttachments }
        set { archiveStore.chatAttachments = newValue }
    }

    func messages(for agent: MemberID) -> [ChatMessage] {
        index(of: agent).map { archive.conversations[$0].messages } ?? []
    }

    // MARK: Member desk topics
    func activeTopic(for agent: MemberID) -> Conversation? {
        index(of: agent).map { archive.conversations[$0] }
    }

    /// Archived and open topics, newest first.
    func topics(for agent: MemberID) -> [Conversation] {
        archive.conversations.filter { $0.agent == agent }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func newTopic(for agent: MemberID) {
        guard activity.isDeskIdle(agent) else { return }
        archiveStore.flushDraft(agent)
        if let index = index(of: agent) {
            // An untouched empty topic is reused rather than archived.
            if archive.conversations[index].messages.isEmpty { return }
            archive.conversations[index].archived = true
        }
        archive.conversations.append(Conversation(agent: agent))
        archiveStore.loadDraft(agent)
        persist()
    }

    func openTopic(_ id: UUID) {
        guard let target = archive.conversations.firstIndex(where: { $0.id == id }) else { return }
        let agent = archive.conversations[target].agent
        guard activity.isDeskIdle(agent), archive.conversations[target].archived else { return }
        archiveStore.flushDraft(agent)
        if let current = index(of: agent) {
            if archive.conversations[current].messages.isEmpty && archive.conversations[current].draft.isEmpty
                && archive.conversations[current].draftAttachments.isEmpty {
                archive.conversations.remove(at: current)
            } else {
                archive.conversations[current].archived = true
            }
        }
        guard let reopened = archive.conversations.firstIndex(where: { $0.id == id }) else { return }
        archive.conversations[reopened].archived = false
        // Move to the end so index(of:) (last open topic) resolves to it.
        archive.conversations.append(archive.conversations.remove(at: reopened))
        archiveStore.loadDraft(agent)
        persist()
    }

    func renameTopic(_ id: UUID, title: String) {
        guard let index = archive.conversations.firstIndex(where: { $0.id == id }) else { return }
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        archive.conversations[index].title = value.isEmpty ? TopicNaming.defaultTitle : String(value.prefix(60))
        archive.conversations[index].titleLocked = !value.isEmpty
        persist()
    }

    func setTopicModel(_ agent: MemberID, model: String, choices: [ModelChoice]) {
        guard let index = index(of: agent) else { return }
        archive.conversations[index].model = ModelCatalog.sanitize(model)
        let efforts = choices.first(where: { $0.id == model })?.efforts ?? []
        if !archive.conversations[index].effort.isEmpty && !efforts.isEmpty
            && !efforts.contains(archive.conversations[index].effort) {
            archive.conversations[index].effort = ""
        }
        persist()
    }

    func setTopicEffort(_ agent: MemberID, effort: String) {
        guard let index = index(of: agent) else { return }
        archive.conversations[index].effort = ModelCatalog.sanitize(effort)
        persist()
    }

    func draftChanged(_ agent: MemberID) { archiveStore.draftChanged(agent) }

    private func reloadDeskDrafts() {
        chatDrafts.removeAll()
        chatAttachments.removeAll()
        deskChanges.removeAll()
        deskUndoable.removeAll()
        deskRecoveryNotices.removeAll()
        for agent in archive.members.map(\.agent) {
            if !archive.conversations.contains(where: { $0.agent == agent && !$0.archived }) {
                archive.conversations.append(Conversation(agent: agent))
            }
            archiveStore.loadDraft(agent)
        }
    }

    // MARK: Attachments
    func addAttachments(_ urls: [URL], to agent: MemberID) {
        guard storageAvailable, let persistence else { return }
        var list = chatAttachments[agent] ?? []
        for url in urls {
            guard list.count < AttachmentPolicy.maxPerMessage else {
                statusMessage = AttachmentError.tooMany.localizedDescription; break
            }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard values.isRegularFile == true, (values.fileSize ?? 0) <= AttachmentPolicy.maxPDFBytes else {
                    throw AttachmentError.tooLarge(url.lastPathComponent)
                }
                let data = try Data(contentsOf: url)
                let attachment = try AttachmentPolicy.classify(fileName: url.lastPathComponent, data: data)
                if attachment.kind == .pdf && executor(of: agent) == .codex { throw AttachmentError.pdfNotSupported(attachment.fileName) }
                if attachment.kind != .text && !executor(of: agent).acceptsFiles { throw AttachmentError.filesNotSupported(attachment.fileName) }
                try persistence.storeAttachment(data, id: attachment.id)
                list.append(attachment)
            } catch {
                statusMessage = error.localizedDescription
            }
        }
        chatAttachments[agent] = list
        archiveStore.flushDraft(agent)
        persist()
    }

    func removeDraftAttachment(_ id: UUID, from agent: MemberID) {
        chatAttachments[agent]?.removeAll { $0.id == id }
        archiveStore.flushDraft(agent)
        persist()
    }

    func attachmentData(_ id: UUID) -> Data? { try? persistence?.loadAttachment(id: id) }

    func submit(to agent: MemberID) {
        guard storageAvailable, activity.isDeskIdle(agent), let index = index(of: agent),
              let persistence else { return }
        let prompt = (chatDrafts[agent] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let attachments = chatAttachments[agent] ?? []
        guard !prompt.isEmpty || !attachments.isEmpty else { return }
        guard prompt.count <= 30_000 else { statusMessage = t("輸入文字不可超過 30,000 字。"); return }
        let topic = archive.conversations[index]
        let history = topic.messages.filter { !$0.body.isEmpty }
        let needsNewCopy = !topic.workFolder.isEmpty && desk?.hasCompleteCopy(topic: topic.id) != true
        // Images from the last couple of user turns are re-sent so follow-up
        // questions about them still work (each run is a fresh CLI request).
        // Continuing the CLI conversation: earlier images are already in it.
        let resumeID = !needsNewCopy && topic.canContinueSession ? topic.sessionID : nil
        let recent = resumeID != nil ? [] : history.filter { $0.role == .user }.suffix(2).flatMap(\.attachments).filter { $0.kind != .text }
        var files = Array((recent + attachments.filter { $0.kind != .text }).reduce(into: [ChatAttachment]()) { list, item in
            if !list.contains(where: { $0.id == item.id }) { list.append(item) }
        }.suffix(AttachmentPolicy.maxPerMessage))
        if executor(of: agent) == .codex { files.removeAll { $0.kind == .pdf } }
        if !executor(of: agent).acceptsFiles { files.removeAll() } // text only; texts are inlined below
        let texts = attachments.filter { $0.kind == .text }.compactMap { item in
            (try? persistence.loadAttachment(id: item.id)).map { (item, $0) }
        }
        let copyNote = needsNewCopy && !history.isEmpty
            ? StudioI18n.t("工作副本剛從原資料夾重建，請先核對目前檔案。", "The task copy was rebuilt from the original folder. Check the current files first.", archive.settings.language)
            : ""
        let question = [copyNote, prompt.isEmpty ? t("請看附件。") : prompt, AttachmentPolicy.inline(texts)]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        let persona = archive.members.first(where: { $0.agent == agent })?.persona ?? ""
        let profile = MemberPersona.profile(for: agent, in: archive)
        let fullPrompt = PromptBuilder.build(history: history, newQuestion: question,
                                             language: archive.settings.language, canWrite: true,
                                             userName: archive.settings.userName,
                                             persona: persona, profile: profile)
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("airoom-attachments-\(UUID().uuidString)", isDirectory: true)
        var prepared: [PreparedAttachment] = []
        do {
            if !files.isEmpty {
                try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            }
            for item in files {
                let ext = item.kind == .pdf ? "pdf" : (item.fileName as NSString).pathExtension.lowercased()
                let file = scratch.appendingPathComponent("\(item.id.uuidString).\(ext)")
                try persistence.loadAttachment(id: item.id).write(to: file, options: .atomic)
                prepared.append(PreparedAttachment(attachment: item, file: file))
            }
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            statusMessage = error.localizedDescription
            return
        }
        // Rounds may edit the topic's folder: snapshot first so the round can be undone.
        let folder: URL
        do {
            guard let desk else { throw WorkspaceError.missing("desk") }
            try desk.beginRound(topic: topic.id, agent: agent, original: topic.workFolder)
            folder = try desk.workingFolder(topic: topic.id, agent: agent, original: topic.workFolder)
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            statusMessage = "\(t("無法準備工作資料夾")): \(error.localizedDescription)"
            refreshDesk(topic.id)
            return
        }
        // Continue the topic's CLI conversation with just the new message; the full
        // history is the fallback when that conversation can't be resumed.
        let refresh = MemberLife.needsRefresh(seen: topic.sessionProfile, persona: persona, profile: profile)
            ? [MemberLife.refreshNote(persona: persona, profile: profile, ownerName: ownerName)] : []
        let delta = (topic.sessionNotes + refresh + [question]).joined(separator: "\n\n")
        let fingerprint = MemberLife.fingerprint(persona: persona, profile: profile)
        let options = CLIRunOptions(model: topic.model, effort: topic.effort, attachments: prepared,
                                    session: SessionPlan(resumeID: resumeID, fallbackPrompt: fullPrompt))
        let sentPrompt = resumeID != nil ? delta : fullPrompt
        let replyID = UUID(), runID = UUID()
        if topic.messages.isEmpty && !topic.titleLocked {
            archive.conversations[index].title = prompt.isEmpty
                ? (attachments.first?.fileName.prefix(20).description ?? TopicNaming.defaultTitle)
                : TopicNaming.title(from: prompt)
        }
        archive.conversations[index].messages.append(ChatMessage(role: .user, body: prompt, attachments: attachments))
        archive.conversations[index].messages.append(ChatMessage(id: replyID, role: .assistant, body: t("執行中……若中斷，請自行確認是否已完成。")))
        archive.conversations[index].updatedAt = .now
        chatDrafts[agent] = ""
        chatAttachments[agent] = []
        archiveStore.flushDraft(agent)
        activity.busyAgents.insert(agent)
        runner.reserve(runID)
        activeRuns[agent] = runID
        persist()
        var settings = archive.settings
        settings.workspacePath = folder.path
        let topicID = topic.id
        Task { [self] in
            defer { try? FileManager.default.removeItem(at: scratch) }
            defer { refreshDesk(topicID) }
            do {
                // A task copy of another folder: say what it lacks (the personal folder isn't filtered).
                var sentPrompt = sentPrompt, options = options
                if !topic.workFolder.isEmpty {
                    sentPrompt = await WorkspaceStaging.promptWithWithheldFiles(sentPrompt, folder: topic.workFolder)
                    options.session?.fallbackPrompt = await WorkspaceStaging.promptWithWithheldFiles(fullPrompt, folder: topic.workFolder)
                }
                let result = try await runner.runDetailed(id: runID, agent: agent, prompt: sentPrompt,
                                                          settings: settings, fallbackWorkspace: workspace,
                                                          access: .stagedWrite, options: options) { [weak self] text in
                    Task { @MainActor [weak self] in
                        self?.updateReply(agent: agent, replyID: replyID, text: text)
                    }
                }
                updateReply(agent: agent, replyID: replyID, text: result.text, force: true)
                setReplyModel(agent: agent, replyID: replyID,
                              model: result.model ?? (options.model.isEmpty ? nil : options.model))
                updateTopicSession(topicID, sessionID: result.sessionID, through: replyID, profile: fingerprint)
                notify("\(memberName(agent)) \(t("回覆了"))", result.text)
            } catch {
                updateReply(agent: agent, replyID: replyID, text: "\(t("執行失敗／結果尚待確認")): \(error.localizedDescription)", force: true)
                // An unconfirmed exchange may or may not be in the CLI conversation: start fresh next time.
                updateTopicSession(topicID, sessionID: nil, through: nil)
                notify("\(memberName(agent)) \(t("的回覆未完成"))", t("結果待核對，沒有自動重送。"))
            }
            do { try desk?.finishRound(topic: topicID, agent: agent, original: topic.workFolder) }
            catch { statusMessage = error.localizedDescription }
            activeRuns.removeValue(forKey: agent)
            activity.busyAgents.remove(agent)
            persist()
        }
    }

    // MARK: Member desk folders
    func deskFolderURL(for agent: MemberID) -> URL? {
        guard let topic = activeTopic(for: agent), let desk else { return nil }
        return topic.workFolder.isEmpty ? try? desk.personalFolder(agent)
            : (desk.hasCopy(topic: topic.id) ? desk.staging.workingDirectory(topic.id) : URL(fileURLWithPath: topic.workFolder))
    }

    func refreshDesk(_ topicID: UUID) {
        guard let desk, let topic = archive.conversations.first(where: { $0.id == topicID }) else { return }
        let notice = desk.recoveryNotice(topic: topicID, agent: topic.agent, original: topic.workFolder)
        deskRecoveryNotices[topicID] = notice
        if notice != nil {
            deskChanges.removeValue(forKey: topicID)
            deskUndoable.remove(topicID)
            return
        }
        deskChanges[topicID] = (try? desk.changes(topic: topicID)) ?? []
        if desk.canUndo(topic: topicID) { deskUndoable.insert(topicID) } else { deskUndoable.remove(topicID) }
    }

    func recoverDesk(_ agent: MemberID) {
        guard activity.isDeskIdle(agent), let topic = activeTopic(for: agent), let desk else { return }
        do {
            let result = try desk.recover(topic: topic.id, agent: agent, original: topic.workFolder)
            statusMessage = StudioI18n.t("已回復到中斷的操作之前。", "Recovered the state before the interrupted operation.", archive.settings.language)
            reportDiscard(result, prefix: statusMessage)
        } catch { statusMessage = error.localizedDescription }
        refreshDesk(topic.id)
    }

    func revealDeskRecovery(_ journal: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([journal])
    }

    func finishManualDeskRecovery(_ agent: MemberID, topicID: UUID, notice: DeskWorkspace.RecoveryNotice) {
        guard activity.isDeskIdle(agent), let topic = activeTopic(for: agent), topic.id == topicID, let desk else { return }
        defer { refreshDesk(topicID) }
        do {
            let result = try desk.finishManualRecovery(topic: topicID, agent: agent, original: topic.workFolder, notice: notice)
            let language = archive.settings.language
            if !result.remainingSnapshots.isEmpty {
                statusMessage = StudioI18n.t("復原資料尚未全部移到垃圾桶，請再試一次。", "Some recovery files are still in place. Try again.", language)
            } else if desk.recoveryJournal(topic: topicID) == nil {
                statusMessage = StudioI18n.t("話題已解鎖。", "The topic is unlocked.", language)
            } else {
                statusMessage = StudioI18n.t("這份復原紀錄已處理，話題還有其他待處理的紀錄。", "This recovery record is cleared. Another record still needs attention.", language)
            }
            reportDiscard(result, prefix: statusMessage)
            if !topic.workFolder.isEmpty, !desk.hasCompleteCopy(topic: topicID) {
                updateTopicSession(topicID, sessionID: nil, through: nil)
                persist()
            }
        } catch { statusMessage = error.localizedDescription }
    }

    /// nil = personal folder. A topic with unapplied copy changes must apply or discard first.
    func setTopicFolder(_ agent: MemberID, to url: URL?) {
        guard activity.isDeskIdle(agent), let index = index(of: agent), let desk else { return }
        let topic = archive.conversations[index]
        if !(deskChanges[topic.id] ?? []).isEmpty {
            statusMessage = t("工作副本還有未套用的變更，請先「應用到原資料夾」或「丟棄工作副本」。")
            return
        }
        do { reportDiscard(try desk.discard(topic: topic.id)) }
        catch { statusMessage = error.localizedDescription; return }
        archive.conversations[index].workFolder = url?.standardizedFileURL.path ?? ""
        archive.conversations[index].sessionID = nil // a different folder starts a new CLI conversation
        refreshDesk(topic.id)
        persist()
    }

    func applyDeskChanges(_ agent: MemberID) {
        guard activity.isDeskIdle(agent), let topic = activeTopic(for: agent), !topic.workFolder.isEmpty, let desk else { return }
        do {
            let applied = try desk.apply(topic: topic.id, original: topic.workFolder)
            statusMessage = "\(t("已應用到原資料夾")): \(applied.count) \(t("個檔案"))"
        } catch { statusMessage = "\(t("拒絕寫入，請檢查差異及衝突")): \(error.localizedDescription)" }
        refreshDesk(topic.id)
    }

    struct InterruptedUndoReview: Identifiable {
        let id: UUID
        let changes: [FileChange]
    }

    func requestDeskUndo(_ agent: MemberID) -> InterruptedUndoReview? {
        guard activity.isDeskIdle(agent), let topic = activeTopic(for: agent), let desk else { return nil }
        do {
            if let changes = try desk.interruptedUndoChanges(topic: topic.id), !changes.isEmpty {
                return InterruptedUndoReview(id: topic.id, changes: changes)
            }
            undoDeskRound(agent, topicID: topic.id)
        } catch { statusMessage = error.localizedDescription }
        return nil
    }

    func undoDeskRound(_ agent: MemberID, topicID: UUID, reviewedPaths: Set<String>? = nil) {
        guard activity.isDeskIdle(agent), let index = index(of: agent), let desk else { return }
        let topic = archive.conversations[index]
        guard topic.id == topicID else { return }
        do {
            try desk.undoRound(topic: topic.id, agent: agent, original: topic.workFolder, reviewedPaths: reviewedPaths)
            let language = archive.settings.language
            if let reviewedPaths {
                let note = StudioI18n.t("使用者已撤銷選取檔案的變更，請先核對工作資料夾。",
                                        "The user reverted selected file changes. Check the working folder before continuing.", language)
                archive.conversations[index].sessionNotes.append(note)
                statusMessage = StudioI18n.t("已撤銷選取的 \(reviewedPaths.count) 個檔案。", "Reverted \(reviewedPaths.count) selected files.", language)
            } else {
                if let last = archive.conversations[index].messages.lastIndex(where: { $0.role == .assistant }) {
                    archive.conversations[index].messages[last].body += "\n\n— " + t("已撤銷這一輪的檔案變更") + " —"
                }
                // The CLI conversation still remembers those edits; tell it before the next message.
                archive.conversations[index].sessionNotes.append(t("（系統說明：你上一輪對檔案做的修改已被使用者撤銷，資料夾已恢復到那一輪之前的樣子。）"))
                statusMessage = t("已恢復到這一輪開始前的樣子。")
            }
            persist()
        } catch { statusMessage = "\(t("無法撤銷")): \(error.localizedDescription)" }
        refreshDesk(topic.id)
    }

    func discardDeskCopy(_ agent: MemberID) {
        guard activity.isDeskIdle(agent), let topic = activeTopic(for: agent), let desk else { return }
        do { reportDiscard(try desk.discard(topic: topic.id)) } catch { statusMessage = error.localizedDescription }
        refreshDesk(topic.id)
    }

    private func reportDiscard(_ result: DeskWorkspace.DiscardResult, prefix: String? = nil) {
        let language = archive.settings.language
        var lines: [String] = []
        if !result.trashedSnapshots.isEmpty {
            lines.append(StudioI18n.t("舊快照已移到垃圾桶", "Old snapshots moved to Trash", language))
            lines.append(contentsOf: result.trashedSnapshots.map(\.path))
        }
        if !result.remainingSnapshots.isEmpty {
            lines.append(StudioI18n.t("無法移到垃圾桶，舊快照保留在原處", "Old snapshots could not be moved to Trash and remain in place", language))
            lines.append(contentsOf: result.remainingSnapshots.map(\.path))
        }
        if !lines.isEmpty { statusMessage = ([prefix].compactMap { $0 } + lines).joined(separator: "\n") }
    }

    private func updateTopicSession(_ topicID: UUID, sessionID: String?, through: UUID?, profile: String? = nil) {
        guard let index = archive.conversations.firstIndex(where: { $0.id == topicID }) else { return }
        archive.conversations[index].sessionID = sessionID
        archive.conversations[index].sessionThrough = sessionID == nil ? nil : through
        archive.conversations[index].sessionProfile = sessionID == nil ? nil : profile
        archive.conversations[index].sessionNotes = []
    }

    private func setReplyModel(agent: MemberID, replyID: UUID, model: String?) {
        guard let model, let conversation = archive.conversations.firstIndex(where: {
            $0.agent == agent && $0.messages.contains(where: { $0.id == replyID })
        }), let message = archive.conversations[conversation].messages.firstIndex(where: { $0.id == replyID }) else { return }
        archive.conversations[conversation].messages[message].modelUsed = String(model.prefix(80))
    }

    func stop(agent: MemberID) {
        if let id = activeRuns[agent] {
            if runner.cancel(id: id) {
                statusMessage = "\(t("已要求停止")) \(memberName(agent)). \(t("尚未確認的工作結果不會自動重送。"))"
            } else {
                statusMessage = t("程序可能已經結束，請檢查本輪回覆。")
            }
        }
    }

    private func updateReply(agent: MemberID, replyID: UUID, text: String, force: Bool = false) {
        guard let index = index(of: agent),
              let replyIndex = archive.conversations[index].messages.firstIndex(where: { $0.id == replyID }) else { return }
        let old = archive.conversations[index].messages[replyIndex].body
        // Main actor callbacks may arrive out of order; prefer the latest substantial stream frame.
        if force || text.count >= old.count || old == t("執行中……若中斷，請自行確認是否已完成。") {
            archive.conversations[index].messages[replyIndex].body = text
        }
        archive.conversations[index].updatedAt = .now
    }

    private func index(of agent: MemberID) -> Int? { archiveStore.openTopicIndex(for: agent) }
}
