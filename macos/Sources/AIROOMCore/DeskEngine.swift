import Foundation

/// Everything a member desk uses from outside itself, passed in so tests can use stand-ins.
public struct DeskServices {
    public var runner: any CLITaskRunning
    /// The working folder calls fall back to when the settings name none.
    public var workspace: URL
    /// What is running across the app; features that must not overlap check it here.
    public var activity: ActivityState
    /// A line for the status bar.
    public var report: @MainActor (String) -> Void
    /// Something the owner should see now: a title and a line.
    public var notify: @MainActor (String, String) -> Void

    public init(runner: any CLITaskRunning, workspace: URL,
                activity: ActivityState,
                report: @escaping @MainActor (String) -> Void = { _ in },
                notify: @escaping @MainActor (String, String) -> Void = { _, _ in }) {
        self.runner = runner
        self.workspace = workspace
        self.activity = activity
        self.report = report
        self.notify = notify
    }
}

/// Runs the member desks: one open topic per member, each round in a task copy of
/// its folder that can be applied, undone, discarded or recovered.
/// The composer (drafts, picked files) belongs to the app.
@MainActor
public final class DeskEngine: SavedStateBacked, StoppableWork {
    let state: any SavedStateHolding
    private let services: DeskServices
    // An accepted stop ends streaming, but the runner still owns its task copy until cleanup.
    private enum Run: Equatable {
        case running(UUID)
        case stopping
    }
    private var activeRuns: [MemberID: Run] = [:]
    // Even looking up a personal folder can create directories. Keep the lazy workspace
    // for later recovery, but do not open or use it while writes are suspended.
    private var desk: DeskWorkspace? { state.storageAvailable ? workspace : nil }
    private lazy var workspace: DeskWorkspace? = state.persistence.flatMap {
        try? DeskWorkspace(root: $0.root.appendingPathComponent("desk", isDirectory: true))
    }

    /// Pending task-copy changes, undo availability and recovery notices, per topic.
    public private(set) var changes: [UUID: [FileChange]] = [:] { willSet { onDeskWillChange?() } }
    public private(set) var undoable: Set<UUID> = [] { willSet { onDeskWillChange?() } }
    public private(set) var recoveryNotices: [UUID: DeskWorkspace.RecoveryNotice] = [:] { willSet { onDeskWillChange?() } }
    /// Called before the desk state above changes, so the app can redraw.
    public var onDeskWillChange: (() -> Void)?

    public init(state: any SavedStateHolding, services: DeskServices, deskWorkspace: DeskWorkspace? = nil) {
        self.state = state
        self.services = services
        if let deskWorkspace { workspace = deskWorkspace }
    }

    private var ownerName: String { archive.settings.ownerName }
    private var language: InterfaceLanguage { archive.settings.language }
    private func pick(_ zh: String, _ en: String) -> String { language == .english ? en : zh }
    func idle(_ agent: MemberID) -> Bool { services.activity.isDeskIdle(agent) }
    private func index(of agent: MemberID) -> Int? { archive.openTopicIndex(for: agent) }
    package func activeTopic(for agent: MemberID) -> Conversation? { index(of: agent).map { archive.conversations[$0] } }

    // MARK: Launch and restore

    /// Forgets the cached desk state and gives every member an open topic (not saved yet).
    public func resetForReload() {
        changes.removeAll()
        undoable.removeAll()
        recoveryNotices.removeAll()
        for agent in archive.members.map(\.agent)
        where index(of: agent) == nil {
            archive.conversations.append(Conversation(agent: agent))
        }
    }

    /// Rounds a quit interrupted in the personal folders are rolled back.
    public func recoverInterruptedRounds() {
        guard state.storageAvailable else { return }
        for topic in archive.conversations where topic.workFolder.isEmpty {
            try? desk?.recoverInterruptedRound(topic: topic.id, agent: topic.agent, original: topic.workFolder)
        }
    }

    // MARK: Topics

