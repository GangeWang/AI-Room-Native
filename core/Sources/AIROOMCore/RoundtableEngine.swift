import Foundation

/// The meeting room a roundtable's deliberation runs in. The app's lounge is the real one.
@MainActor
public protocol RoundtableDeliberation: AnyObject {
    /// Posts the owner's message (or the opening) to the room and lets the members answer.
    /// Return false if the room rejected the message so the composer keeps the draft.
    @discardableResult
    func post(roomID: UUID, question: String, displayName: String) -> Bool
    /// Ends the meeting: `agent` writes the minutes.
    func writeMinutes(by agent: MemberID, in roomID: UUID?)
}

/// Everything a roundtable uses from outside itself, passed in so tests can use stand-ins.
public struct RoundtableServices {
    public var runner: any CLITaskRunning
    /// The working folder calls fall back to when the settings name none.
    public var workspace: URL
    /// What is running across the app; features that must not overlap check it here.
    public var activity: ActivityState
    /// The owner's editor can require a confirmed save. An automatic opening
    /// still uses the deliberation's ordinary post.
    var sendOwnerMessage: (@MainActor (UUID, String) -> Bool)?
    /// A result for the host, separate from persisted text.
    public var report: @MainActor (RoomReport) -> Void
    /// A notification and its unmodified content.
    public var notify: @MainActor (RoomNotice, String) -> Void

    public init(runner: any CLITaskRunning, workspace: URL,
                activity: ActivityState,
                report: @escaping @MainActor (RoomReport) -> Void = { _ in },
                notify: @escaping @MainActor (RoomNotice, String) -> Void = { _, _ in }) {
        self.runner = runner
        self.workspace = workspace
        self.activity = activity
        self.report = report
        self.notify = notify
    }
}

/// Runs roundtable topics: independent preparation, optional peer review,
/// the lead's issue list, then deliberation in a meeting room.
@MainActor
public final class RoundtableEngine: SavedStateBacked, StoppableWork {
    let state: any SavedStateHolding
    private let deliberation: any RoundtableDeliberation
    private let services: RoundtableServices

    /// Roundtable calls running now; preparation and peer review run side by side.
    private var runIDs: Set<UUID> = []
    private var cancelQueue = false

    public init(state: any SavedStateHolding, deliberation: any RoundtableDeliberation, services: RoundtableServices) {
        self.state = state
        self.deliberation = deliberation
        self.services = services
    }

    public var isRunning: Bool { running }

    private var running: Bool {
        get { services.activity.roundtableRunning }
        set { services.activity.roundtableRunning = newValue }
    }
    private var names: [MemberID: String] { MemberPersona.names(in: archive) }

    private var canStart: Bool { state.storageAvailable && !running }

    /// The desktop picker and its topic must have a file store. Text-only in-memory
    /// callers can still open a topic without one. Check members and material in open().
    package var canOpenStoredTopic: Bool { canStart && state.persistence != nil }

    private func topicIndex(_ id: UUID) -> Int? { archive.roundtableTopics.firstIndex(where: { $0.id == id }) }

    public func stop() {
        cancelQueue = true
        for id in runIDs { _ = services.runner.cancel(id: id) }
    }

