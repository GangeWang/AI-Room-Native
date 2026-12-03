import Combine
import Foundation
import AIROOMCore

@MainActor
final class LoungeStore: ObservableObject {
    private let archiveStore: ArchiveStore
    private let activity: AgentActivity
    private let status: WorkbenchStatus
    private let runner: any CLIRunning
    private let workspace: URL
    private let notify: @MainActor (String, String) -> Void
    private var sharedChanges: AnyCancellable?
    private var roomRunID: UUID?
    private var cancelRoomQueue = false

    @Published var roomDraft = ""
    @Published private(set) var selectedRoomID: UUID?
    @Published var roomTarget: MemberID?
    /// Pending lounge question the human is answering with the next message.
    @Published var answeringQuestionID: UUID?
    /// Inline lounge progress (summaries etc.), shown without a modal alert.
    @Published var loungeActivity: String?
    /// The member bubble currently "thinking", so Stop can settle it at once.
    private var loungePlaceholder: (room: UUID, entry: UUID)?

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus, runner: any CLIRunning,
         workspace: URL, notify: @escaping @MainActor (String, String) -> Void = { _, _ in }) {
        self.archiveStore = archiveStore
        self.activity = activity
        self.status = status
        self.runner = runner
        self.workspace = workspace
        self.notify = notify
        selectedRoomID = archiveStore.archive.rooms.first?.id
        sharedChanges = Publishers.Merge(archiveStore.objectWillChange, activity.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private var archive: SavedState {
        get { archiveStore.archive }
        set { archiveStore.archive = newValue }
    }
    private var storageAvailable: Bool { archiveStore.storageAvailable }
    private var persistence: LocalStateStore? { archiveStore.persistence }
    private var ownerName: String { archive.settings.ownerName }

    var statusMessage: String? {
        get { status.message }
        set { status.message = newValue }
    }
    private(set) var roomRunning: Bool {
        get { activity.roomRunning }
        set { activity.roomRunning = newValue }
    }
    var liveActive: Bool { activity.liveActive }
    var language: InterfaceLanguage { archive.settings.language }
    var members: [MemberCard] { archive.members }
    var memberIDs: [MemberID] { members.map(\.agent) }
    var enabledMemberIDs: [MemberID] { archiveStore.enabledMemberIDs }

    private func t(_ key: String) -> String { status.text(key, language: language) }
    private func persist() { archiveStore.persist() }

    func selectInitialRoom() {
        selectedRoomID = archive.rooms.first(where: \.isLounge)?.id
        if archive.rooms.isEmpty {
            archive.rooms = [TeamRoom()]
            selectedRoomID = archive.rooms[0].id
        }
    }

    func reloadAfterRestore() {
        selectedRoomID = archive.rooms.first(where: \.isLounge)?.id
        roomTarget = nil
        roomDraft = ""
        answeringQuestionID = nil
    }

    private var activeRoomIndex: Int? {
        if let selectedRoomID {
            return archive.rooms.firstIndex(where: { $0.id == selectedRoomID })
        }
        return archive.rooms.firstIndex(where: \.isLounge)
    }

    /// Lounge topics only; roundtable deliberation rooms live under the roundtable.
    var loungeRooms: [TeamRoom] { archive.rooms.filter(\.isLounge) }

    var activeRoom: TeamRoom? { activeRoomIndex.map { archive.rooms[$0] } }

    func roomEntries() -> [RoomEntry] { activeRoom?.entries ?? [] }

    /// New topic. By default the previous topic's summary is carried over so
    /// members need not start from scratch ("不再延續" opens it blank).
    func createRoom(carryOver: Bool = true) {
        guard storageAvailable, !roomRunning else { return }
        let previous = activeRoom
        let count = archive.rooms.count + 1
        let title = archive.settings.language == .english ? "Discussion \(count)" : "討論室 \(count)"
        var room = TeamRoom(title: title, participants: previous?.participants ?? enabledMemberIDs,
                            lounge: LoungeState(style: previous?.lounge.style ?? .chat))
        room.lounge.handRaise = previous?.lounge.handRaise ?? true
        room.lounge.hostPick = previous?.lounge.hostPick ?? false
        archive.rooms.insert(room, at: 0)
        selectedRoomID = room.id
        roomTarget = nil
        roomDraft = ""
        answeringQuestionID = nil
        persist()
        guard carryOver, let previous, previous.entries.contains(where: { $0.speaker != .system && $0.delivery == .completed }) else { return }
        let upToDate = previous.summaryThroughEntryID == previous.entries.last(where: { $0.delivery == .completed })?.id
        if upToDate && !previous.summary.isEmpty {
            setCarriedSummary(room.id, previous.summary)
        } else {
            summarizeRoom(previous.id, carryInto: room.id)
        }
    }

    private func setCarriedSummary(_ roomID: UUID, _ summary: String) {
        guard let index = archive.rooms.firstIndex(where: { $0.id == roomID }) else { return }
        archive.rooms[index].carriedSummary = String(summary.prefix(5_000))
        archive.rooms[index].entries.append(RoomEntry(speaker: .system, displayName: "AIROOM",
            body: t("已帶入上一個話題的摘要，成員不用從頭了解。")))
        persist()
    }

    func selectRoom(_ id: UUID) {
        // Only lounge topics: the live show and roundtables have their own pages.
        guard !roomRunning, archive.rooms.contains(where: { $0.id == id && $0.isLounge }) else { return }
        selectedRoomID = id
        roomTarget = nil
        roomDraft = ""
        answeringQuestionID = nil
    }

    func sendToRoom() {
        guard storageAvailable, !liveActive, let room = activeRoom else { return }
        // A chat accepts interjections at any time; a meeting round must finish first.
        guard !roomRunning || room.lounge.style == .chat else {
            statusMessage = t("會議正在進行，請等這一輪結束或按停止。"); return
        }
        let question = roomDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, question.count <= 8_000 else {
            statusMessage = "共用對話室每則訊息需介於 1 至 8,000 字。"; return
        }
        do { try PrivacyGuard.validatePrompt(question) }
        catch { statusMessage = error.localizedDescription; return }
        roomDraft = ""
        let answering = answeringQuestionID
        answeringQuestionID = nil
        dispatchRoomMessage(roomID: room.id, question: question, target: roomTarget, displayName: t("你"),
                            answering: answering)
    }

    private func presentMembers(in roomIndex: Int) -> [MemberCard] {
        let participants = archive.rooms[roomIndex].participants
        return archive.members.filter { $0.enabled && participants.contains($0.agent) }
            .sorted { participants.firstIndex(of: $0.agent)! < participants.firstIndex(of: $1.agent)! }
    }

    func dispatchRoomMessage(roomID: UUID, question: String, target: MemberID?,
                                     displayName: String, answering: UUID? = nil) {
        guard storageAvailable, !liveActive,
              let roomIndex = archive.rooms.firstIndex(where: { $0.id == roomID }) else { return }
        let members = presentMembers(in: roomIndex)
        guard !members.isEmpty else { statusMessage = "請先啟用至少一位成員"; return }
        do { try PrivacyGuard.validatePrompt(question) }
        catch { statusMessage = error.localizedDescription; return }
        let entryID = UUID()
        archive.rooms[roomIndex].entries.append(RoomEntry(id: entryID, speaker: .user, displayName: displayName, body: question))
        archive.rooms[roomIndex].updatedAt = .now
        let mentions = target.map { [$0] } ?? LoungeEngine.mentions(in: question, members: members)
        LoungeEngine.humanSpoke(&archive.rooms[roomIndex].lounge, mentions: mentions,
                                present: members.map(\.agent), entryID: entryID, answering: answering)
        persist()
        // A running chat picks the new message up on its next turn.
        if !roomRunning { startLounge(roomID) }
    }

    private func startLounge(_ roomID: UUID) {
        roomRunning = true
        cancelRoomQueue = false
        Task { await runLounge(roomID) }
    }

    /// One member at a time until the chat winds down, the meeting round (and
    /// hand raising) ends, the human stops it, or a reply cannot be confirmed.
    private func runLounge(_ roomID: UUID) async {
        defer { roomRunID = nil; roomRunning = false; persist() }
        let settings = archive.settings
        while !cancelRoomQueue, let index = archive.rooms.firstIndex(where: { $0.id == roomID }) {
            let members = presentMembers(in: index)
            let present = members.map(\.agent)
            let state = archive.rooms[index].lounge
            guard state.phase == .talking || state.phase == .closing else { break }
            if state.style == .chat && state.phase == .talking && state.calls >= LoungeEngine.chatBudget {
                archive.rooms[index].lounge.phase = .paused
                archive.rooms[index].lounge.reason = t("這段聊天已經聊了一陣子，先停下來等你。說句話或按「繼續聊」就會接著聊。")
                break
            }
            let preferences = Dictionary(members.map { ($0.agent, $0.talkativeness) }, uniquingKeysWith: { a, _ in a })
            guard let speaker = LoungeEngine.nextSpeaker(state, present: present, talkativeness: preferences),
                  let member = members.first(where: { $0.agent == speaker }) else {
                if state.style == .meeting && state.phase == .talking {
                    if await raiseHands(roomID) { continue }
                } else {
                    archive.rooms[index].lounge.phase = .idle
                }
                break
            }
            let runID = UUID(), entryID = UUID()
            runner.reserve(runID)
            roomRunID = runID
            // Everything up to here is what this member's CLI conversation will have seen.
            let seenThrough = archive.rooms[index].entries.last?.id
            archive.rooms[index].entries.append(RoomEntry(id: entryID, speaker: .assistant, agent: speaker,
                displayName: member.name, body: t("正在想……"), delivery: .inProgress))
            loungePlaceholder = (roomID, entryID)
            persist()
            defer { loungePlaceholder = nil }
            let prompt = LoungeEngine.turnPrompt(room: archive.rooms[index], member: member, present: members,
                                                 state: state, ownerName: ownerName, language: settings.language)
            let session = archive.rooms[index].sessions[speaker.rawValue]
            let resumeID = session.flatMap { s in archive.rooms[index].entries.contains(where: { $0.id == s.through }) ? s.id : nil }
            let profile = member.profile(team: members, ownerName: ownerName)
            let fingerprint = MemberLife.fingerprint(persona: member.persona, profile: profile)
            let sentPrompt = resumeID.map { _ in
                let delta = LoungeEngine.turnDelta(room: archive.rooms[index], member: member, state: state,
                                                   since: session!.through, ownerName: ownerName, language: settings.language)
                return MemberLife.needsRefresh(seen: session?.profile, persona: member.persona, profile: profile)
                    ? MemberLife.refreshNote(persona: member.persona, profile: profile, ownerName: ownerName) + "\n\n" + delta : delta
            } ?? prompt
            // A project room may read a filtered copy of the project folder.
            var turnSettings = settings
            let readFolder = archive.rooms[index].readFolder
            if !readFolder.isEmpty { turnSettings.workspacePath = readFolder }
            let turnPrompt = readFolder.isEmpty ? sentPrompt : await WorkspaceStaging.promptWithWithheldFiles(sentPrompt, folder: readFolder)
            let turnFallback = readFolder.isEmpty ? prompt : await WorkspaceStaging.promptWithWithheldFiles(prompt, folder: readFolder)
            do {
                let result = try await runner.runDetailed(id: runID, agent: speaker, prompt: turnPrompt, settings: turnSettings,
                    // A roundtable room works like the preparation: every tool, on a throwaway copy.
                    fallbackWorkspace: workspace,
                    access: readFolder.isEmpty ? .readOnly : archive.rooms[index].roundtableID != nil ? .scratch : .readFiles,
                    options: CLIRunOptions(session: SessionPlan(resumeID: resumeID, fallbackPrompt: turnFallback)), onUpdate: { _ in })
                let text = result.text
                guard let current = archive.rooms.firstIndex(where: { $0.id == roomID }) else { break }
                if let id = result.sessionID, let seenThrough {
                    archive.rooms[current].sessions[speaker.rawValue] = RoomSession(id: id, through: seenThrough, profile: fingerprint)
                }
                if cancelRoomQueue {
                    archiveStore.finishRoomReply(roomID: roomID, entryID: entryID, text: t("已停止；這則回覆沒有轉交。"), delivery: .interrupted)
                    break
                }
                let reply = LoungeEngine.parseReply(text)
                let questionsBefore = archive.rooms[current].lounge.pendingQuestions.count
                let outcome = LoungeEngine.apply(reply, from: speaker, present: present,
                                                 state: &archive.rooms[current].lounge, entryID: entryID, names: archiveStore.memberNames)
                if archive.rooms[current].lounge.pendingQuestions.count > questionsBefore {
                    notify("\(member.name) \(t("問你"))", reply.body)
                }
                switch outcome {
                case .show(let body):
                    archiveStore.finishRoomReply(roomID: roomID, entryID: entryID, text: body, delivery: .completed)
                case .reaction(let emoji):
                    archiveStore.finishRoomReply(roomID: roomID, entryID: entryID, text: emoji, delivery: .completed)
                    if let entry = archive.rooms[current].entries.firstIndex(where: { $0.id == entryID }) {
                        archive.rooms[current].entries[entry].isReaction = true
                    }
                case .silent:
                    archive.rooms[current].entries.removeAll { $0.id == entryID }
                case .ended(let reason):
                    if reply.body.isEmpty { archive.rooms[current].entries.removeAll { $0.id == entryID } }
                    else { archiveStore.finishRoomReply(roomID: roomID, entryID: entryID, text: reply.body, delivery: .completed) }
                    archive.rooms[current].entries.append(RoomEntry(speaker: .system, displayName: "AIROOM", body: t(reason)))
                }
                persist()
            } catch {
                if let current = archive.rooms.firstIndex(where: { $0.id == roomID }) {
                    archive.rooms[current].sessions[speaker.rawValue] = nil // unconfirmed: start fresh next time
                }
                if cancelRoomQueue { break } // Stop already settled the bubble.
                archiveStore.finishRoomReply(roomID: roomID, entryID: entryID, text: "結果待核對: \(error.localizedDescription)",
                                delivery: .failed)
                if let current = archive.rooms.firstIndex(where: { $0.id == roomID }) {
                    archive.rooms[current].lounge.phase = .paused
                    archive.rooms[current].lounge.reason = t("\(member.name) 這次沒有完成回覆，已暫停，沒有自動重送。檢查連線或額度後可按「繼續」。")
                }
                break
            }
        }
        if !cancelRoomQueue, let index = archive.rooms.firstIndex(where: { $0.id == roomID }),
           [.waitingUser, .awaitingHost, .paused].contains(archive.rooms[index].lounge.phase) {
            notify(t("茶歇室在等你"), archive.rooms[index].lounge.reason ?? archive.rooms[index].title)
        }
        if cancelRoomQueue, let index = archive.rooms.firstIndex(where: { $0.id == roomID }),
           [.talking, .closing, .raising].contains(archive.rooms[index].lounge.phase) {
            archive.rooms[index].lounge.phase = .paused
            archive.rooms[index].lounge.reason = t("你已停止討論。")
        }
    }

    /// Meeting hand raising. Returns true when someone was chosen to add something.
    private func raiseHands(_ roomID: UUID) async -> Bool {
        guard let index = archive.rooms.firstIndex(where: { $0.id == roomID }) else { return false }
        let state = archive.rooms[index].lounge
        let members = presentMembers(in: index)
        let candidates = members.filter { !state.supplemented.contains($0.agent) }
        guard state.handRaise, !state.mentionedOnly, !candidates.isEmpty else {
            archive.rooms[index].lounge.phase = .waitingUser
            return false
        }
        archive.rooms[index].lounge.phase = .raising
        archive.rooms[index].lounge.hands = [:]
        persist()
        let settings = archive.settings
        var votes: [String: HandVote] = [:]
        for member in candidates {
            if cancelRoomQueue { return false }
            guard let current = archive.rooms.firstIndex(where: { $0.id == roomID }) else { return false }
            let runID = UUID()
            roomRunID = runID
            let prompt = LoungeEngine.handPrompt(room: archive.rooms[current], member: member,
                                                 state: archive.rooms[current].lounge, language: settings.language)
            // A failed or unreadable bid counts as "no hand", never as a guess.
            let text = try? await runner.run(id: runID, agent: member.agent, prompt: prompt, settings: settings,
                                             fallbackWorkspace: workspace, onUpdate: { _ in })
            votes[member.agent.rawValue] = text.flatMap(LoungeEngine.parseHand) ?? HandVote(want: 0, why: t("沒有回覆"))
            archive.rooms[current].lounge.hands = votes
        }
        guard let current = archive.rooms.firstIndex(where: { $0.id == roomID }), !cancelRoomQueue else { return false }
        var lounge = archive.rooms[current].lounge
        let raised = votes.contains { $0.value.want > 0 }
        if !raised {
            lounge.phase = .waitingUser
            lounge.reason = t("這一輪大家都沒有要補充的，等你說話。")
        } else if lounge.hostPick {
            lounge.phase = .awaitingHost
            lounge.reason = t("有人舉手了，請點名誰補充。")
        } else if let chosen = LoungeEngine.chooseHand(votes, state: lounge, present: members.map(\.agent)) {
            lounge.supplemented.append(chosen)
            lounge.meetingPending = [chosen]
            lounge.phase = .talking
        } else {
            lounge.phase = .waitingUser
        }
        archive.rooms[current].lounge = lounge
        persist()
        return lounge.phase == .talking
    }

    // MARK: Lounge controls
    func setLoungeStyle(_ style: LoungeStyle) {
        guard !roomRunning, let index = activeRoomIndex, archive.rooms[index].lounge.style != style else { return }
        var lounge = LoungeState(style: style)
        lounge.handRaise = archive.rooms[index].lounge.handRaise
        lounge.hostPick = archive.rooms[index].lounge.hostPick
        lounge.questions = archive.rooms[index].lounge.questions
        archive.rooms[index].lounge = lounge
        archive.rooms[index].sessions = [:] // the rules changed: members start new CLI conversations
        persist()
    }

    func setLoungeOption(handRaise: Bool? = nil, hostPick: Bool? = nil) {
        guard let index = activeRoomIndex else { return }
        if let handRaise { archive.rooms[index].lounge.handRaise = handRaise }
        if let hostPick { archive.rooms[index].lounge.hostPick = hostPick }
        persist()
    }

    /// Resume a paused chat or meeting without a new human message.
    func continueLounge(in roomID: UUID? = nil) {
        guard !roomRunning,
              let index = roomID.flatMap({ id in archive.rooms.firstIndex(where: { $0.id == id }) }) ?? activeRoomIndex else { return }
        var lounge = archive.rooms[index].lounge
        guard lounge.phase == .paused else { return }
        lounge.phase = lounge.proposalFrom != nil ? .closing : .talking
        lounge.calls = 0
        lounge.reason = nil
        if lounge.style == .meeting && lounge.meetingPending.isEmpty { lounge.phase = .waitingUser }
        archive.rooms[index].lounge = lounge
        persist()
        if lounge.phase != .waitingUser { startLounge(archive.rooms[index].id) }
    }

    /// Host picks who adds something after hands went up (nil = nobody).
    func pickHand(_ agent: MemberID?, in roomID: UUID? = nil) {
        guard !roomRunning, let index = roomID.flatMap({ id in archive.rooms.firstIndex(where: { $0.id == id }) }) ?? activeRoomIndex,
              archive.rooms[index].lounge.phase == .awaitingHost else { return }
        if let agent {
            archive.rooms[index].lounge.supplemented.append(agent)
            archive.rooms[index].lounge.meetingPending = [agent]
            archive.rooms[index].lounge.phase = .talking
            archive.rooms[index].lounge.reason = nil
            persist()
            startLounge(archive.rooms[index].id)
        } else {
            archive.rooms[index].lounge.phase = .waitingUser
            archive.rooms[index].lounge.reason = nil
            persist()
        }
    }

    func answerQuestion(_ question: LoungeQuestion) {
        answeringQuestionID = question.id
        let name = archive.members.first(where: { $0.agent == question.from })?.name ?? question.from.rawValue
        if !roomDraft.hasPrefix("@") { roomDraft = "@\(name) " + roomDraft }
    }

    func dismissQuestion(_ id: UUID) {
        guard let index = activeRoomIndex,
              let question = archive.rooms[index].lounge.questions.firstIndex(where: { $0.id == id }) else { return }
        archive.rooms[index].lounge.questions[question].answered = true
        if answeringQuestionID == id { answeringQuestionID = nil }
        persist()
    }

    /// Ends the meeting: one member writes conclusions, disagreements and next steps.
    func writeMinutes(by agent: MemberID, in roomID: UUID? = nil) {
        guard storageAvailable, !roomRunning,
              let index = roomID.flatMap({ id in archive.rooms.firstIndex(where: { $0.id == id }) }) ?? activeRoomIndex,
              let member = presentMembers(in: index).first(where: { $0.agent == agent }) else { return }
        let roomID = archive.rooms[index].id
        let attendees = presentMembers(in: index)
        let prompt = LoungeEngine.minutesPrompt(room: archive.rooms[index], state: archive.rooms[index].lounge,
                                                attendees: attendees, ownerName: ownerName, language: archive.settings.language)
        archive.rooms[index].lounge.phase = .summarizing
        archive.rooms[index].lounge.reason = nil
        let entryID = UUID(), runID = UUID()
        archive.rooms[index].entries.append(RoomEntry(id: entryID, speaker: .assistant, agent: agent,
            displayName: member.name, body: t("正在整理會議紀要……"), delivery: .inProgress, isMinutes: true))
        roomRunning = true
        cancelRoomQueue = false
        roomRunID = runID
        persist()
        let settings = archive.settings
        Task {
            defer { roomRunID = nil; roomRunning = false; persist() }
            do {
                let text = try await runner.run(id: runID, agent: agent, prompt: prompt, settings: settings,
                                                fallbackWorkspace: workspace) { [weak self] output in
                    Task { @MainActor [weak self] in self?.archiveStore.updateRoomReply(roomID: roomID, entryID: entryID, text: output) }
                }
                archiveStore.finishRoomReply(roomID: roomID, entryID: entryID, text: text, delivery: .completed)
                if let current = archive.rooms.firstIndex(where: { $0.id == roomID }) {
                    archive.rooms[current].lounge.phase = .idle
                    archive.rooms[current].lounge.meetingStartEntryID = nil
                    archive.rooms[current].lounge.reason = t("會議紀要已整理，會議結束。")
                    // A roundtable's minutes become its conclusion, awaiting confirmation.
                    if let topicID = archive.rooms[current].roundtableID,
                       let topic = archive.roundtableTopics.firstIndex(where: { $0.id == topicID }) {
                        archive.roundtableTopics[topic].conclusion = text
                        archive.roundtableTopics[topic].status = .conclusion
                        archive.roundtableTopics[topic].calls += 1
                    }
                }
                notify(t("會議紀要已整理"), text)
            } catch {
                archiveStore.finishRoomReply(roomID: roomID, entryID: entryID, text: "結果待核對: \(error.localizedDescription)",
                                delivery: cancelRoomQueue ? .interrupted : .failed)
                if let current = archive.rooms.firstIndex(where: { $0.id == roomID }) {
                    archive.rooms[current].lounge.phase = .waitingUser
                }
            }
        }
    }

    /// Compress context: a member summarises the topic; later prompts use the
    /// summary plus newer messages. The original messages are kept.
    func compressRoom() {
        guard let room = activeRoom else { return }
        summarizeRoom(room.id, carryInto: nil)
    }

    private func summarizeRoom(_ roomID: UUID, carryInto target: UUID?) {
        guard storageAvailable, !roomRunning, let index = archive.rooms.firstIndex(where: { $0.id == roomID }),
              let member = archive.members.first(where: { $0.enabled && archive.rooms[index].participants.contains($0.agent) })
                ?? archive.members.first(where: \.enabled),
              let last = archive.rooms[index].entries.last(where: { $0.delivery == .completed && $0.speaker != .system }) else { return }
        let prompt = LoungeEngine.summaryPrompt(room: archive.rooms[index], language: archive.settings.language)
        let runID = UUID()
        roomRunning = true
        cancelRoomQueue = false
        roomRunID = runID
        loungeActivity = target == nil ? t("正在壓縮上下文……") : t("正在整理上一個話題的摘要……")
        let settings = archive.settings
        Task {
            defer { roomRunID = nil; roomRunning = false; loungeActivity = nil; persist() }
            do {
                let summary = try await runner.run(id: runID, agent: member.agent, prompt: prompt, settings: settings,
                                                   fallbackWorkspace: workspace, onUpdate: { _ in })
                guard !cancelRoomQueue, let current = archive.rooms.firstIndex(where: { $0.id == roomID }) else { return }
                archive.rooms[current].summary = String(summary.prefix(5_000))
                archive.rooms[current].summaryThroughEntryID = last.id
                if let target { setCarriedSummary(target, summary) }
                else {
                    archive.rooms[current].entries.append(RoomEntry(speaker: .system, displayName: "AIROOM",
                        body: t("已壓縮上下文：之後成員會從摘要繼續，原本的訊息都保留。")))
                }
            } catch {
                statusMessage = "\(t("摘要沒有完成")): \(error.localizedDescription)"
            }
        }
    }

    func clearRoom() {
        guard !roomRunning, let index = activeRoomIndex else { return }
        let old = archive.rooms[index].lounge
        var lounge = LoungeState(style: old.style)
        lounge.handRaise = old.handRaise
        lounge.hostPick = old.hostPick
        archive.rooms[index].entries = []
        archive.rooms[index].lounge = lounge
        archive.rooms[index].summary = ""
        archive.rooms[index].summaryThroughEntryID = nil
        archive.rooms[index].carriedSummary = ""
        archive.rooms[index].sessions = [:]
        archive.rooms[index].updatedAt = .now
        answeringQuestionID = nil
        persist()
    }

    func roomMarkdown() -> String { activeRoom.map { LoungeEngine.markdown(room: $0) } ?? "" }

    func stopRoom() {
        cancelRoomQueue = true
        if let id = roomRunID { _ = runner.cancel(id: id) }
        // Don't leave a bubble spinning while the CLI winds down.
        if let pending = loungePlaceholder {
            archiveStore.finishRoomReply(roomID: pending.room, entryID: pending.entry, text: t("已停止，這則回覆沒有轉交。"), delivery: .interrupted)
            loungePlaceholder = nil
            persist()
        }
    }

    func setRoomParticipant(_ agent: MemberID, included: Bool) {
        guard !roomRunning, let index = activeRoomIndex else { return }
        archive.rooms[index].participants.removeAll(where: { $0 == agent })
        if included { archive.rooms[index].participants.append(agent) }
        if !included && roomTarget == agent { roomTarget = nil }
        persist()
    }

    // MARK: Daily opening and member chat

    /// The window was opened (or the app brought forward): the first time each day, one member greets.
    func handleWindowOpened(now: Date) {
        guard storageAvailable else { return }
        let due = archive.dailyOpening.opened(now: now)
        persist()
        guard due, !liveActive, !roomRunning else { return }
        Task { await runDailyOpening(now: now) }
    }

    /// The configured room, or the most recently used lounge room.
    private func dailyLifeRoom(_ preferred: UUID?) -> Int? {
        if let preferred, let index = archive.rooms.firstIndex(where: { $0.id == preferred && $0.isLounge }) { return index }
        return archive.rooms.indices.filter { archive.rooms[$0].isLounge }.max { archive.rooms[$0].updatedAt < archive.rooms[$1].updatedAt }
    }

    private func runDailyOpening(now: Date) async {
        guard let roomIndex = dailyLifeRoom(archive.dailyOpening.roomID) else { return }
        let present = presentMembers(in: roomIndex)
        guard let agent = MemberLife.nextGreeter(present.map(\.agent), last: archive.dailyOpening.lastAgent),
              let member = present.first(where: { $0.agent == agent }) else { return }
        archive.dailyOpening.lastAgent = agent
        let roomID = archive.rooms[roomIndex].id
        let prompt = MemberLife.openingPrompt(member: member, team: archive.members, room: archive.rooms[roomIndex],
                                              ownerName: ownerName, now: now)
        _ = await postLifeLine(roomID: roomID, member: member, prompt: prompt)
        resumeLoungeIfAsked(roomID)
    }

    /// Two lines of small talk between two members, using their routines and relations.
    func runMemberChat(roomID: UUID) async {
        guard !roomRunning, let roomIndex = archive.rooms.firstIndex(where: { $0.id == roomID }) else { return }
        let pair = presentMembers(in: roomIndex).shuffled().prefix(2)
        guard pair.count == 2, let first = pair.first, let second = pair.last else { return }
        let opener = MemberLife.chatPrompt(member: first, other: second, team: archive.members, ownerName: ownerName)
        if let line = await postLifeLine(roomID: roomID, member: first, prompt: opener), !cancelRoomQueue {
            let answer = MemberLife.chatPrompt(member: second, other: first, team: archive.members, ownerName: ownerName, reply: line)
            _ = await postLifeLine(roomID: roomID, member: second, prompt: answer)
        }
        resumeLoungeIfAsked(roomID)
    }

    /// One stateless line in the room. Returns the text, or nil when it failed or was stopped
    /// (a failed line is removed; nothing is retried).
    private func postLifeLine(roomID: UUID, member: MemberCard, prompt: String) async -> String? {
        guard !roomRunning, let index = archive.rooms.firstIndex(where: { $0.id == roomID }) else { return nil }
        let runID = UUID(), entryID = UUID()
        roomRunning = true
        cancelRoomQueue = false
        roomRunID = runID
        archive.rooms[index].entries.append(RoomEntry(id: entryID, speaker: .assistant, agent: member.agent,
            displayName: member.name, body: t("正在想……"), delivery: .inProgress))
        loungePlaceholder = (roomID, entryID)
        persist()
        defer { roomRunID = nil; roomRunning = false; loungePlaceholder = nil; persist() }
        do {
            let text = try await runner.run(id: runID, agent: member.agent, prompt: String(prompt.prefix(30_000)),
                                            settings: archive.settings, fallbackWorkspace: workspace, onUpdate: { _ in })
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cancelRoomQueue, !text.isEmpty else {
                if !cancelRoomQueue { archive.rooms.indices.forEach { archive.rooms[$0].entries.removeAll { $0.id == entryID } } }
                return nil
            }
            archiveStore.finishRoomReply(roomID: roomID, entryID: entryID, text: String(text.prefix(2_000)), delivery: .completed)
            // This member's continued conversation never sees its own lines; let it start afresh with the full room.
            if let current = archive.rooms.firstIndex(where: { $0.id == roomID }) {
                archive.rooms[current].sessions[member.agent.rawValue] = nil
            }
            return text
        } catch {
            if !cancelRoomQueue { archive.rooms.indices.forEach { archive.rooms[$0].entries.removeAll { $0.id == entryID } } }
            statusMessage = t("\(member.name) 的日常發言沒有完成：\(error.localizedDescription)")
            return nil
        }
    }

    /// The owner spoke while a daily line was running: answer now.
    private func resumeLoungeIfAsked(_ roomID: UUID) {
        guard !cancelRoomQueue, !roomRunning, let index = archive.rooms.firstIndex(where: { $0.id == roomID }),
              archive.rooms[index].lounge.phase == .talking else { return }
        startLounge(roomID)
    }

    // MARK: Image generation

    /// Codex can draw here: a visible lounge room, Codex enabled and present, nothing else running.
    var canGenerateImage: Bool {
        guard storageAvailable, !roomRunning, !liveActive, let index = activeRoomIndex, archive.rooms[index].isLounge else { return false }
        return presentMembers(in: index).contains { $0.executor == .codex }
    }

    /// Stores a picked picture as a reference for an image request (PNG, JPG or WebP, up to 5 MB).
    func storeImageReference(_ url: URL) -> RoomImage? {
        guard let persistence else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), data.count <= 5 * 1_048_576 else {
            statusMessage = t("參考圖片需在 5 MB 以內。"); return nil
        }
        guard let type = GeneratedImages.imageType(data) else {
            statusMessage = t("參考圖片只支援 PNG、JPG 或 WebP。"); return nil
        }
        let attachment = ChatAttachment(fileName: url.lastPathComponent, kind: .image, mediaType: type.mediaType, byteCount: data.count)
        do { try persistence.storeAttachment(data, id: attachment.id) }
        catch { statusMessage = error.localizedDescription; return nil }
        return RoomImage(attachment: attachment)
    }

    func imageData(_ image: RoomImage) -> Data? { try? persistence?.loadAttachment(id: image.attachment.id) }

    /// Asks a member who runs on Codex for one picture. A failed or stopped request is never re-sent.
    func generateImage(request: String, references: [RoomImage]) {
        let request = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canGenerateImage, let index = activeRoomIndex, !request.isEmpty, request.count <= 4_000,
              let member = presentMembers(in: index).first(where: { $0.executor == .codex }) else { return }
        do { try PrivacyGuard.validatePrompt(request) }
        catch { statusMessage = error.localizedDescription; return }
        let roomID = archive.rooms[index].id, entryID = UUID(), runID = UUID()
        archive.rooms[index].entries.append(RoomEntry(speaker: .user, displayName: t("你"), body: request,
                                                      isImageRequest: true, images: references))
        archive.rooms[index].entries.append(RoomEntry(id: entryID, speaker: .assistant, agent: member.agent, displayName: member.name,
                                                      body: t("正在畫圖……"), delivery: .inProgress, isImageRequest: true))
        archive.rooms[index].updatedAt = .now
        if archive.rooms[index].entries.count == 2 { archive.rooms[index].title = TopicNaming.title(from: request) }
        roomDraft = ""
        roomRunning = true
        cancelRoomQueue = false
        roomRunID = runID
        loungePlaceholder = (roomID, entryID)
        persist()
        let prompt = GeneratedImages.prompt(request: request, member: member, team: archive.members,
                                            ownerName: ownerName, references: references.count)
        let settings = archive.settings
        Task {
            defer { roomRunID = nil; roomRunning = false; loungePlaceholder = nil; persist() }
            var scratch: URL?
            defer { if let scratch { try? FileManager.default.removeItem(at: scratch) } }
            do {
                let prepared = try archiveStore.prepareAttachments(references.map(\.attachment))
                scratch = prepared.scratch
                let result = try await runner.runDetailed(id: runID, agent: member.agent, prompt: prompt, settings: settings,
                    fallbackWorkspace: workspace, access: .readOnly,
                    options: CLIRunOptions(attachments: prepared.files, imageGeneration: true), onUpdate: { _ in })
                guard !cancelRoomQueue else { return } // Stop already settled the bubble.
                let images = try saveGeneratedImages(result.images)
                let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                archiveStore.finishRoomReply(roomID: roomID, entryID: entryID, text: text.isEmpty ? t("畫好了。") : String(text.prefix(4_000)),
                                delivery: .completed)
                if let room = archive.rooms.firstIndex(where: { $0.id == roomID }),
                   let entry = archive.rooms[room].entries.firstIndex(where: { $0.id == entryID }) {
                    archive.rooms[room].entries[entry].images = images
                    // Codex's continued room conversation never sees its own lines; start it afresh.
                    archive.rooms[room].sessions[member.agent.rawValue] = nil
                }
                notify(t("\(member.name) 畫好了"), text)
            } catch {
                guard !cancelRoomQueue else { return }
                archiveStore.finishRoomReply(roomID: roomID, entryID: entryID,
                                text: t("圖片沒有完成，沒有自動重送：") + error.localizedDescription, delivery: .failed)
            }
        }
    }

    private func saveGeneratedImages(_ payloads: [GeneratedImagePayload]) throws -> [RoomImage] {
        guard let persistence else { throw StateProtectionError.encryptionUnavailable }
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        return try payloads.prefix(10).map { payload in
            let image = try GeneratedImages.bytes(of: payload, codexHome: home)
            let attachment = ChatAttachment(fileName: "AIROOM-圖片.\(image.fileExtension)", kind: .image,
                                            mediaType: image.mediaType, byteCount: image.data.count)
            try persistence.storeAttachment(image.data, id: attachment.id)
            return RoomImage(attachment: attachment, revisedPrompt: payload.revisedPrompt)
        }
    }
}
