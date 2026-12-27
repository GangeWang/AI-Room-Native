import Foundation

/// Runs the lounge and meeting rooms: turn taking and hand raising. Minutes and summaries are
/// `LoungeRecordKeeper`'s, the members' daily lines `LoungeDailyLife`'s; all share one
/// `LoungeRoomContext`, so only one thing runs at a time. Every operation names its room;
/// which room the owner is looking at is the app's business.
@MainActor
public final class LoungeRoomEngine: SavedStateBacked {
    let state: any SavedStateHolding
    private let context: LoungeRoomContext
    private let records: LoungeRecordKeeper
    private let daily: LoungeDailyLife

    public init(state: any SavedStateHolding, services: LoungeRoomServices) {
        self.state = state
        context = LoungeRoomContext(state: state, services: services)
        records = LoungeRecordKeeper(context: context)
        daily = LoungeDailyLife(context: context)
    }

    // MARK: Rooms

    /// A new lounge topic after `previous` (the room the owner was in). Unless `carryOver`
    /// is off, the previous topic's summary comes along so members need not start from scratch.
    /// Returns the new room's id, or nil when a room is busy or nothing can be saved.
    public func createRoom(after previous: UUID?, carryOver: Bool) -> UUID? {
        guard state.storageAvailable, !context.running else { return nil }
        let previous = previous.flatMap(context.index(of:)).map { archive.rooms[$0] }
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
            records.setCarriedSummary(room.id, previous.summary)
        } else {
            records.summarize(previous.id, carryInto: room.id)
        }
        return room.id
    }

    /// The owner's message from the composer. Returns false (with a status line) when it
    /// was not accepted, so the composer keeps the draft.
    public func send(_ text: String, to roomID: UUID, target: MemberID?, answering: UUID?) -> Bool {
        guard state.storageAvailable, !context.services.activity.liveActive, let index = context.index(of: roomID) else { return false }
        // A chat accepts interjections at any time; a meeting round must finish first.
        guard !context.running || archive.rooms[index].lounge.style == .chat else {
            context.services.report(.rejected(.meetingInProgress)); return false
        }
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, question.count <= 8_000 else {
            context.services.report(.rejected(.invalidRoomMessage)); return false
        }
        do { try PrivacyGuard.validatePrompt(question) }
        catch { context.services.report(.failure(error)); return false }
        return dispatch(roomID: roomID, question: question, target: target, displayName: archiveText(.owner),
                        answering: answering, requireSave: context.services.confirmManualSends)
    }

    /// Posts a message and lets the members answer. Returns false (with a status line where
    /// there is a reason to show) when nothing was posted, so callers keep what they would send.
    @discardableResult
    public func dispatch(roomID: UUID, question: String, target: MemberID?, displayName: String,
                         answering: UUID? = nil, reportRejection: Bool = true, requireSave: Bool = false) -> Bool {
        guard state.storageAvailable, !context.services.activity.liveActive, let roomIndex = context.index(of: roomID) else { return false }
        let members = context.presentMembers(in: roomIndex)
        guard !members.isEmpty else {
            if reportRejection { context.services.report(.rejected(.noEnabledMember)) }
            return false
        }
        do { try PrivacyGuard.validatePrompt(question) }
        catch {
            if reportRejection { context.services.report(.failure(error)) }
            return false
        }
        let previous = requireSave ? archive.rooms[roomIndex] : nil
        let entryID = UUID()
        archive.rooms[roomIndex].entries.append(RoomEntry(id: entryID, speaker: .user, displayName: displayName, body: question))
        archive.rooms[roomIndex].updatedAt = .now
        let mentions = target.map { [$0] } ?? LoungeEngine.mentions(in: question, members: members)
        LoungeEngine.humanSpoke(&archive.rooms[roomIndex].lounge, mentions: mentions,
                                present: members.map(\.agent), entryID: entryID, answering: answering)
        if let previous {
            guard state.persistConfirmed() else {
                archive.rooms[roomIndex] = previous
                return false
            }
        } else { persist() }
        // A running chat picks the new message up on its next turn.
        if !context.running { start(roomID) }
        return true
    }

    private func start(_ roomID: UUID) {
        context.running = true
        context.stopped = false
        Task { await run(roomID) }
    }

    /// One member at a time until the chat winds down, the meeting round (and
    /// hand raising) ends, the human stops it, or a reply cannot be confirmed.
    private func run(_ roomID: UUID) async {
        defer { context.runID = nil; context.running = false; persist() }
        let settings = archive.settings
        while !context.stopped, let index = context.index(of: roomID) {
            let members = context.presentMembers(in: index)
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
            context.services.runner.reserve(runID)
            context.runID = runID
            // Everything up to here is what this member's CLI conversation will have seen.
            let seenThrough = archive.rooms[index].entries.last?.id
            archive.rooms[index].entries.append(RoomEntry(id: entryID, speaker: .assistant, agent: speaker,
                displayName: member.name, body: SystemNote.thinking.text(), delivery: .inProgress))
            context.placeholder = (roomID, entryID)
            persist()
            defer { context.placeholder = nil }
            let prompt = LoungeEngine.turnPrompt(room: archive.rooms[index], member: member, present: members,
                                                 state: state, ownerName: context.ownerName, language: settings.language)
            let session = archive.rooms[index].sessions[speaker.rawValue]
            let resumeID = session.flatMap { s in archive.rooms[index].entries.contains(where: { $0.id == s.through }) ? s.id : nil }
            let profile = member.profile(team: members, ownerName: context.ownerName)
            let fingerprint = MemberLife.fingerprint(persona: member.persona, profile: profile)
            let sentPrompt = resumeID.map { _ in
                let delta = LoungeEngine.turnDelta(room: archive.rooms[index], member: member, state: state,
                                                   since: session!.through, ownerName: context.ownerName, language: settings.language)
                return MemberLife.needsRefresh(seen: session?.profile, persona: member.persona, profile: profile)
                    ? MemberLife.refreshNote(persona: member.persona, profile: profile, ownerName: context.ownerName) + "\n\n" + delta : delta
            } ?? prompt
            // A project room may read a filtered copy of the project folder.
            var turnSettings = settings
            let readFolder = archive.rooms[index].readFolder
            if !readFolder.isEmpty { turnSettings.workspacePath = readFolder }
            let turnPrompt = readFolder.isEmpty ? sentPrompt : await WorkspaceStaging.promptWithWithheldFiles(sentPrompt, folder: readFolder)
            let turnFallback = readFolder.isEmpty ? prompt : await WorkspaceStaging.promptWithWithheldFiles(prompt, folder: readFolder)
            do {
                let result = try await context.services.runner.runDetailed(id: runID, agent: speaker, prompt: turnPrompt, settings: turnSettings,
                    // A roundtable room works like the preparation: every tool, on a throwaway copy.
                    fallbackWorkspace: context.services.workspace,
                    access: readFolder.isEmpty ? .readOnly : archive.rooms[index].roundtableID != nil ? .scratch : .readFiles,
                    options: CLIRunOptions(session: SessionPlan(resumeID: resumeID, fallbackPrompt: turnFallback)), onUpdate: { _ in })
                let text = result.text
                guard let current = context.index(of: roomID) else { break }
                if let id = result.sessionID, let seenThrough {
                    archive.rooms[current].sessions[speaker.rawValue] = RoomSession(id: id, through: seenThrough, profile: fingerprint)
                }
                if context.stopped {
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
                    context.services.notify(.question(member: member.name), reply.body)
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
                if let current = context.index(of: roomID) {
                    archive.rooms[current].sessions[speaker.rawValue] = nil // unconfirmed: start fresh next time
                }
                if context.stopped { break } // Stop already settled the bubble.
                archive.finishRoomReply(roomID: roomID, entryID: entryID, text: SystemNote.replyUnconfirmed.text(error.localizedDescription),
                                        delivery: .failed)
                if let current = context.index(of: roomID) {
                    archive.rooms[current].lounge.phase = .paused
                    archive.rooms[current].lounge.reason = SystemNote.memberUnfinished.text(member.name)
                }
                break
            }
        }
        if !context.stopped, let index = context.index(of: roomID),
           [.waitingUser, .awaitingHost, .paused].contains(archive.rooms[index].lounge.phase) {
            context.services.notify(.waitingForOwner, archive.rooms[index].lounge.reason ?? archive.rooms[index].title)
        }
        if context.stopped, let index = context.index(of: roomID),
           [.talking, .closing, .raising].contains(archive.rooms[index].lounge.phase) {
            archive.rooms[index].lounge.phase = .paused
            archive.rooms[index].lounge.reason = SystemNote.discussionStopped.text()
        }
    }

    /// Meeting hand raising. Returns true when someone was chosen to add something.
    private func raiseHands(_ roomID: UUID) async -> Bool {
        guard let index = context.index(of: roomID) else { return false }
        let state = archive.rooms[index].lounge
        let members = context.presentMembers(in: index)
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
            if context.stopped { return false }
            guard let current = context.index(of: roomID) else { return false }
            let runID = UUID()
            context.runID = runID
            let prompt = LoungeEngine.handPrompt(room: archive.rooms[current], member: member,
                                                 state: archive.rooms[current].lounge, language: settings.language)
            // A failed or unreadable bid counts as "no hand", never as a guess.
            let text = try? await context.services.runner.runDetailed(id: runID, agent: member.agent, prompt: prompt, settings: settings,
                                                                      fallbackWorkspace: context.services.workspace, access: .readOnly,
                                                                      options: CLIRunOptions(), onUpdate: { _ in }).text
            votes[member.agent.rawValue] = text.flatMap(LoungeEngine.parseHand) ?? HandVote(want: 0, why: FailureNote.noAnswer.text())
            archive.rooms[current].lounge.hands = votes
        }
        guard let current = context.index(of: roomID), !context.stopped else { return false }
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
        guard state.canEdit, !context.running, let index = context.index(of: roomID), archive.rooms[index].lounge.style != style else { return }
        var lounge = LoungeState(style: style)
        lounge.handRaise = archive.rooms[index].lounge.handRaise
        lounge.hostPick = archive.rooms[index].lounge.hostPick
        lounge.questions = archive.rooms[index].lounge.questions
        archive.rooms[index].lounge = lounge
        archive.rooms[index].sessions = [:] // the rules changed: members start new CLI conversations
        persist()
    }

    public func setOption(handRaise: Bool? = nil, hostPick: Bool? = nil, in roomID: UUID) {
        guard state.canEdit, let index = context.index(of: roomID) else { return }
        if let handRaise { archive.rooms[index].lounge.handRaise = handRaise }
        if let hostPick { archive.rooms[index].lounge.hostPick = hostPick }
        persist()
    }

    /// Resume a paused chat or meeting without a new human message.
    public func resume(_ roomID: UUID) {
        guard state.storageAvailable, !context.running, let index = context.index(of: roomID) else { return }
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
        guard state.storageAvailable, !context.running, let index = context.index(of: roomID), archive.rooms[index].lounge.phase == .awaitingHost else { return }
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
        guard state.canEdit, let index = context.index(of: roomID),
              let question = archive.rooms[index].lounge.questions.firstIndex(where: { $0.id == id }) else { return }
        archive.rooms[index].lounge.questions[question].answered = true
        persist()
    }

    /// Ends the meeting: one member writes conclusions, disagreements and next steps.
    public func writeMinutes(by agent: MemberID, in roomID: UUID) { records.writeMinutes(by: agent, in: roomID) }

    /// Compress context: a member summarises the topic; later prompts use the
    /// summary plus newer messages. The original messages are kept.
    public func compress(_ roomID: UUID) { records.summarize(roomID, carryInto: nil) }

    /// Empties the room but keeps its style and options. Returns false when it is busy or gone.
    @discardableResult
    public func clear(_ roomID: UUID) -> Bool {
        guard state.canEdit, !context.running, let index = context.index(of: roomID) else { return false }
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
    public func stop() { context.stop() }

    /// Lets the next request run after a stop (an image request starts its own work).
    public func clearStop() { context.stopped = false }

    /// Returns false when the room is busy or gone.
    @discardableResult
    public func setParticipant(_ agent: MemberID, included: Bool, in roomID: UUID) -> Bool {
        guard state.canEdit, !context.running, let index = context.index(of: roomID) else { return false }
        archive.rooms[index].participants.removeAll(where: { $0 == agent })
        if included { archive.rooms[index].participants.append(agent) }
        persist()
        return true
    }

    // MARK: Daily opening and member chat

    /// The window was opened (or the app brought forward): the first time each day, one member greets.
    public func windowOpened(now: Date) {
        guard daily.windowOpened(now: now) else { return }
        Task { if let roomID = await daily.greet(now: now) { resumeIfAsked(roomID) } }
    }

    /// Two lines of small talk between two members, using their routines and relations.
    public func runMemberChat(roomID: UUID) async {
        if await daily.chat(in: roomID) { resumeIfAsked(roomID) }
    }

    /// The owner spoke while a daily line was running: answer now.
    private func resumeIfAsked(_ roomID: UUID) {
        guard !context.stopped, !context.running, let index = context.index(of: roomID),
              archive.rooms[index].lounge.phase == .talking else { return }
        start(roomID)
    }
}