    /// Archives the open topic and opens a new one. Returns false when nothing changed:
    /// the member is busy, or the open topic is still empty and is reused.
    @discardableResult
    public func newTopic(for agent: MemberID) -> Bool {
        guard state.canEdit, idle(agent) else { return false }
        if let index = index(of: agent) {
            // An untouched empty topic is reused rather than archived.
            if archive.conversations[index].messages.isEmpty { return false }
            archive.conversations[index].archived = true
        }
        archive.conversations.append(Conversation(agent: agent))
        persist()
        return true
    }

    func reopenableMember(for id: UUID) -> MemberID? {
        guard state.canEdit, let topic = archive.conversations.first(where: { $0.id == id }),
              topic.archived, idle(topic.agent) else { return nil }
        return topic.agent
    }

    /// Reopens an archived topic. Returns its member, or nil when nothing changed.
    @discardableResult
    public func openTopic(_ id: UUID) -> MemberID? {
        guard let agent = reopenableMember(for: id) else { return nil }
        if let current = index(of: agent) {
            if archive.conversations[current].messages.isEmpty && archive.conversations[current].draft.isEmpty
                && archive.conversations[current].draftAttachments.isEmpty {
                archive.conversations.remove(at: current)
            } else {
                archive.conversations[current].archived = true
            }
        }
        guard let reopened = archive.conversations.firstIndex(where: { $0.id == id }) else { return nil }
        archive.conversations[reopened].archived = false
        // Move to the end so index(of:) (last open topic) resolves to it.
        archive.conversations.append(archive.conversations.remove(at: reopened))
        persist()
        return agent
    }

    public func renameTopic(_ id: UUID, title: String) {
        guard state.canEdit, let index = archive.conversations.firstIndex(where: { $0.id == id }) else { return }
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        archive.conversations[index].title = value.isEmpty ? TopicNaming.defaultTitle : String(value.prefix(60))
        archive.conversations[index].titleLocked = !value.isEmpty
        persist()
    }

    public func setTopicModel(_ agent: MemberID, model: String, choices: [ModelChoice]) {
        guard state.canEdit, let index = index(of: agent) else { return }
        archive.conversations[index].model = ModelCatalog.sanitize(model)
        let efforts = choices.first(where: { $0.id == model })?.efforts ?? []
        if !archive.conversations[index].effort.isEmpty && !efforts.isEmpty
            && !efforts.contains(archive.conversations[index].effort) {
            archive.conversations[index].effort = ""
        }
        persist()
    }

    public func setTopicEffort(_ agent: MemberID, effort: String) {
        guard state.canEdit, let index = index(of: agent) else { return }
        archive.conversations[index].effort = ModelCatalog.sanitize(effort)
        persist()
    }

    // MARK: Rounds

