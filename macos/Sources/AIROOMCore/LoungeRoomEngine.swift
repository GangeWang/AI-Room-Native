import Foundation

/// Everything a lounge room uses from outside itself, passed in so tests can use stand-ins.
public struct LoungeRoomServices {
    public var runner: any CLITaskRunning
    /// The working folder calls fall back to when the settings name none.
    public var workspace: URL
    /// What is running across the app; features that must not overlap check it here.
    public var activity: ActivityState
    /// A result for the host, separate from persisted text.
    public var report: @MainActor (RoomReport) -> Void
    /// Inline progress (summaries), or nil when it is done.
    public var progress: @MainActor (RoomProgress?) -> Void
    /// A notification and its unmodified content.
    public var notify: @MainActor (RoomNotice, String) -> Void

    public init(runner: any CLITaskRunning, workspace: URL,
                activity: ActivityState,
                report: @escaping @MainActor (RoomReport) -> Void = { _ in },
                progress: @escaping @MainActor (RoomProgress?) -> Void = { _ in },
                notify: @escaping @MainActor (RoomNotice, String) -> Void = { _, _ in }) {
        self.runner = runner
        self.workspace = workspace
        self.activity = activity
        self.report = report
        self.progress = progress
        self.notify = notify
    }
}

/// Runs the lounge and meeting rooms: turn taking, hand raising, minutes,
/// summaries and the members' daily lines. Every operation names its room;
/// which room the owner is looking at is the app's business.
@MainActor
public final class LoungeRoomEngine: SavedStateBacked {
    let state: any SavedStateHolding
    private let services: LoungeRoomServices
    private var runID: UUID?
    private var cancelQueue = false
    /// The member bubble currently "thinking", so Stop can settle it at once.
    private var placeholder: (room: UUID, entry: UUID)?

    public init(state: any SavedStateHolding, services: LoungeRoomServices) {
        self.state = state
        self.services = services
    }

    private var running: Bool {
        get { services.activity.roomRunning }
        set { services.activity.roomRunning = newValue }
    }
    private var ownerName: String { archive.settings.ownerName }
    private var storageAvailable: Bool { state.storageAvailable }
    private func index(of roomID: UUID) -> Int? { archive.rooms.firstIndex(where: { $0.id == roomID }) }

    private func presentMembers(in roomIndex: Int) -> [MemberCard] {
        let participants = archive.rooms[roomIndex].participants
        return archive.members.filter { $0.enabled && participants.contains($0.agent) }
            .sorted { participants.firstIndex(of: $0.agent)! < participants.firstIndex(of: $1.agent)! }
    }

    // MARK: Rooms

    /// A new lounge topic after `previous` (the room the owner was in). Unless `carryOver`
    /// is off, the previous topic's summary comes along so members need not start from scratch.
    /// Returns the new room's id, or nil when a room is busy or nothing can be saved.
    public func createRoom(after previous: UUID?, carryOver: Bool) -> UUID? {
        guard storageAvailable, !running else { return nil }
        let previous = previous.flatMap(index(of:)).map { archive.rooms[$0] }
        let count = archive.rooms.count + 1
        let title = AppName.discussionRoom.text("\(count)", in: archive.settings.language)
        var room = TeamRoom(title: title, participants: previous?.participants ?? archive.members.filter(\.enabled).map(\.agent),
                            lounge: LoungeState(style: previous?.lounge.style ?? .chat))
        room.lounge.handRaise = previous?.lounge.handRaise ?? true
        room.lounge.hostPick = previous?.lounge.hostPick ?? false
        archive.rooms.insert(room, at: 0)
        persist()
        guard carryOver, let previous, previous.entries.contains(where: { $0.speaker != .system && $0.delivery == .completed })
        else { return room.id }
        let upToDate = previous.summaryThroughEntryID == previous.entries.last(where: { $0.delivery == .completed })?.id
        if upToDate && !previous.summary.isEmpty {
            setCarriedSummary(room.id, previous.summary)
        } else {
            summarize(previous.id, carryInto: room.id)
        }
        return room.id
    }