    /// Saves a new topic and starts its preparation. Returns the topic's id, or nil
    /// (with a status line saying why) when it could not open.
    @discardableResult
    public func open(title: String, kind: RoundtableKind, material: String, attachments: [ChatAttachment],
                     folder: String = "", members: [MemberID], lead: MemberID, peerReview: Bool,
                     pickedFiles: [PickedMaterial] = []) -> UUID? {
        guard canStart else { return nil }
        let text = material.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty || !pickedFiles.isEmpty else {
            services.report(.rejected(.missingMaterial)); return nil
        }
        guard text.count <= RoundtableTopic.materialLimit else {
            services.report(.rejected(.materialTooLong(limit: RoundtableTopic.materialLimit)))
            return nil
        }
        guard attachments.count + pickedFiles.count <= AttachmentPolicy.maxPerMessage else {
            services.report(.failure(AttachmentError.tooMany)); return nil
        }
        let enabled = archive.members.filter(\.enabled).map(\.agent)
        let chosen = enabled.filter(members.contains)
        guard chosen.count >= 2 else { services.report(.rejected(.tooFewMembers)); return nil }
        do { try PrivacyGuard.validatePrompt(text) } catch { services.report(.failure(error)); return nil }
        var readFolder = ""
        let typed = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty {
            let path = URL(fileURLWithPath: (typed as NSString).expandingTildeInPath).standardizedFileURL.path
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
                services.report(.rejected(.missingFolder(path: typed))); return nil
            }
            readFolder = path
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let topic = RoundtableTopic(title: name.isEmpty ? TopicNaming.title(from: text) : name, kind: kind, material: text,
                                    attachments: attachments + pickedFiles.map(\.attachment), folder: readFolder,
                                    members: chosen, lead: chosen.contains(lead) ? lead : chosen[0],
                                    peerReview: peerReview)
        let plan: RoundtablePreparation
        do { plan = try RoundtablePreparation(topic: topic, archive: archive, store: state.persistence, picked: pickedFiles) }
        catch { services.report(.failure(error)); return nil }
        var next = archive
        next.roundtableTopics.insert(topic, at: 0)
        let store = state.persistence
        var rollbackFailed = false
        defer { if store != nil { state.afterMaterialTransaction(rollbackFailed: rollbackFailed) } }
        if let store {
            do { try store.saveCandidate(next, adding: pickedFiles) }
            catch let failure as AttachmentRollbackError {
                rollbackFailed = true
                services.report(.roundtableSaveFailed(failure.cause, remaining: failure.remaining))
                return nil
            }
            catch {
                services.report(.roundtableSaveFailed(error, remaining: []))
                return nil
            }
        } else if !pickedFiles.isEmpty { return nil }
        archive = next
        if store == nil { persist() }
        beginPreparation(topic.id, savedPlan: plan)
        return topic.id
    }

    /// Independent preparation; contents stay hidden until everyone is done.
    public func prepare(_ id: UUID) {
        beginPreparation(id, savedPlan: nil)
    }

    private func beginPreparation(_ id: UUID, savedPlan: RoundtablePreparation?) {
        guard canStart, let index = topicIndex(id) else { return }
        let topic = archive.roundtableTopics[index]
        let pending = topic.pendingPreparations
        guard [.preparing, .prepared].contains(topic.status), !pending.isEmpty else { return }
        let plan: RoundtablePreparation
        do { plan = try savedPlan ?? RoundtablePreparation(topic: topic, archive: archive, store: state.persistence) }
        catch { services.report(.failure(error)); return }
        if savedPlan == nil { archive.roundtableTopics[index].status = .preparing }
        running = true
        cancelQueue = false
        if savedPlan == nil { persist() }
        Task {
            defer { running = false; persist() }
            let note = topic.folder.isEmpty ? "" : await WorkspaceStaging.withheldNote(folder: topic.folder)
            guard !cancelQueue else { return }
            let requests: [RoundtablePreparation.Request]
            let prepared: (files: [PreparedAttachment], inline: String, scratch: URL?)
            do {
                requests = try plan.requests(withFolderNote: note)
                prepared = try AttachmentPreparation.prepare(plan.binaries, from: state.persistence)
            } catch { services.report(.failure(error)); return }
            defer { AttachmentPreparation.removeScratch(prepared.scratch) }
            // Independent work: every member starts at once and none sees another's draft.
            await withTaskGroup(of: RoundtableSubmission?.self) { group in
                for request in requests {
                    let files = request.readsFiles ? prepared.files : []
                    group.addTask { @MainActor [self] in
                        cancelQueue ? nil : await call(id, agent: request.agent, prompt: request.prompt,
                                                       files: files, folder: topic.folder, prepared: true)
                    }
                }
                for await result in group {
                    guard let result, let current = topicIndex(id) else { continue }
                    archive.roundtableTopics[current].submissions.removeAll { $0.agent == result.agent }
                    archive.roundtableTopics[current].submissions.append(result)
                    persist()
                }
            }
            if let current = topicIndex(id), archive.roundtableTopics[current].allPrepared,
               archive.roundtableTopics[current].completed > 0 {
                archive.roundtableTopics[current].status = .prepared
                services.notify(.roundtableReady, archive.roundtableTopics[current].title)
            }
        }
    }