    /// Sends the owner's message (and attachments already in the sealed store) to the member.
    /// Returns true once the round has started; the topic's saved draft is cleared then.
    @discardableResult
    public func submit(_ text: String, attachments: [ChatAttachment], to agent: MemberID) -> Bool {
        guard state.storageAvailable, idle(agent), let index = index(of: agent),
              let persistence = state.persistence else { return false }
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty || !attachments.isEmpty else { return false }
        guard prompt.count <= 30_000 else { services.report(t("輸入文字不可超過 30,000 字。")); return false }
        // The member's executor may have changed since these files were added.
        let program = executor(of: agent)
        let currentFiles = attachments.filter { $0.kind != .text }
        guard program.acceptsFiles || currentFiles.isEmpty else {
            services.report(pick(
                "\(program.rawValue) 只收文字。訊息未送出，草稿已保留。請移除圖片和 PDF，或換用支援這些附件的程式。",
                "\(program.rawValue) accepts only text. Your draft remains unsent. Remove images and PDFs or switch to a program that supports them."
            ))
            return false
        }
        var texts: [(ChatAttachment, Data)] = []
        for item in attachments where item.kind == .text {
            do {
                texts.append((item, try persistence.loadAttachment(id: item.id)))
            } catch {
                services.report(pick(
                    "無法讀取文字檔「\(item.fileName)」。訊息未送出，草稿已保留。請移除這份檔案或重新附上。",
                    "Could not read “\(item.fileName)”. Your draft remains unsent. Remove the file or attach it again."
                ))
                return false
            }
        }
        let inline = AttachmentPolicy.inlineResult(texts, policy: .desk)
        guard inline.omittedNames.isEmpty else {
            let names = inline.omittedNames.joined(separator: pick("、", ", "))
            services.report(pick(
                "前面的文字檔占用了大部分字數，無法完整附上「\(names)」。訊息未送出，草稿已保留。請縮短前面的文字檔，或移除部分附件。",
                "Earlier text files leave too little room for these attachments: \(names). Your draft remains unsent. Shorten earlier text files or remove some attachments."
            ))
            return false
        }
        let topic = archive.conversations[index]
        let history = topic.messages.filter { !$0.body.isEmpty }
        let needsNewCopy = !topic.workFolder.isEmpty && desk?.hasCompleteCopy(topic: topic.id) != true
        // Images from the last couple of user turns are re-sent so follow-up
        // questions about them still work (each run is a fresh CLI request).
        // Continuing the CLI conversation: earlier images are already in it.
        let resumeID = !needsNewCopy && topic.canContinueSession ? topic.sessionID : nil
        // ZCode receives only the current selection. Do not send earlier files
        // on a fresh thread, including after a change of executor. Codex
        // may reuse earlier images, but never automatically retries a PDF.
        let reuseFiles = program.acceptsFiles && resumeID == nil && program != .zcode
        let recent = reuseFiles ? history.filter { $0.role == .user }.suffix(2).flatMap(\.attachments).filter {
            $0.kind != .text && !(program == .codex && $0.kind == .pdf)
        } : []
        let files = Array((recent + currentFiles).reduce(into: [ChatAttachment]()) { list, item in
            if !list.contains(where: { $0.id == item.id }) { list.append(item) }
        }.suffix(AttachmentPolicy.maxPerMessage))
        let copyNote = needsNewCopy && !history.isEmpty
            ? pick("工作副本剛從原資料夾重建，請先核對目前檔案。", "The task copy was rebuilt from the original folder. Check the current files first.")
            : ""
        let question = [copyNote, prompt.isEmpty ? t("請看附件。") : prompt, inline.text]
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
            services.report(error.localizedDescription)
            return false
        }
        // Rounds may edit the topic's folder: snapshot first so the round can be undone.
        let folder: URL
        do {
            guard let desk else { throw WorkspaceError.missing("desk") }
            try desk.beginRound(topic: topic.id, agent: agent, original: topic.workFolder)
            folder = try desk.workingFolder(topic: topic.id, agent: agent, original: topic.workFolder)
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            services.report("\(t("無法準備工作資料夾")): \(error.localizedDescription)")
            refresh(topic.id)
            return false
        }
        // Continue the topic's CLI conversation with just the new message; the full
        // history is the fallback when that conversation can't be resumed.
        let refreshNote = MemberLife.needsRefresh(seen: topic.sessionProfile, persona: persona, profile: profile)
            ? [MemberLife.refreshNote(persona: persona, profile: profile, ownerName: ownerName)] : []
        let delta = (topic.sessionNotes + refreshNote + [question]).joined(separator: "\n\n")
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
        archive.conversations[index].draft = ""
        archive.conversations[index].draftAttachments = []
        services.activity.busyAgents.insert(agent)
        services.runner.reserve(runID)
        activeRuns[agent] = .running(runID)
        persist()
        var settings = archive.settings
        settings.workspacePath = folder.path
        let topicID = topic.id
        Task { [self] in
            defer { try? FileManager.default.removeItem(at: scratch) }
            defer { refresh(topicID) }
            do {
                // A task copy of another folder: say what it lacks (the personal folder isn't filtered).
                var sentPrompt = sentPrompt, options = options
                if !topic.workFolder.isEmpty {
                    sentPrompt = await WorkspaceStaging.promptWithWithheldFiles(sentPrompt, folder: topic.workFolder)
                    options.session?.fallbackPrompt = await WorkspaceStaging.promptWithWithheldFiles(fullPrompt, folder: topic.workFolder)
                }
                let result = try await services.runner.runDetailed(id: runID, agent: agent, prompt: sentPrompt,
                                                                   settings: settings, fallbackWorkspace: services.workspace,
                                                                   access: .stagedWrite, options: options) { [weak self] text in
                    Task { @MainActor [weak self] in
                        // A queued frame may reach the main actor after completion or a new request.
                        guard let self, self.activeRuns[agent] == .running(runID) else { return }
                        self.updateReply(agent: agent, topicID: topicID, replyID: replyID, text: text)
                    }
                }
                guard activeRuns[agent] == .running(runID) else { throw NativeCLIError.cancelled }
                updateReply(agent: agent, topicID: topicID, replyID: replyID, text: result.text, force: true)
                setReplyModel(agent: agent, topicID: topicID, replyID: replyID,
                              model: result.model ?? (options.model.isEmpty ? nil : options.model))
                updateTopicSession(topicID, sessionID: result.sessionID, through: replyID, profile: fingerprint)
                services.notify("\(archive.memberName(agent)) \(t("回覆了"))", result.text)
            } catch {
                updateReply(agent: agent, topicID: topicID, replyID: replyID,
                            text: "\(t("執行失敗／結果尚待確認")): \(error.localizedDescription)", force: true)
                // An unconfirmed exchange may or may not be in the CLI conversation: start fresh next time.
                updateTopicSession(topicID, sessionID: nil, through: nil)
                services.notify("\(archive.memberName(agent)) \(t("的回覆未完成"))", t("結果待核對，沒有自動重送。"))
            }
            do { try desk?.finishRound(topic: topicID, agent: agent, original: topic.workFolder) }
            catch { services.report(error.localizedDescription) }
            activeRuns.removeValue(forKey: agent)
            services.activity.busyAgents.remove(agent)
            persist()
        }
        return true
    }

    public var isRunning: Bool { !services.activity.busyAgents.isEmpty }
    public func stop() {
        for agent in services.activity.busyAgents { stop(agent: agent) }
    }

    public func stop(agent: MemberID) {
        guard case let .running(id) = activeRuns[agent] else { return }
        if services.runner.cancel(id: id) {
            activeRuns[agent] = .stopping
            services.report("\(t("已要求停止")) \(archive.memberName(agent)). \(t("尚未確認的工作結果不會自動重送。"))")
        } else {
            services.report(t("程序可能已經結束，請檢查本輪回覆。"))
        }
    }

    private func updateReply(agent: MemberID, topicID: UUID, replyID: UUID, text: String, force: Bool = false) {
        guard let index = index(of: agent), archive.conversations[index].id == topicID,
              let replyIndex = archive.conversations[index].messages.firstIndex(where: { $0.id == replyID }) else { return }
        let old = archive.conversations[index].messages[replyIndex].body
        // Main actor callbacks may arrive out of order; prefer the latest substantial stream frame.
        if force || text.count >= old.count || old == t("執行中……若中斷，請自行確認是否已完成。") {
            archive.conversations[index].messages[replyIndex].body = text
        }
        archive.conversations[index].updatedAt = .now
    }

    private func updateTopicSession(_ topicID: UUID, sessionID: String?, through: UUID?, profile: String? = nil) {
        guard let index = archive.conversations.firstIndex(where: { $0.id == topicID }) else { return }
        archive.conversations[index].sessionID = sessionID
        archive.conversations[index].sessionThrough = sessionID == nil ? nil : through
        archive.conversations[index].sessionProfile = sessionID == nil ? nil : profile
        archive.conversations[index].sessionNotes = []
    }

    private func setReplyModel(agent: MemberID, topicID: UUID, replyID: UUID, model: String?) {
        guard let model, let conversation = index(of: agent), archive.conversations[conversation].id == topicID,
              let message = archive.conversations[conversation].messages.firstIndex(where: { $0.id == replyID }) else { return }
        archive.conversations[conversation].messages[message].modelUsed = String(model.prefix(80))
    }

    // MARK: Desk folders

    /// The folder the member works in now: the personal folder, the task copy, or the original.
    public func folderURL(for agent: MemberID) -> URL? {
        guard let topic = activeTopic(for: agent), let desk else { return nil }
        return topic.workFolder.isEmpty ? try? desk.personalFolder(agent)
            : (desk.hasCopy(topic: topic.id) ? desk.staging.workingDirectory(topic.id) : URL(fileURLWithPath: topic.workFolder))
    }

    /// Re-reads the topic's task copy: pending changes, undo, and any recovery the owner must handle.
    public func refresh(_ topicID: UUID) {
        guard let desk, let topic = archive.conversations.first(where: { $0.id == topicID }) else { return }
        let notice = desk.recoveryNotice(topic: topicID, agent: topic.agent, original: topic.workFolder)
        recoveryNotices[topicID] = notice
        if notice != nil {
            changes.removeValue(forKey: topicID)
            undoable.remove(topicID)
            return
        }
        changes[topicID] = (try? desk.changes(topic: topicID)) ?? []
        if desk.canUndo(topic: topicID) { undoable.insert(topicID) } else { undoable.remove(topicID) }
    }

    public func recover(_ agent: MemberID) {
        guard idle(agent), let topic = activeTopic(for: agent), let desk else { return }
        do {
            let result = try desk.recover(topic: topic.id, agent: agent, original: topic.workFolder)
            let line = pick("已回復到中斷的操作之前。", "Recovered the state before the interrupted operation.")
            services.report(line)
            reportDiscard(result, prefix: line)
        } catch { services.report(error.localizedDescription) }
        refresh(topic.id)
    }

    public func finishManualRecovery(_ agent: MemberID, topicID: UUID, notice: DeskWorkspace.RecoveryNotice) {
        guard idle(agent), let topic = activeTopic(for: agent), topic.id == topicID, let desk else { return }
        defer { refresh(topicID) }
        do {
            let result = try desk.finishManualRecovery(topic: topicID, agent: agent, original: topic.workFolder, notice: notice)
            let line: String
            if !result.remainingSnapshots.isEmpty {
                line = pick("復原資料尚未全部移到垃圾桶，請再試一次。", "Some recovery files are still in place. Try again.")
            } else if desk.recoveryJournal(topic: topicID) == nil {
                line = pick("話題已解鎖。", "The topic is unlocked.")
            } else {
                line = pick("這份復原紀錄已處理，話題還有其他待處理的紀錄。", "This recovery record is cleared. Another record still needs attention.")
            }
            services.report(line)
            reportDiscard(result, prefix: line)
            if !topic.workFolder.isEmpty, !desk.hasCompleteCopy(topic: topicID) {
                updateTopicSession(topicID, sessionID: nil, through: nil)
                persist()
            }
        } catch { services.report(error.localizedDescription) }
    }

    /// nil = personal folder. A topic with unapplied copy changes must apply or discard first.
    public func setTopicFolder(_ agent: MemberID, to url: URL?) {
        guard idle(agent), let index = index(of: agent), let desk else { return }
        let topic = archive.conversations[index]
        if !(changes[topic.id] ?? []).isEmpty {
            services.report(t("工作副本還有未套用的變更，請先「應用到原資料夾」或「丟棄工作副本」。"))
            return
        }
        do { reportDiscard(try desk.discard(topic: topic.id)) }
        catch { services.report(error.localizedDescription); return }
        archive.conversations[index].workFolder = url?.standardizedFileURL.path ?? ""
        archive.conversations[index].sessionID = nil // a different folder starts a new CLI conversation
        refresh(topic.id)
        persist()
    }

    public func applyChanges(_ agent: MemberID) {
        guard idle(agent), let topic = activeTopic(for: agent), !topic.workFolder.isEmpty, let desk else { return }
        do {
            let applied = try desk.apply(topic: topic.id, original: topic.workFolder)
            services.report("\(t("已應用到原資料夾")): \(applied.count) \(t("個檔案"))")
        } catch { services.report("\(t("拒絕寫入，請檢查差異及衝突")): \(error.localizedDescription)") }
        refresh(topic.id)
    }

    /// Undoes the last round. When an interrupted round left changes the owner should review
    /// first, returns them (with the topic's id) instead of undoing.
    public func requestUndo(_ agent: MemberID) -> (topic: UUID, changes: [FileChange])? {
        guard idle(agent), let topic = activeTopic(for: agent), let desk else { return nil }
        do {
            if let changes = try desk.interruptedUndoChanges(topic: topic.id), !changes.isEmpty {
                return (topic.id, changes)
            }
            undoRound(agent, topicID: topic.id)
        } catch { services.report(error.localizedDescription) }
        return nil
    }

    public func undoRound(_ agent: MemberID, topicID: UUID, reviewedPaths: Set<String>? = nil) {
        guard idle(agent), let index = index(of: agent), let desk else { return }
        let topic = archive.conversations[index]
        guard topic.id == topicID else { return }
        do {
            try desk.undoRound(topic: topic.id, agent: agent, original: topic.workFolder, reviewedPaths: reviewedPaths)
            if let reviewedPaths {
                let note = pick("使用者已撤銷選取檔案的變更，請先核對工作資料夾。",
                                "The user reverted selected file changes. Check the working folder before continuing.")
                archive.conversations[index].sessionNotes.append(note)
                services.report(pick("已撤銷選取的 \(reviewedPaths.count) 個檔案。", "Reverted \(reviewedPaths.count) selected files."))
            } else {
                if let last = archive.conversations[index].messages.lastIndex(where: { $0.role == .assistant }) {
                    archive.conversations[index].messages[last].body += "\n\n— " + t("已撤銷這一輪的檔案變更") + " —"
                }
                // The CLI conversation still remembers those edits; tell it before the next message.
                archive.conversations[index].sessionNotes.append(t("（系統說明：你上一輪對檔案做的修改已被使用者撤銷，資料夾已恢復到那一輪之前的樣子。）"))
                services.report(t("已恢復到這一輪開始前的樣子。"))
            }
            persist()
        } catch { services.report("\(t("無法撤銷")): \(error.localizedDescription)") }
        refresh(topic.id)
    }

    public func discardCopy(_ agent: MemberID) {
        guard idle(agent), let topic = activeTopic(for: agent), let desk else { return }
        do { reportDiscard(try desk.discard(topic: topic.id)) } catch { services.report(error.localizedDescription) }
        refresh(topic.id)
    }

    private func reportDiscard(_ result: DeskWorkspace.DiscardResult, prefix: String? = nil) {
        var lines: [String] = []
        if !result.trashedSnapshots.isEmpty {
            lines.append(pick("舊快照已移到垃圾桶", "Old snapshots moved to Trash"))
            lines.append(contentsOf: result.trashedSnapshots.map(\.path))
        }
        if !result.remainingSnapshots.isEmpty {
            lines.append(pick("無法移到垃圾桶，舊快照保留在原處", "Old snapshots could not be moved to Trash and remain in place"))
            lines.append(contentsOf: result.remainingSnapshots.map(\.path))
        }
        if !lines.isEmpty { services.report(([prefix].compactMap { $0 } + lines).joined(separator: "\n")) }
    }
}