    private func setCarriedSummary(_ roomID: UUID, _ summary: String) {
        guard let index = index(of: roomID) else { return }
        archive.rooms[index].carriedSummary = String(summary.prefix(5_000))
        archive.rooms[index].entries.append(RoomEntry(speaker: .system, displayName: "AIROOM",
            body: SystemNote.summaryCarried.text()))
        persist()
    }

    /// The owner's message from the composer. Returns false (with a status line) when it
    /// was not accepted, so the composer keeps the draft.
    public func send(_ text: String, to roomID: UUID, target: MemberID?, answering: UUID?) -> Bool {
        guard storageAvailable, !services.activity.liveActive, let index = index(of: roomID) else { return false }
        // A chat accepts interjections at any time; a meeting round must finish first.
        guard !running || archive.rooms[index].lounge.style == .chat else {
            services.report(.rejected(.meetingInProgress)); return false
        }
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, question.count <= 8_000 else {
            services.report(.rejected(.invalidRoomMessage)); return false
        }
        do { try PrivacyGuard.validatePrompt(question) }
        catch { services.report(.failure(error)); return false }
        return dispatch(roomID: roomID, question: question, target: target, displayName: archiveText(.owner), answering: answering)
    }

    /// Posts a message and lets the members answer. Returns false (with a status line where
    /// there is a reason to show) when nothing was posted, so callers keep what they would send.
    @discardableResult
    public func dispatch(roomID: UUID, question: String, target: MemberID?, displayName: String,
                         answering: UUID? = nil, reportRejection: Bool = true) -> Bool {
        guard storageAvailable, !services.activity.liveActive, let roomIndex = index(of: roomID) else { return false }
        let members = presentMembers(in: roomIndex)
        guard !members.isEmpty else {
            if reportRejection { services.report(.rejected(.noEnabledMember)) }
            return false
        }
        do { try PrivacyGuard.validatePrompt(question) }
        catch {
            if reportRejection { services.report(.failure(error)) }
            return false
        }
        let entryID = UUID()
        archive.rooms[roomIndex].entries.append(RoomEntry(id: entryID, speaker: .user, displayName: displayName, body: question))
        archive.rooms[roomIndex].updatedAt = .now
        let mentions = target.map { [$0] } ?? LoungeEngine.mentions(in: question, members: members)
        LoungeEngine.humanSpoke(&archive.rooms[roomIndex].lounge, mentions: mentions,
                                present: members.map(\.agent), entryID: entryID, answering: answering)
        persist()
        // A running chat picks the new message up on its next turn.
        if !running { start(roomID) }
        return true
    }

    private func start(_ roomID: UUID) {
        running = true
        cancelQueue = false
        Task { await run(roomID) }
    }