    /// Reveal: optional peer review, then the lead's issue list, then deliberation.
    public func reveal(_ id: UUID, skipPendingReviews: Bool = false) {
        guard canStart, let index = topicIndex(id),
              [.prepared, .reviewing].contains(archive.roundtableTopics[index].status),
              archive.roundtableTopics[index].completed >= 1 else { return }
        archive.roundtableTopics[index].status = .reviewing
        running = true
        cancelQueue = false
        persist()
        Task {
            defer { running = false; persist() }
            guard let current = topicIndex(id) else { return }
            let names = self.names
            let topic = archive.roundtableTopics[current]
            if !skipPendingReviews {
                let pending = topic.pendingPeerReviews
                if !pending.isEmpty {
                    // The review step gets no files, so the text attachments come back per file.
                    let texts = RoundtablePreparation.inlineTexts(of: topic, store: state.persistence)
                    // The runner appends this notice after the prompt; take its room first.
                    let folderNote = topic.folder.isEmpty ? "" : await WorkspaceStaging.withheldNote(folder: topic.folder)
                    var prompts: [(agent: MemberID, prompt: String)] = []
                    for agent in pending {
                        guard let member = archive.members.first(where: { $0.agent == agent }) else { continue }
                        let prompt = RoundtableFlow.peerReviewPrompt(
                            topic, reviewer: member, names: names,
                            persona: MemberPersona.workPersona(for: agent, in: archive),
                            textAttachments: texts.files, missingTexts: texts.missing,
                            folderNote: folderNote)
                        if prompt.count > CLIRunOptions.promptLimit {
                            // Nothing is sent and the round stays in .reviewing, where the
                            // owner can retry or explicitly skip the reviews.
                            services.report(.rejected(.peerReviewTooLong))
                            return
                        }
                        prompts.append((agent: agent, prompt: prompt))
                    }
                    await withTaskGroup(of: RoundtableSubmission?.self) { group in
                        for item in prompts {
                            group.addTask { @MainActor [self] in
                                cancelQueue ? nil : await call(id, agent: item.agent, prompt: item.prompt, files: [],
                                                               folder: topic.folder, includesFolderNote: true)
                            }
                        }
                        for await review in group {
                            guard let review, let current = topicIndex(id) else { continue }
                            archive.roundtableTopics[current].peerReviews.removeAll { $0.agent == review.agent }
                            archive.roundtableTopics[current].peerReviews.append(review)
                            persist()
                        }
                    }
                }
            }
            guard !cancelQueue, let current = topicIndex(id) else { return }
            let updated = archive.roundtableTopics[current]
            guard skipPendingReviews || updated.pendingPeerReviews.isEmpty else { return }
            if updated.findings.isEmpty { await compileFindings(id) }
            guard !cancelQueue else { return }
            startDeliberation(id)
        }
    }

    private func compileFindings(_ id: UUID) async {
        guard let index = topicIndex(id),
              let lead = archive.members.first(where: { $0.agent == archive.roundtableTopics[index].lead }) else { return }
        let topic = archive.roundtableTopics[index]
        let result = await call(id, agent: topic.lead,
            prompt: RoundtableFlow.findingsPrompt(topic, lead: lead, names: names, persona: MemberPersona.workPersona(for: lead.agent, in: archive)), files: [])
        guard let current = topicIndex(id) else { return }
        archive.roundtableTopics[current].findings = result.succeeded ? result.text : ""
        archive.roundtableTopics[current].findingsError = result.succeeded ? nil : (result.error ?? FailureNote.noAnswer.text())
        // Keep the deliberation room's briefing in step with the list.
        if let roomID = archive.roundtableTopics[current].roomID,
           let room = archive.rooms.firstIndex(where: { $0.id == roomID }) {
            archive.rooms[room].briefing = RoundtableFlow.briefing(archive.roundtableTopics[current], names: names)
        }
        persist()
    }

    /// Retry a failed issue list (e.g. after a usage limit resets).
    public func recompileFindings(_ id: UUID) {
        guard canStart, !services.activity.roomRunning, topicIndex(id) != nil else { return }
        running = true
        cancelQueue = false
        Task {
            defer { running = false; persist() }
            await compileFindings(id)
        }
    }

    private func startDeliberation(_ id: UUID) {
        guard let index = topicIndex(id), archive.roundtableTopics[index].roomID == nil else { return }
        let topic = archive.roundtableTopics[index]
        var discussion = LoungeState(style: .meeting)
        discussion.handRaise = true
        let room = TeamRoom(title: AppName.roundtableRoom.text(topic.title), participants: topic.members, lounge: discussion,
                            roundtableID: topic.id, briefing: RoundtableFlow.briefing(topic, names: names),
                            readFolder: topic.folder)
        archive.rooms.append(room)
        archive.roundtableTopics[index].roomID = room.id
        archive.roundtableTopics[index].status = .discussing
        persist()
        deliberation.post(roomID: room.id, question: RoundtableFlow.deliberationOpening(topic), displayName: archiveText(.owner))
    }

