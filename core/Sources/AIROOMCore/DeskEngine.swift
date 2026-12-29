import Foundation
#if os(Windows)
import AIROOMFiles
#endif

/// Everything a member desk uses from outside itself, passed in so tests can use stand-ins.
public struct DeskServices {
    public var runner: any CLITaskRunning
    /// The working folder calls fall back to when the settings name none.
    public var workspace: URL
    /// What is running across the app; features that must not overlap check it here.
    public var activity: ActivityState
    /// When supplied, commit the request together with the new undo point before dispatch.
    var saveSubmission: (@MainActor () -> Bool)?
    /// Desk outcome, separate from the conversation.
    public var report: @MainActor (DeskReport) -> Void
    /// Structured notice for the host to present.
    public var notify: @MainActor (DeskNotice) -> Void

    public init(runner: any CLITaskRunning, workspace: URL,
                activity: ActivityState,
                report: @escaping @MainActor (DeskReport) -> Void = { _ in },
                notify: @escaping @MainActor (DeskNotice) -> Void = { _ in }) {
        self.runner = runner
        self.workspace = workspace
        self.activity = activity
        self.report = report
        self.notify = notify
    }
}

/// A failed comparison has no valid file count. Reveal only the task copy,
/// never the original folder, so the owner can fix the problem and retry.
public struct DeskComparisonFailure: Sendable {
    public let copy: URL
    public let cause: any Error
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
    private struct SubmissionNotSaved: Error {}
    // Even looking up a personal folder can create directories. Keep the lazy workspace
    // for later recovery, but do not open or use it while writes are suspended.
    private var desk: DeskWorkspace? { state.storageAvailable ? workspace : nil }
    private lazy var workspace: DeskWorkspace? = state.persistence.flatMap {
        try? DeskWorkspace(root: $0.root.appendingPathComponent("desk", isDirectory: true))
    }

    /// Pending task-copy changes, undo availability and recovery notices, per topic.
    public private(set) var comparisonFailures: [UUID: DeskComparisonFailure] = [:] { willSet { onDeskWillChange?() } }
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
        comparisonFailures.removeAll()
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
        let limit = CLIRunOptions.promptLimit
        guard prompt.count <= limit else { services.report(.inputTooLong(limit: limit)); return false }
        // The member's executor may have changed since these files were added.
        let program = executor(of: agent)
        guard program != .unavailable else { return false }
        let currentFiles = attachments.filter { $0.kind != .text }
        guard program.acceptsFiles || currentFiles.isEmpty else {
            services.report(.textOnly(program))
            return false
        }
        var texts: [(ChatAttachment, Data)] = []
        for item in attachments where item.kind == .text {
            do {
                texts.append((item, try persistence.loadAttachment(id: item.id)))
            } catch {
                services.report(.unreadableText(name: item.fileName))
                return false
            }
        }
        let inline = AttachmentPolicy.inlineResult(texts, policy: .desk)
        guard inline.omittedNames.isEmpty else {
            services.report(.omittedText(names: inline.omittedNames))
            return false
        }
        let topic = archive.conversations[index]
        let history = topic.messages.filter(\.belongsInHistory)
        let needsNewCopy = !topic.workFolder.isEmpty && desk?.hasCompleteCopy(topic: topic.id) != true
        // Images from the last couple of user turns are re-sent so follow-up
        // questions about them still work (each run is a fresh CLI request).
        // Continuing the CLI conversation: earlier images are already in it.
        let resumeID = !needsNewCopy && topic.canContinueSession ? topic.sessionID : nil
        let recent = resumeID != nil ? [] : history.filter { $0.role == .user }.suffix(2).flatMap(\.attachments)
            .filter { program.resendsEarlierFile(ofKind: $0.kind) }
        let files = Array((recent + currentFiles).reduce(into: [ChatAttachment]()) { list, item in
            if !list.contains(where: { $0.id == item.id }) { list.append(item) }
        }.suffix(AttachmentPolicy.maxPerMessage))
        let copyNote = needsNewCopy && !history.isEmpty
            ? pick("工作副本剛從原資料夾重建，請先核對目前檔案。", "The task copy was rebuilt from the original folder. Check the current files first.")
            : ""
        let question = [copyNote, prompt.isEmpty ? "請看附件。" : prompt, inline.text]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        let persona = archive.members.first(where: { $0.agent == agent })?.persona ?? ""
        let profile = MemberPersona.profile(for: agent, in: archive)
        let fullQuestion = (topic.notesForNewSession + [question]).joined(separator: "\n\n")
        let fullPrompt = PromptBuilder.build(history: history, newQuestion: fullQuestion,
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
            services.report(.failure(error))
            return false
        }
        let replyID = UUID()
        func recordSubmission() {
            // The immutable topic above still supplies the delta. Expire its
            // one-shot notices in the same save as the in-flight submission,
            // before any edits, including when the process is interrupted.
            archive.conversations[index].consumeContinuationNotes()
            if topic.messages.isEmpty && !topic.titleLocked {
                archive.conversations[index].title = prompt.isEmpty
                    ? (attachments.first?.fileName.prefix(20).description ?? TopicNaming.defaultTitle)
                    : TopicNaming.title(from: prompt)
            }
            archive.conversations[index].messages.append(ChatMessage(role: .user, body: prompt, attachments: attachments))
            archive.conversations[index].messages.append(ChatMessage(id: replyID, role: .assistant, body: archiveText(.deskRunning),
                                                                       delivery: .inProgress))
            archive.conversations[index].updatedAt = .now
            archive.conversations[index].draft = ""
            archive.conversations[index].draftAttachments = []
        }