    /// One member at a time until the chat winds down, the meeting round (and
    /// hand raising) ends, the human stops it, or a reply cannot be confirmed.
    private func run(_ roomID: UUID) async {
        defer { runID = nil; running = false; persist() }
        let settings = archive.settings
        while !cancelQueue, let index = index(of: roomID) {
            let members = presentMembers(in: index)
            let present = members.map(\.agent)
            let state = archive.rooms[index].lounge
            guard state.phase == .talking || state.phase == .closing else { break }
            if state.style == .chat && state.phase == .talking && state.calls >= LoungeEngine.chatBudget {
                archive.rooms[index].lounge.phase = .paused
                archive.rooms[index].lounge.reason = SystemNote.chatPaused.text()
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
            services.runner.reserve(runID)
            self.runID = runID
            // Everything up to here is what this member's CLI conversation will have seen.
            let seenThrough = archive.rooms[index].entries.last?.id
            archive.rooms[index].entries.append(RoomEntry(id: entryID, speaker: .assistant, agent: speaker,
                displayName: member.name, body: SystemNote.thinking.text(), delivery: .inProgress))
            placeholder = (roomID, entryID)
            persist()
            defer { placeholder = nil }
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
                let result = try await services.runner.runDetailed(id: runID, agent: speaker, prompt: turnPrompt, settings: turnSettings,
                    // A roundtable room works like the preparation: every tool, on a throwaway copy.
                    fallbackWorkspace: services.workspace,
                    access: readFolder.isEmpty ? .readOnly : archive.rooms[index].roundtableID != nil ? .scratch : .readFiles,
                    options: CLIRunOptions(session: SessionPlan(resumeID: resumeID, fallbackPrompt: turnFallback)), onUpdate: { _ in })
                let text = result.text
                guard let current = self.index(of: roomID) else { break }
                if let id = result.sessionID, let seenThrough {
                    archive.rooms[current].sessions[speaker.rawValue] = RoomSession(id: id, through: seenThrough, profile: fingerprint)
                }
                if cancelQueue {
                    archive.finishRoomReply(roomID: roomID, entryID: entryID, text: SystemNote.replyDiscarded.text(), delivery: .interrupted)
                    break
                }
                let reply = LoungeEngine.parseReply(text)
                let questionsBefore = archive.rooms[current].lounge.pendingQuestions.count
                let names = MemberPersona.names(in: archive), language = archive.settings.language
                let outcome = LoungeEngine.apply(reply, from: speaker, present: present,
                                                 state: &archive.rooms[current].lounge, entryID: entryID, names: names,
                                                 language: language)
                if archive.rooms[current].lounge.pendingQuestions.count > questionsBefore {
                    services.notify(.question(member: member.name), reply.body)
                }
                switch outcome {
                case .show(let body):
                    archive.finishRoomReply(roomID: roomID, entryID: entryID, text: body, delivery: .completed)
                case .reaction(let emoji):
                    archive.finishRoomReply(roomID: roomID, entryID: entryID, text: emoji, delivery: .completed)
                    if let entry = archive.rooms[current].entries.firstIndex(where: { $0.id == entryID }) {
                        archive.rooms[current].entries[entry].isReaction = true
                    }
                case .silent:
                    archive.rooms[current].entries.removeAll { $0.id == entryID }
                case .ended(let reason):
                    if reply.body.isEmpty { archive.rooms[current].entries.removeAll { $0.id == entryID } }
                    else { archive.finishRoomReply(roomID: roomID, entryID: entryID, text: reply.body, delivery: .completed) }
                    archive.rooms[current].entries.append(RoomEntry(speaker: .system, displayName: "AIROOM", body: reason))
                }
                persist()
            } catch {
                if let current = self.index(of: roomID) {
                    archive.rooms[current].sessions[speaker.rawValue] = nil // unconfirmed: start fresh next time
                }
                if cancelQueue { break } // Stop already settled the bubble.
                archive.finishRoomReply(roomID: roomID, entryID: entryID, text: SystemNote.replyUnconfirmed.text(error.localizedDescription),
                                        delivery: .failed)
                if let current = self.index(of: roomID) {
                    archive.rooms[current].lounge.phase = .paused
                    archive.rooms[current].lounge.reason = SystemNote.memberUnfinished.text(member.name)
                }
                break
            }
        }
        if !cancelQueue, let index = index(of: roomID),
           [.waitingUser, .awaitingHost, .paused].contains(archive.rooms[index].lounge.phase) {
            services.notify(.waitingForOwner, archive.rooms[index].lounge.reason ?? archive.rooms[index].title)
        }
        if cancelQueue, let index = index(of: roomID),
           [.talking, .closing, .raising].contains(archive.rooms[index].lounge.phase) {
            archive.rooms[index].lounge.phase = .paused
            archive.rooms[index].lounge.reason = SystemNote.discussionStopped.text()
        }
    }