    @discardableResult
    public func sendToDeliberation(_ id: UUID, text: String) -> Bool {
        guard state.storageAvailable, !services.activity.roomRunning, let index = topicIndex(id),
              let roomID = archive.roundtableTopics[index].roomID else { return false }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 8_000 else {
            services.report(.rejected(.invalidDeliberationMessage))
            return false
        }
        if let send = services.sendOwnerMessage { return send(roomID, value) }
        return deliberation.post(roomID: roomID, question: value, displayName: archiveText(.owner))
    }

    public func adoptCandidate(_ id: UUID, agent: MemberID?) {
        guard state.canEdit, let index = topicIndex(id), archive.roundtableTopics[index].kind.hasCandidates else { return }
        if let agent, !(archive.roundtableTopics[index].submission(agent)?.succeeded ?? false) { return }
        archive.roundtableTopics[index].adopted = agent
        persist()
    }

    public func conclude(_ id: UUID, by agent: MemberID) {
        guard state.storageAvailable, let index = topicIndex(id), let roomID = archive.roundtableTopics[index].roomID else { return }
        deliberation.writeMinutes(by: agent, in: roomID)
    }

    public func confirmConclusion(_ id: UUID) {
        guard state.canEdit, let index = topicIndex(id), archive.roundtableTopics[index].status == .conclusion,
              !archive.roundtableTopics[index].conclusion.isEmpty else { return }
        archive.roundtableTopics[index].status = .confirmed
        persist()
    }

    /// 帶回專案 (new-style): the conclusion becomes material for that project's next plan, once.
    public func handoff(_ id: UUID, toFlow flowID: UUID) {
        guard state.canEdit, let index = topicIndex(id), archive.roundtableTopics[index].status == .confirmed,
              archive.roundtableTopics[index].handoffProjectID == nil,
              let flow = archive.projectFlows.firstIndex(where: { $0.id == flowID }) else { return }
        archive.projectFlows[flow].materials.append(RoundtableFlow.handoff(archive.roundtableTopics[index], names: names))
        archive.roundtableTopics[index].handoffProjectID = flowID
        persist()
    }

    /// Removes the topic and its deliberation room. Returns false when it is busy or gone.
    @discardableResult
    public func delete(_ id: UUID) -> Bool {
        guard state.canEdit, !running, let index = topicIndex(id) else { return false }
        if let roomID = archive.roundtableTopics[index].roomID {
            guard !services.activity.roomRunning else { return false }
            archive.rooms.removeAll { $0.id == roomID }
        }
        archive.roundtableTopics.remove(at: index)
        persist()
        return true
    }

    /// With a folder, the member works with every tool in its own throwaway filtered copy
    /// of it (the runner makes one per call); without one, no tools. The issue list never
    /// gets the folder: it only merges what the members wrote.
    private func call(_ id: UUID, agent: MemberID, prompt: String,
                      files: [PreparedAttachment], folder: String = "", prepared: Bool = false,
                      includesFolderNote: Bool = false) async -> RoundtableSubmission {
        let runID = UUID()
        services.runner.reserve(runID)
        runIDs.insert(runID)
        defer { runIDs.remove(runID) }
        if let index = topicIndex(id) { archive.roundtableTopics[index].calls += 1 }
        do {
            var settings = archive.settings
            if !folder.isEmpty { settings.workspacePath = folder }
            // Independent prompts already include the folder notice and passed the group limit.
            // A review prompt carries the notice itself, so the staging step must not cut it again.
            let input: String
            if prepared || includesFolderNote {
                input = prompt
            } else {
                let review = folder.isEmpty ? prompt : await WorkspaceStaging.promptWithWithheldFiles(prompt, folder: folder)
                input = String(review.prefix(CLIRunOptions.promptLimit))
            }
            let result = try await services.runner.runDetailed(id: runID, agent: agent, prompt: input,
                                                               settings: settings, fallbackWorkspace: services.workspace,
                                                               access: folder.isEmpty ? .readOnly : .scratch,
                                                               options: CLIRunOptions(attachments: files), onUpdate: { _ in })
            guard !cancelQueue else { throw CancellationError() }
            return RoundtableSubmission(agent: agent, text: result.text)
        } catch {
            return RoundtableSubmission(agent: agent, error: cancelQueue ? FailureNote.stopped.text() : error.localizedDescription)
        }
    }
}