        // A round can edit files. Never spend the last undo point on a request
        // that did not make it to disk, and do not reserve a run until then.
        let folder: URL
        do {
            guard let desk else { throw WorkspaceError.missing("desk") }
            if let save = services.saveSubmission {
                folder = try desk.beginRound(topic: topic.id, agent: agent, original: topic.workFolder) {
                    recordSubmission()
                    guard save() else {
                        archive.conversations[index] = topic
                        throw SubmissionNotSaved()
                    }
                }
            } else {
                try desk.beginRound(topic: topic.id, agent: agent, original: topic.workFolder)
                folder = try desk.workingFolder(topic: topic.id, agent: agent, original: topic.workFolder)
            }
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            // The save already reported its own failure. A failed rollback
            // must still reach the owner as a separate workspace problem.
            if !(error is SubmissionNotSaved) { services.report(.workspaceFailed(error)) }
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
        let runID = UUID()
        if services.saveSubmission == nil { recordSubmission() }
        services.activity.busyAgents.insert(agent)
        services.runner.reserve(runID)
        activeRuns[agent] = .running(runID)
        let progress = ReplyProgress()
        if services.saveSubmission == nil { persist() }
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
                        guard let self, self.activeRuns[agent] == .running(runID), progress.accepts(text) else { return }
                        self.updateReply(agent: agent, topicID: topicID, replyID: replyID, text: text)
                    }
                }
                guard activeRuns[agent] == .running(runID) else { throw NativeCLIError.cancelled }
                updateReply(agent: agent, topicID: topicID, replyID: replyID, text: result.text, delivery: .completed)
                setReplyModel(agent: agent, topicID: topicID, replyID: replyID,
                              model: result.model ?? (options.model.isEmpty ? nil : options.model))
                updateTopicSession(topicID, sessionID: result.sessionID, through: replyID, profile: fingerprint)
                services.notify(.reply(member: archive.memberName(agent), text: result.text))
            } catch {
                updateReply(agent: agent, topicID: topicID, replyID: replyID,
                            text: "\(archiveText(.deskFailed)): \(error.localizedDescription)", delivery: .failed)
                // An unconfirmed exchange may or may not be in the CLI conversation: start fresh next time.
                updateTopicSession(topicID, sessionID: nil, through: nil, keepingFileDecisions: true)
                services.notify(.unfinished(member: archive.memberName(agent)))
            }
            do { try desk?.finishRound(topic: topicID, agent: agent, original: topic.workFolder) }
            catch { services.report(.failure(error)) }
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
            services.report(.stopRequested(member: archive.memberName(agent)))
        } else {
            services.report(.stopNotAccepted)
        }
    }

    private func updateReply(agent: MemberID, topicID: UUID, replyID: UUID, text: String, delivery: RoomDelivery = .inProgress) {
        guard let index = index(of: agent), archive.conversations[index].id == topicID,
              let replyIndex = archive.conversations[index].messages.firstIndex(where: { $0.id == replyID }) else { return }
        archive.conversations[index].messages[replyIndex].body = text
        archive.conversations[index].messages[replyIndex].delivery = delivery
        archive.conversations[index].updatedAt = .now
    }

    private func updateTopicSession(_ topicID: UUID, sessionID: String?, through: UUID?, profile: String? = nil,
                                    keepingFileDecisions: Bool = false) {
        guard let index = archive.conversations.firstIndex(where: { $0.id == topicID }) else { return }
        archive.conversations[index].sessionID = sessionID
        archive.conversations[index].sessionThrough = sessionID == nil ? nil : through
        archive.conversations[index].sessionProfile = sessionID == nil ? nil : profile
        if keepingFileDecisions { archive.conversations[index].consumeContinuationNotes() }
        else { archive.conversations[index].sessionNotes = [] }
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
        if topic.workFolder.isEmpty { return try? desk.personalFolder(agent) }
        return try? desk.existingCopy(topic: topic.id) ?? URL(fileURLWithPath: topic.workFolder)
    }

    /// Re-reads the topic's task copy: pending changes, undo, and any recovery the owner must handle.
    public func refresh(_ topicID: UUID) {
        guard let desk, let topic = archive.conversations.first(where: { $0.id == topicID }) else { return }
        let notice = desk.recoveryNotice(topic: topicID, agent: topic.agent, original: topic.workFolder)
        recoveryNotices[topicID] = notice
        // Only a successful comparison may replace the listed changes. A pending recovery or a failed
        // comparison says nothing about them, and setTopicFolder relies on the ones the owner has seen.
        if notice != nil {
            comparisonFailures[topicID] = nil
            undoable.remove(topicID)
            return
        }
        do {
            changes[topicID] = try desk.changes(topic: topicID)
            comparisonFailures[topicID] = nil
        } catch {
            let copy = desk.hasCopy(topic: topicID) ? desk.staging.workingDirectory(topicID) : desk.staging.stageDirectory(topicID)
            comparisonFailures[topicID] = DeskComparisonFailure(copy: copy, cause: error)
        }
        if desk.canUndo(topic: topicID) { undoable.insert(topicID) } else { undoable.remove(topicID) }
    }

    /// Both sides of one changed file in the open topic's task copy, for the owner to read.
    public func preview(_ agent: MemberID, file path: String) throws -> (before: String, after: String) {
        guard let topic = activeTopic(for: agent), !topic.workFolder.isEmpty, let desk else { throw WorkspaceError.invalidPhase }
        return try desk.preview(topic: topic.id, file: path)
    }

    public func recover(_ agent: MemberID) {
        guard idle(agent), let topic = activeTopic(for: agent), let desk else { return }
        do {
            let result = try desk.recover(topic: topic.id, agent: agent, original: topic.workFolder)
            reportRecovery(.recovered, result: result)
        } catch { services.report(.failure(error)) }
        refresh(topic.id)
    }

    public func finishManualRecovery(_ agent: MemberID, topicID: UUID, notice: DeskWorkspace.RecoveryNotice) {
        guard idle(agent), let topic = activeTopic(for: agent), topic.id == topicID, let desk else { return }
        defer { refresh(topicID) }
        do {
            let result = try desk.finishManualRecovery(topic: topicID, agent: agent, original: topic.workFolder, notice: notice)
            let outcome: DeskRecoveryResult.Outcome
            if !result.remainingSnapshots.isEmpty {
                outcome = .cleanupIncomplete
            } else if desk.recoveryJournal(topic: topicID) == nil {
                outcome = .unlocked
            } else {
                outcome = .anotherRecordPending
            }
            reportRecovery(outcome, result: result)
            if !topic.workFolder.isEmpty, !desk.hasCompleteCopy(topic: topicID) {
                updateTopicSession(topicID, sessionID: nil, through: nil)
                persist()
            }
        } catch { services.report(.failure(error)) }
    }

    /// nil = personal folder. A topic with unapplied copy changes must apply or discard first.
    /// Choosing the current folder again keeps the undo snapshot and the CLI conversation. When there is
    /// nothing to undo, it rebuilds the task copy from the original.
    public func setTopicFolder(_ agent: MemberID, to url: URL?) {
        guard idle(agent), let index = index(of: agent), let desk else { return }
        let topic = archive.conversations[index]
        let folder = url?.standardizedFileURL.path ?? ""
        let sameFolder = desk.isCurrentFolder(folder, workFolder: topic.workFolder, agent: agent)
        if sameFolder && (topic.workFolder.isEmpty || desk.canUndo(topic: topic.id)) { return }
        do {
            if !folder.isEmpty { try desk.checkOriginal(folder) }
            let listed = !(changes[topic.id] ?? []).isEmpty
            switch try desk.leaveFolder(topic: topic.id, changesListed: listed) {
            case .unappliedChanges:
                refresh(topic.id) // the changes may be newer than the list on screen
                services.report(.unappliedChanges)
                return
            case .cleared(let result):
                reportDiscard(result)
            case let .copyTrashed(copy, result, failure):
                refresh(topic.id) // the copy is gone even if the snapshots are not
                services.report(.copyMovedToTrash(copy, snapshots: result, failure: failure))
                if failure != nil { return }
            }
        } catch {
            refresh(topic.id)
            services.report(.failure(error))
            return
        }
        archive.conversations[index].workFolder = folder
        updateTopicSession(topic.id, sessionID: nil, through: nil, keepingFileDecisions: sameFolder)
        refresh(topic.id)
        persist()
    }

    public func applyChanges(_ agent: MemberID) {
        applyChanges(agent, review: nil)
    }

    package func applyChanges(_ agent: MemberID, review: DeletionReview?) {
        guard idle(agent), let topic = activeTopic(for: agent), !topic.workFolder.isEmpty, let desk else { return }
        do {
            let applied = try desk.apply(topic: topic.id, original: topic.workFolder, review: review)
            if let review, let note = review.note(english: language == .english),
               let index = archive.conversations.firstIndex(where: { $0.id == topic.id }) {
                archive.conversations[index].noteRetainedFiles(note)
                persist()
            }
            let kept = review?.kept.count ?? 0
            services.report(applied.isEmpty && kept > 0 ? .keptOriginals(count: kept) : .applied(count: applied.count))
        } catch is DeletionReview.NeedsDecision {
            return
        } catch { services.report(.applyFailed(error)) }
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
        } catch { services.report(.failure(error)) }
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
                archive.conversations[index].noteUndo(note)
                services.report(.revertedSelection(count: reviewedPaths.count))
            } else {
                if let last = archive.conversations[index].messages.lastIndex(where: { $0.role == .assistant }) {
                    archive.conversations[index].messages[last].body += "\n\n" + SystemNote.changesUndone.text()
                }
                // The CLI conversation still remembers those edits; tell it before the next message.
                archive.conversations[index].noteUndo("（系統說明：你上一輪對檔案做的修改已被使用者撤銷，資料夾已恢復到那一輪之前的樣子。）")
                services.report(.revertedRound)
            }
            persist()
        } catch { services.report(.undoFailed(error)) }
        refresh(topic.id)
    }

    public func discardCopy(_ agent: MemberID) {
        guard idle(agent), let topic = activeTopic(for: agent), let desk else { return }
        do { reportDiscard(try desk.discard(topic: topic.id)) } catch { services.report(.failure(error)) }
        refresh(topic.id)
    }

    #if os(Windows)
    package struct DiscardQuestion {
        fileprivate let agent: MemberID, topic: UUID, folder: String
        fileprivate let review: WindowsDiscardReview
        package var refusal: RecycleFailure { review.refusal }

        func matches(_ agent: MemberID, topic: UUID, folder: String) -> Bool {
            self.agent == agent && self.topic == topic && self.folder.utf16.elementsEqual(folder.utf16)
        }
    }

    /// Only the explicit desk action asks this question. Navigating, project
    /// deletion and command-room cleanup cannot approve a permanent removal.
    package func discardReviewedCopy(_ agent: MemberID, topic id: UUID, answer: DiscardQuestion?) -> DiscardQuestion? {
        guard idle(agent), let topic = activeTopic(for: agent), topic.id == id,
              !topic.workFolder.isEmpty, let desk else {
            services.report(.failure(WorkspaceError.invalidPhase))
            return nil
        }
        defer { refresh(id) }
        do {
            if let answer {
                guard answer.matches(agent, topic: id, folder: topic.workFolder) else {
                    throw WorkspaceStaging.StaleDiscard()
                }
                reportDiscard(try desk.confirmDiscard(topic: id, review: answer.review))
            } else {
                let stage = desk.staging.stageDirectory(id)
                let files = TransactionFiles()
                let original = try files.entry(at: stage)
                do {
                    reportDiscard(try desk.discard(topic: id))
                } catch let refusal as RecycleFailure {
                    guard let original, original.kind == .directory else { throw refusal }
                    guard let review = WindowsDiscardReview(stage, after: refusal) else {
                        // The shell may have noticed a long/unsafe name before
                        // we found the active watcher. Do not offer deletion.
                        if (refusal.reason == .pathTooLong || refusal.reason == .unsafeName),
                           refusal.path.utf16.elementsEqual(PathRules.windows.native(stage.path).utf16),
                           files.hasSharingConflict(at: stage, matching: original) {
                            throw DeskWorkspace.BusyCopy(path: refusal.path)
                        }
                        throw refusal
                    }
                    guard try files.entry(at: stage) == original else { throw WorkspaceStaging.StaleDiscard() }
                    return DiscardQuestion(agent: agent, topic: id, folder: topic.workFolder, review: review)
                }
            }
        } catch { services.report(.failure(error)) }
        return nil
    }
    #endif

    private func reportRecovery(_ outcome: DeskRecoveryResult.Outcome, result: DeskWorkspace.DiscardResult) {
        // An observer may change the language while receiving the first report.
        let recovery = DeskRecoveryResult(outcome: outcome, language: language)
        services.report(.recovery(recovery))
        reportDiscard(result, after: recovery)
    }

    private func reportDiscard(_ result: DeskWorkspace.DiscardResult, after recovery: DeskRecoveryResult? = nil) {
        guard result.hasReport else { return }
        services.report(.snapshots(after: recovery, result: result))
    }
}

extension Executor {
    /// Whether a file from an earlier message goes along when the topic starts a fresh CLI conversation.
    func resendsEarlierFile(ofKind kind: AttachmentKind) -> Bool {
        switch self {
        case .claude, .antigravity: return kind != .text
        // Earlier images may be reused, but a PDF is never retried automatically.
        case .codex: return kind != .text && kind != .pdf
        // Only the current selection, also after a change of executor.
        case .zcode: return false
        case .deepseek, .unavailable: return false
        }
    }
}