    /// Meeting hand raising. Returns true when someone was chosen to add something.
    private func raiseHands(_ roomID: UUID) async -> Bool {
        guard let index = index(of: roomID) else { return false }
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
            if cancelQueue { return false }
            guard let current = self.index(of: roomID) else { return false }
            let runID = UUID()
            self.runID = runID
            let prompt = LoungeEngine.handPrompt(room: archive.rooms[current], member: member,
                                                 state: archive.rooms[current].lounge, language: settings.language)
            // A failed or unreadable bid counts as "no hand", never as a guess.
            let text = try? await services.runner.runDetailed(id: runID, agent: member.agent, prompt: prompt, settings: settings,
                                                              fallbackWorkspace: services.workspace, access: .readOnly,
                                                              options: CLIRunOptions(), onUpdate: { _ in }).text
            votes[member.agent.rawValue] = text.flatMap(LoungeEngine.parseHand) ?? HandVote(want: 0, why: FailureNote.noAnswer.text())
            archive.rooms[current].lounge.hands = votes
        }
        guard let current = self.index(of: roomID), !cancelQueue else { return false }
        var lounge = archive.rooms[current].lounge
        let raised = votes.contains { $0.value.want > 0 }
        if !raised {
            lounge.phase = .waitingUser
            lounge.reason = SystemNote.nothingToAdd.text()
        } else if lounge.hostPick {
            lounge.phase = .awaitingHost
            lounge.reason = SystemNote.handRaised.text()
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

    // MARK: Controls

    public func setStyle(_ style: LoungeStyle, in roomID: UUID) {
        guard state.canEdit, !running, let index = index(of: roomID), archive.rooms[index].lounge.style != style else { return }
        var lounge = LoungeState(style: style)
        lounge.handRaise = archive.rooms[index].lounge.handRaise
        lounge.hostPick = archive.rooms[index].lounge.hostPick
        lounge.questions = archive.rooms[index].lounge.questions
        archive.rooms[index].lounge = lounge
        archive.rooms[index].sessions = [:] // the rules changed: members start new CLI conversations
        persist()
    }

    public func setOption(handRaise: Bool? = nil, hostPick: Bool? = nil, in roomID: UUID) {
        guard state.canEdit, let index = index(of: roomID) else { return }
        if let handRaise { archive.rooms[index].lounge.handRaise = handRaise }
        if let hostPick { archive.rooms[index].lounge.hostPick = hostPick }
        persist()
    }

    /// Resume a paused chat or meeting without a new human message.
    public func resume(_ roomID: UUID) {
        guard state.storageAvailable, !running, let index = index(of: roomID) else { return }
        var lounge = archive.rooms[index].lounge
        guard lounge.phase == .paused else { return }
        lounge.phase = lounge.proposalFrom != nil ? .closing : .talking
        lounge.calls = 0
        lounge.reason = nil
        if lounge.style == .meeting && lounge.meetingPending.isEmpty { lounge.phase = .waitingUser }
        archive.rooms[index].lounge = lounge
        persist()
        if lounge.phase != .waitingUser { start(archive.rooms[index].id) }
    }

    /// Host picks who adds something after hands went up (nil = nobody).
    public func pickHand(_ agent: MemberID?, in roomID: UUID) {
        guard state.storageAvailable, !running, let index = index(of: roomID), archive.rooms[index].lounge.phase == .awaitingHost else { return }
        if let agent {
            archive.rooms[index].lounge.supplemented.append(agent)
            archive.rooms[index].lounge.meetingPending = [agent]
            archive.rooms[index].lounge.phase = .talking
            archive.rooms[index].lounge.reason = nil
            persist()
            start(archive.rooms[index].id)
        } else {
            archive.rooms[index].lounge.phase = .waitingUser
            archive.rooms[index].lounge.reason = nil
            persist()
        }
    }

    public func dismissQuestion(_ id: UUID, in roomID: UUID) {
        guard state.canEdit, let index = index(of: roomID),
              let question = archive.rooms[index].lounge.questions.firstIndex(where: { $0.id == id }) else { return }
        archive.rooms[index].lounge.questions[question].answered = true
        persist()
    }

    /// Ends the meeting: one member writes conclusions, disagreements and next steps.
    public func writeMinutes(by agent: MemberID, in roomID: UUID) {
        guard storageAvailable, !running, let index = index(of: roomID),
              let member = presentMembers(in: index).first(where: { $0.agent == agent }) else { return }
        let attendees = presentMembers(in: index)
        let prompt = LoungeEngine.minutesPrompt(room: archive.rooms[index], state: archive.rooms[index].lounge,
                                                attendees: attendees, ownerName: ownerName, language: archive.settings.language)
        archive.rooms[index].lounge.phase = .summarizing
        archive.rooms[index].lounge.reason = nil
        let entryID = UUID(), runID = UUID()
        let progress = ReplyProgress()
        archive.rooms[index].entries.append(RoomEntry(id: entryID, speaker: .assistant, agent: agent,
            displayName: member.name, body: SystemNote.preparingMinutes.text(), delivery: .inProgress, isMinutes: true))
        running = true
        cancelQueue = false
        self.runID = runID
        persist()
        let settings = archive.settings
        Task { [self] in
            defer { self.runID = nil; running = false; persist() }
            do {
                let text = try await services.runner.runDetailed(id: runID, agent: agent, prompt: prompt, settings: settings,
                                                                 fallbackWorkspace: services.workspace, access: .readOnly,
                                                                 options: CLIRunOptions()) { [weak self] output in
                    Task { @MainActor [weak self] in
                        self?.archive.updateRoomReply(roomID: roomID, entryID: entryID, text: output, progress: progress)
                    }
                }.text
                archive.finishRoomReply(roomID: roomID, entryID: entryID, text: text, delivery: .completed)
                if let current = self.index(of: roomID) {
                    archive.rooms[current].lounge.phase = .idle
                    archive.rooms[current].lounge.meetingStartEntryID = nil
                    archive.rooms[current].lounge.reason = SystemNote.meetingEnded.text()
                    // A roundtable's minutes become its conclusion, awaiting confirmation.
                    if let topicID = archive.rooms[current].roundtableID {
                        archive.finishRoundtableMinutes(topicID, text: text)
                    }
                }
                services.notify(.minutesReady, text)
            } catch {
                archive.finishRoomReply(roomID: roomID, entryID: entryID, text: SystemNote.replyUnconfirmed.text(error.localizedDescription),
                                        delivery: cancelQueue ? .interrupted : .failed)
                if let current = self.index(of: roomID) {
                    archive.rooms[current].lounge.phase = .waitingUser
                }
            }
        }
    }

    /// Compress context: a member summarises the topic; later prompts use the
    /// summary plus newer messages. The original messages are kept.
    public func compress(_ roomID: UUID) { summarize(roomID, carryInto: nil) }

    private func summarize(_ roomID: UUID, carryInto target: UUID?) {
        guard storageAvailable, !running, let index = index(of: roomID),
              let member = archive.members.first(where: { $0.enabled && archive.rooms[index].participants.contains($0.agent) })
                ?? archive.members.first(where: \.enabled),
              let last = archive.rooms[index].entries.last(where: { $0.delivery == .completed && $0.speaker != .system }) else { return }
        let prompt = LoungeEngine.summaryPrompt(room: archive.rooms[index], language: archive.settings.language)
        let runID = UUID()
        running = true
        cancelQueue = false
        self.runID = runID
        services.progress(target == nil ? .compressingContext : .summarizingPreviousTopic)
        let settings = archive.settings
        Task {
            defer { self.runID = nil; running = false; services.progress(nil); persist() }
            do {
                let summary = try await services.runner.runDetailed(id: runID, agent: member.agent, prompt: prompt, settings: settings,
                                                                    fallbackWorkspace: services.workspace, access: .readOnly,
                                                                    options: CLIRunOptions(), onUpdate: { _ in }).text
                guard !cancelQueue, let current = self.index(of: roomID) else { return }
                archive.rooms[current].summary = String(summary.prefix(5_000))
                archive.rooms[current].summaryThroughEntryID = last.id
                if let target { setCarriedSummary(target, summary) }
                else {
                    archive.rooms[current].entries.append(RoomEntry(speaker: .system, displayName: "AIROOM",
                        body: SystemNote.contextCompressed.text()))
                }
            } catch {
                services.report(.summaryFailed(error))
            }
        }
    }

    /// Empties the room but keeps its style and options. Returns false when it is busy or gone.
    @discardableResult
    public func clear(_ roomID: UUID) -> Bool {
        guard state.canEdit, !running, let index = index(of: roomID) else { return false }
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
        persist()
        return true
    }

    /// Stops the running turn and settles its bubble at once.
    public func stop() {
        cancelQueue = true
        if let id = runID { _ = services.runner.cancel(id: id) }
        // Don't leave a bubble spinning while the CLI winds down.
        if let pending = placeholder {
            archive.finishRoomReply(roomID: pending.room, entryID: pending.entry, text: SystemNote.replyStopped.text(), delivery: .interrupted)
            placeholder = nil
            persist()
        }
    }

    /// Lets the next request run after a stop (an image request starts its own work).
    public func clearStop() { cancelQueue = false }

    /// Returns false when the room is busy or gone.
    @discardableResult
    public func setParticipant(_ agent: MemberID, included: Bool, in roomID: UUID) -> Bool {
        guard state.canEdit, !running, let index = index(of: roomID) else { return false }
        archive.rooms[index].participants.removeAll(where: { $0 == agent })
        if included { archive.rooms[index].participants.append(agent) }
        persist()
        return true
    }

    // MARK: Daily opening and member chat

    /// The window was opened (or the app brought forward): the first time each day, one member greets.
    public func windowOpened(now: Date) {
        guard storageAvailable else { return }
        // Showing a quit warning can activate the app. A same-day activation has
        // nothing to save and must not replace the notice behind that warning.
        let previousDay = archive.dailyOpening.lastDay
        let due = archive.dailyOpening.opened(now: now)
        guard archive.dailyOpening.lastDay != previousDay else { return }
        persist()
        guard due, !services.activity.liveActive, !running else { return }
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
        resumeIfAsked(roomID)
    }

    /// Two lines of small talk between two members, using their routines and relations.
    public func runMemberChat(roomID: UUID) async {
        guard state.storageAvailable, !running, let roomIndex = index(of: roomID) else { return }
        let pair = presentMembers(in: roomIndex).shuffled().prefix(2)
        guard pair.count == 2, let first = pair.first, let second = pair.last else { return }
        let opener = MemberLife.chatPrompt(member: first, other: second, team: archive.members, ownerName: ownerName)
        if let line = await postLifeLine(roomID: roomID, member: first, prompt: opener), !cancelQueue {
            let answer = MemberLife.chatPrompt(member: second, other: first, team: archive.members, ownerName: ownerName, reply: line)
            _ = await postLifeLine(roomID: roomID, member: second, prompt: answer)
        }
        resumeIfAsked(roomID)
    }

    /// One stateless line in the room. Returns the text, or nil when it failed or was stopped
    /// (a failed line is removed; nothing is retried).
    private func postLifeLine(roomID: UUID, member: MemberCard, prompt: String) async -> String? {
        guard !running, let index = index(of: roomID) else { return nil }
        let runID = UUID(), entryID = UUID()
        running = true
        cancelQueue = false
        self.runID = runID
        archive.rooms[index].entries.append(RoomEntry(id: entryID, speaker: .assistant, agent: member.agent,
            displayName: member.name, body: SystemNote.thinking.text(), delivery: .inProgress))
        placeholder = (roomID, entryID)
        persist()
        defer { self.runID = nil; running = false; placeholder = nil; persist() }
        do {
            let text = try await services.runner.runDetailed(id: runID, agent: member.agent, prompt: String(prompt.prefix(30_000)),
                                                             settings: archive.settings, fallbackWorkspace: services.workspace,
                                                             access: .readOnly, options: CLIRunOptions(), onUpdate: { _ in })
                .text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cancelQueue, !text.isEmpty else {
                if !cancelQueue { archive.rooms.indices.forEach { archive.rooms[$0].entries.removeAll { $0.id == entryID } } }
                return nil
            }
            archive.finishRoomReply(roomID: roomID, entryID: entryID, text: String(text.prefix(2_000)), delivery: .completed)
            // This member's continued conversation never sees its own lines; let it start afresh with the full room.
            if let current = self.index(of: roomID) {
                archive.rooms[current].sessions[member.agent.rawValue] = nil
            }
            return text
        } catch {
            if !cancelQueue { archive.rooms.indices.forEach { archive.rooms[$0].entries.removeAll { $0.id == entryID } } }
            services.report(.memberChatFailed(member: member.name, cause: error))
            return nil
        }
    }

    /// The owner spoke while a daily line was running: answer now.
    private func resumeIfAsked(_ roomID: UUID) {
        guard !cancelQueue, !running, let index = index(of: roomID),
              archive.rooms[index].lounge.phase == .talking else { return }
        start(roomID)
    }
}
