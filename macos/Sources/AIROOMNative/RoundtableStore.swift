import Combine
import Foundation
import AIROOMCore

@MainActor
final class RoundtableStore: ObservableObject {
    private let archiveStore: ArchiveStore
    private let activity: AgentActivity
    private let status: WorkbenchStatus
    private let runner: any CLIRunning
    private let workspace: URL
    private let notify: @MainActor (String, String) -> Void
    private var sharedChanges: AnyCancellable?
    let lounge: LoungeStore

    /// Roundtable calls running now; preparation and peer review run side by side.
    private var roundtableRunIDs: Set<UUID> = []
    private var cancelRoundtableQueue = false

    @Published var selectedRoundtableID: UUID?

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
         runner: any CLIRunning, workspace: URL, lounge: LoungeStore,
         notify: @escaping @MainActor (String, String) -> Void = { _, _ in }) {
        self.archiveStore = archiveStore
        self.activity = activity
        self.status = status
        self.runner = runner
        self.workspace = workspace
        self.lounge = lounge
        self.notify = notify
        sharedChanges = Publishers.Merge(archiveStore.objectWillChange, activity.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private var archive: SavedState {
        get { archiveStore.archive }
        set { archiveStore.archive = newValue }
    }
    private var storageAvailable: Bool { archiveStore.storageAvailable }
    private var persistence: LocalStateStore? { archiveStore.persistence }
    private var statusMessage: String? {
        get { status.message }
        set { status.message = newValue }
    }

    private(set) var roundtableRunning: Bool {
        get { activity.roundtableRunning }
        set { activity.roundtableRunning = newValue }
    }
    var roomRunning: Bool { activity.roomRunning }
    var language: InterfaceLanguage { archive.settings.language }
    var topics: [RoundtableTopic] { archive.roundtableTopics }
    var legacyTopics: [StoredRoundtable] { archive.roundtables }
    var handoffProjects: [ProjectFlow] { archive.projectFlows.filter { $0.step != .completed } }
    var enabledMemberIDs: [MemberID] { archiveStore.enabledMemberIDs }
    var memberIDs: [MemberID] { archive.members.map(\.agent) }

    func memberName(_ agent: MemberID) -> String { archive.memberName(agent) }

    func room(for topic: RoundtableTopic) -> TeamRoom? {
        topic.roomID.flatMap { id in archive.rooms.first { $0.id == id } }
    }

    func projectTitle(_ id: UUID) -> String {
        archive.projectFlows.first { $0.id == id }?.title
            ?? archive.projects.first { $0.id == id }?.title ?? ""
    }

    private func executor(of agent: MemberID) -> Executor { archiveStore.executor(of: agent) }
    private func t(_ key: String) -> String { status.text(key, language: language) }
    private func persist() { archiveStore.persist() }

    func stopRoundtable() {
        cancelRoundtableQueue = true
        for id in roundtableRunIDs { _ = runner.cancel(id: id) }
    }

    private var roundtableNames: [MemberID: String] {
        MemberPersona.names(in: archive)
    }

    private func topicIndex(_ id: UUID) -> Int? { archive.roundtableTopics.firstIndex(where: { $0.id == id }) }

    func openRoundtable(title: String, kind: RoundtableKind, material: String, attachments: [ChatAttachment],
                        folder: String = "", members: [MemberID], lead: MemberID, peerReview: Bool) {
        guard storageAvailable, !roundtableRunning else { return }
        let text = material.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty else { statusMessage = t("請寫下材料或要求。"); return }
        let chosen = enabledMemberIDs.filter(members.contains)
        guard chosen.count >= 2 else { statusMessage = t("圓桌至少需要兩位已啟用的成員。"); return }
        do { try PrivacyGuard.validatePrompt(text) } catch { statusMessage = error.localizedDescription; return }
        var readFolder = ""
        let typed = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty {
            let path = URL(fileURLWithPath: (typed as NSString).expandingTildeInPath).standardizedFileURL.path
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
                statusMessage = "\(t("找不到資料夾"))：\(typed)"; return
            }
            readFolder = path
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let topic = RoundtableTopic(title: name.isEmpty ? TopicNaming.title(from: text) : name, kind: kind, material: text,
                                    attachments: attachments, folder: readFolder, members: chosen, lead: chosen.contains(lead) ? lead : chosen[0],
                                    peerReview: peerReview)
        archive.roundtableTopics.insert(topic, at: 0)
        selectedRoundtableID = topic.id
        persist()
        prepareRoundtable(topic.id)
    }

    /// Independent preparation; contents stay hidden until everyone is done.
    func prepareRoundtable(_ id: UUID) {
        guard !roundtableRunning, let index = topicIndex(id) else { return }
        let topic = archive.roundtableTopics[index]
        let pending = topic.pendingPreparations
        guard [.preparing, .prepared].contains(topic.status), !pending.isEmpty else { return }
        archive.roundtableTopics[index].status = .preparing
        roundtableRunning = true
        cancelRoundtableQueue = false
        persist()
        Task {
            defer { roundtableRunning = false; persist() }
            let prepared: (files: [PreparedAttachment], inline: String, scratch: URL?)
            do { prepared = try AttachmentPreparation.prepare(topic.attachments, from: persistence) }
            catch { statusMessage = error.localizedDescription; return }
            defer { if let scratch = prepared.scratch { try? FileManager.default.removeItem(at: scratch) } }
            var material = topic
            if !prepared.inline.isEmpty { material.material += "\n\n" + prepared.inline }
            // Independent work: every member starts at once and none sees another's draft.
            await withTaskGroup(of: RoundtableSubmission?.self) { group in
                for agent in pending {
                    guard let member = archive.members.first(where: { $0.agent == agent }) else { continue }
                    let prompt = RoundtableFlow.preparePrompt(material, member: member, ownerName: archive.settings.ownerName,
                                                              team: archive.members)
                    let files = !executor(of: agent).acceptsFiles ? []
                        : executor(of: agent) == .codex ? prepared.files.filter { $0.attachment.kind != .pdf } : prepared.files
                    group.addTask { @MainActor [self] in
                        cancelRoundtableQueue ? nil : await roundtableCall(id, agent: agent, prompt: prompt, files: files,
                                                                           folder: topic.folder)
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
                notify(t("圓桌準備完成"), archive.roundtableTopics[current].title)
            }
        }
    }

    /// Reveal: optional peer review, then the lead's issue list, then deliberation.
    func revealRoundtable(_ id: UUID, skipPendingReviews: Bool = false) {
        guard !roundtableRunning, let index = topicIndex(id),
              [.prepared, .reviewing].contains(archive.roundtableTopics[index].status),
              archive.roundtableTopics[index].completed >= 1 else { return }
        archive.roundtableTopics[index].status = .reviewing
        roundtableRunning = true
        cancelRoundtableQueue = false
        persist()
        Task {
            defer { roundtableRunning = false; persist() }
            guard let current = topicIndex(id) else { return }
            let names = roundtableNames
            let topic = archive.roundtableTopics[current]
            if !skipPendingReviews {
                // Each member reviews the others' drafts; the reviews don't depend on one another.
                await withTaskGroup(of: RoundtableSubmission?.self) { group in
                    for agent in topic.pendingPeerReviews {
                        guard let member = archive.members.first(where: { $0.agent == agent }) else { continue }
                        let prompt = RoundtableFlow.peerReviewPrompt(topic, reviewer: member, names: names, persona: MemberPersona.workPersona(for: agent, in: archive))
                        group.addTask { @MainActor [self] in
                            cancelRoundtableQueue ? nil : await roundtableCall(id, agent: agent, prompt: prompt, files: [],
                                                                               folder: topic.folder)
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
            guard !cancelRoundtableQueue, let current = topicIndex(id) else { return }
            let updated = archive.roundtableTopics[current]
            guard skipPendingReviews || updated.pendingPeerReviews.isEmpty else { return }
            if updated.findings.isEmpty { await compileFindings(id) }
            guard !cancelRoundtableQueue else { return }
            startDeliberation(id)
        }
    }

    private func compileFindings(_ id: UUID) async {
        guard let index = topicIndex(id),
              let lead = archive.members.first(where: { $0.agent == archive.roundtableTopics[index].lead }) else { return }
        let topic = archive.roundtableTopics[index]
        let result = await roundtableCall(id, agent: topic.lead,
            prompt: RoundtableFlow.findingsPrompt(topic, lead: lead, names: roundtableNames, persona: MemberPersona.workPersona(for: lead.agent, in: archive)), files: [])
        guard let current = topicIndex(id) else { return }
        archive.roundtableTopics[current].findings = result.succeeded ? result.text : ""
        archive.roundtableTopics[current].findingsError = result.succeeded ? nil : (result.error ?? t("沒有回覆"))
        // Keep the deliberation room's briefing in step with the list.
        if let roomID = archive.roundtableTopics[current].roomID,
           let room = archive.rooms.firstIndex(where: { $0.id == roomID }) {
            archive.rooms[room].briefing = RoundtableFlow.briefing(archive.roundtableTopics[current], names: roundtableNames)
        }
        persist()
    }

    /// Retry a failed issue list (e.g. after a usage limit resets).
    func recompileFindings(_ id: UUID) {
        guard !roundtableRunning, !roomRunning, topicIndex(id) != nil else { return }
        roundtableRunning = true
        cancelRoundtableQueue = false
        Task {
            defer { roundtableRunning = false; persist() }
            await compileFindings(id)
        }
    }

    private func startDeliberation(_ id: UUID) {
        guard let index = topicIndex(id), archive.roundtableTopics[index].roomID == nil else { return }
        let topic = archive.roundtableTopics[index]
        var discussion = LoungeState(style: .meeting)
        discussion.handRaise = true
        let room = TeamRoom(title: "圓桌：\(topic.title)", participants: topic.members, lounge: discussion,
                            roundtableID: topic.id, briefing: RoundtableFlow.briefing(topic, names: roundtableNames),
                            readFolder: topic.folder)
        archive.rooms.append(room)
        archive.roundtableTopics[index].roomID = room.id
        archive.roundtableTopics[index].status = .discussing
        persist()
        lounge.dispatchRoomMessage(roomID: room.id, question: RoundtableFlow.deliberationOpening(topic), target: nil, displayName: t("你"))
    }

    func sendToDeliberation(_ id: UUID, text: String) {
        guard let index = topicIndex(id), let roomID = archive.roundtableTopics[index].roomID, !roomRunning else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 8_000 else { return }
        lounge.dispatchRoomMessage(roomID: roomID, question: value, target: nil, displayName: t("你"))
    }

    func adoptCandidate(_ id: UUID, agent: MemberID?) {
        guard let index = topicIndex(id), archive.roundtableTopics[index].kind.hasCandidates else { return }
        if let agent, !(archive.roundtableTopics[index].submission(agent)?.succeeded ?? false) { return }
        archive.roundtableTopics[index].adopted = agent
        persist()
    }

    func concludeRoundtable(_ id: UUID, by agent: MemberID) {
        guard let index = topicIndex(id), let roomID = archive.roundtableTopics[index].roomID else { return }
        lounge.writeMinutes(by: agent, in: roomID)
    }

    func confirmConclusion(_ id: UUID) {
        guard let index = topicIndex(id), archive.roundtableTopics[index].status == .conclusion,
              !archive.roundtableTopics[index].conclusion.isEmpty else { return }
        archive.roundtableTopics[index].status = .confirmed
        persist()
    }

    /// 帶回專案 (new-style): the conclusion becomes material for that project's next plan, once.
    func handoffTopicToFlow(_ id: UUID, flowID: UUID) {
        guard let index = topicIndex(id), archive.roundtableTopics[index].status == .confirmed,
              archive.roundtableTopics[index].handoffProjectID == nil,
              let flow = archive.projectFlows.firstIndex(where: { $0.id == flowID }) else { return }
        archive.projectFlows[flow].materials.append(RoundtableFlow.handoff(archive.roundtableTopics[index], names: roundtableNames))
        archive.roundtableTopics[index].handoffProjectID = flowID
        persist()
    }

    func deleteRoundtable(_ id: UUID) {
        guard !roundtableRunning, let index = topicIndex(id) else { return }
        if let roomID = archive.roundtableTopics[index].roomID {
            guard !roomRunning else { return }
            archive.rooms.removeAll { $0.id == roomID }
        }
        archive.roundtableTopics.remove(at: index)
        if selectedRoundtableID == id { selectedRoundtableID = archive.roundtableTopics.first?.id }
        persist()
    }

    /// With a folder, the member works with every tool in its own throwaway filtered copy
    /// of it (the runner makes one per call); without one, no tools. The issue list never
    /// gets the folder: it only merges what the members wrote.
    private func roundtableCall(_ id: UUID, agent: MemberID, prompt: String,
                                files: [PreparedAttachment], folder: String = "") async -> RoundtableSubmission {
        let runID = UUID()
        runner.reserve(runID)
        roundtableRunIDs.insert(runID)
        defer { roundtableRunIDs.remove(runID) }
        if let index = topicIndex(id) { archive.roundtableTopics[index].calls += 1 }
        do {
            var settings = archive.settings
            if !folder.isEmpty { settings.workspacePath = folder }
            let prompt = folder.isEmpty ? prompt : await WorkspaceStaging.promptWithWithheldFiles(prompt, folder: folder)
            let result = try await runner.runDetailed(id: runID, agent: agent, prompt: String(prompt.prefix(30_000)),
                                                      settings: settings, fallbackWorkspace: workspace,
                                                      access: folder.isEmpty ? .readOnly : .scratch,
                                                      options: CLIRunOptions(attachments: files), onUpdate: { _ in })
            guard !cancelRoundtableQueue else { throw CancellationError() }
            return RoundtableSubmission(agent: agent, text: result.text)
        } catch {
            return RoundtableSubmission(agent: agent, error: cancelRoundtableQueue ? t("已停止") : error.localizedDescription)
        }
    }

    /// Stores files picked for a new roundtable topic (same sealed store as desk attachments).
    func storeRoundtableAttachments(_ urls: [URL]) -> [ChatAttachment] {
        guard let persistence else { return [] }
        return urls.prefix(AttachmentPolicy.maxPerMessage).compactMap { url in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let attachment = try AttachmentPolicy.classify(fileName: url.lastPathComponent, data: data)
                try persistence.storeAttachment(data, id: attachment.id)
                return attachment
            } catch { statusMessage = error.localizedDescription; return nil }
        }
    }
}
