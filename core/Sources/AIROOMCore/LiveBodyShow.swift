import Foundation

/// A body-driven live show: every member's own agent stays in the show from start to end,
/// speaks and moves through its body tools, and hears everything said. AI Room only passes
/// the floor around and relays what was said.
@MainActor
final class LiveBodyShow: SavedStateBacked {
    /// What the show itself decides: whether it was stopped, who speaks next, and what a
    /// spoken line or a finished turn changes on screen.
    struct Cues {
        var stopped: @MainActor () -> Bool
        var nextSpeaker: @MainActor (_ hosts: [MemberID], _ started: Date, _ config: LiveShowSettings, _ last: MemberID?) -> MemberID?
        /// A line was spoken: subtitle and caption.
        var spoke: @MainActor (_ member: MemberID, _ line: String) -> Void
        /// The floor holder's turn ended.
        var turnEnded: @MainActor (MemberID) -> Void
    }

    let state: any SavedStateHolding
    private let services: LiveShowServices
    private let cues: Cues

    /// Called before `notes` changes, so the app can redraw.
    var onChange: (() -> Void)?
    /// Per member: the latest note from its body or agent session (stage panel).
    private(set) var notes: [MemberID: LiveBodyNote] = [:] { willSet { onChange?() } }

    /// Each member's show-long agent session and the hub that tells their bodies who holds the floor.
    private var sessions: [MemberID: any LiveAgentSession] = [:]
    // A confirmed show owns its callbacks and can interrupt a session even
    // before start() has returned and added it to the broadcast recipients.
    private var showID: UUID?
    private var openingSession: (any LiveAgentSession)?
    /// The program each session was made with. It stays the same for the show, whatever the member page says later.
    private var programs: [MemberID: Executor] = [:]
    /// What a host has not heard yet because its account was used up: every message is a request to its agent.
    private var unheard: [MemberID: [String]] = [:]
    private var hub: (any LiveBodyLink)?
    /// The room entry collecting the current floor holder's spoken lines.
    private var bodyEntry: (member: MemberID, entryID: UUID)?
    private var silence = LiveSilence()

    init(state: any SavedStateHolding, services: LiveShowServices, cues: Cues) {
        self.state = state
        self.services = services
        self.cues = cues
    }

    private var stage: any LiveStagePerforming { services.stage() }

    /// Runs the show until it is stopped or a turn fails. The caller closes the show afterwards.
    func run(roomID: UUID, started: Date, config: LiveShowSettings, body: URL,
             confirmedHosts: Set<MemberID>? = nil, requiresSavedOutput: Bool = false) async {
        let settings = archive.settings
        let english = settings.language == .english
        guard let firstIndex = archive.rooms.firstIndex(where: { $0.id == roomID }) else { return }
        var members: [MemberID] = []
        for agent in archive.rooms[firstIndex].participants
            where confirmedHosts?.contains(agent) != false &&
                archive.members.contains(where: { $0.agent == agent && $0.enabled }) && !members.contains(agent) {
            members.append(agent)
        }
        var configs: [MemberID: LiveBodyConfig] = [:]
        for agent in members {
            let character = archive.liveStage.character(agent)
            let avatar = archive.liveStage.vtsEnabled && character.drivesAvatar
            #if os(Windows)
            let token = avatar ? character.vtsToken : ""
            #else
            let token = character.vtsToken
            #endif
            configs[agent] = LiveBodyConfig(
                member: agent.rawValue, displayName: memberName(agent), port: avatar ? character.vtsPort : 0,
                token: token, plugin: VTSProtocol.pluginName(for: agent),
                mouthParameter: character.mouthParameter, voiceIdentifier: character.voiceIdentifier,
                speechRate: character.speechRate, pitch: character.pitch, english: english,
                arms: LivePoseAnimator.ArmInputs(member: agent).all)
            #if os(Windows)
            configs[agent]?.speechEnabled = archive.liveStage.speechEnabled
            #endif
        }
        let cwd = services.temporaryFolder.appendingPathComponent("airoom-live-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cwd) }
        let hub: any LiveBodyLink
        do {
            try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
            hub = try services.makeHub(configs)
        } catch {
            services.report(.bodyUnavailable(error))
            return
        }
        let showID = confirmedHosts.map { _ in UUID() }
        self.showID = showID
        self.hub = hub
        notes = [:]
        silence = LiveSilence()
        hub.onSpeech = { [weak self] member, text, done in
            guard let self, self.showID == showID else { return }
            self.spoke(roomID: roomID, member: member, text: text, done: done)
        }
        #if os(Windows)
        let allowed: (MemberID, LiveBodyConfig) -> Bool = { [weak self, weak hub] member, config in
            guard let self, let hub, self.hub === hub, !self.cues.stopped(), self.state.storageAvailable,
                  config.port > 0, self.archive.liveStage.vtsEnabled,
                  self.archive.members.contains(where: { $0.agent == member && $0.enabled }) else { return false }
            let character = self.archive.liveStage.character(member)
            return character.drivesAvatar && character.vtsPort == config.port && character.vtsToken == config.token
        }
        (hub as? any LiveAvatarChecking)?.allowsAvatar = allowed
        hub.onToken = { [weak self] member, token in
            guard let self, !token.isEmpty, token.count <= 512,
                  let config = configs[member], allowed(member, config) else { return }
            if requiresSavedOutput {
                let previous = archive.liveStage.characters
                archive.liveStage.updateCharacter(member) { $0.vtsToken = token }
                // A failed renewal must not be included in a later, unrelated save.
                guard state.persistConfirmed() else {
                    archive.liveStage.characters = previous
                    return
                }
            } else {
                saveToken(member, token)
            }
            configs[member]?.token = token
        }
        #else
        hub.onToken = { [weak self] member, token in self?.saveToken(member, token) }
        #endif
        hub.onStatus = { [weak self] member, text in
            guard let self, self.showID == showID else { return }
            self.notes[member] = .received(text)
        }
        for agent in members { stage.handOver(agent) }
        var lineup: [(agent: MemberID, session: any LiveAgentSession)] = []
        defer {
            self.showID = nil
            hub.stop()
            for host in lineup { host.session.stop() }
            sessions = [:]
            programs = [:]
            unheard = [:]
            self.hub = nil
            bodyEntry = nil
            for agent in members { stage.takeBack(agent) }
        }

        // A session keeps the program and model it was made with. Make them all before waiting for the first
        // to start: the member page stays usable, and a host switched meanwhile would end the show.
        for agent in members {
            programs[agent] = services.executor(agent)
            do { lineup.append((agent, try services.makeSession(agent, body, hub, cwd, settings))) } catch {
                services.report(.agentFailed(name: memberName(agent), cause: error))
                return
            }
        }
        for (agent, session) in lineup {
            do {
                let name = memberName(agent)
                session.onExit = { [weak self] reason in
                    Task { @MainActor in
                        guard let self, self.showID == showID else { return }
                        self.notes[agent] = .agentExited(name: name, reason: reason)
                    }
                }
                session.onNote = { [weak self] text in
                    Task { @MainActor in
                        guard let self, self.showID == showID else { return }
                        self.silence.noted(text, by: agent)
                        self.notes[agent] = .received(text)
                    }
                }
                if showID != nil { openingSession = session }
                defer { openingSession = nil }
                try await session.start()
                guard !cues.stopped(), !Task.isCancelled else { return }
                sessions[agent] = session
            } catch is CancellationError {
                return
            } catch {
                services.report(.agentFailed(name: memberName(agent), cause: error))
                return
            }
        }
        // Everyone gets the show so far and meets their body before the first line.
        let transcript = RoomPromptBuilder.snapshot(room: archive.rooms[firstIndex], maxCharacters: 18_000,
                                                    language: settings.language).transcript
        for agent in members {
            tell(agent, LiveBodyPrompt.brief(
                name: memberName(agent), topic: config.topic,
                others: members.filter { $0 != agent }.map(memberName), transcript: transcript,
                summary: archive.liveShow.summary, english: english))
        }

        let turnTimeoutSeconds = 240
        var last: MemberID?
        showLoop: while !cues.stopped() && !Task.isCancelled {
            guard let speaker = cues.nextSpeaker(hosts(in: roomID), started, config, last),
                  let session = sessions[speaker] else { break }
            if quotaExhausted(speaker) {
                services.report(.quotaExhausted(speaker))
                break
            }
            catchUp(speaker)
            bodyEntry = nil
            hub.setFloor(speaker)
            let outcome = await session.sendAndAwaitTurn(
                LiveBodyPrompt.yourTurn(english: english), timeout: TimeInterval(turnTimeoutSeconds))
            hub.setFloor(nil)
            if cues.stopped() || Task.isCancelled { break }
            var failure: String?
            switch outcome {
            case .completed: break
            case .failed(let reason):
                // The next host may still be fine, except that a used-up account ends the show as it does above.
                failure = reason
                notes[speaker] = .turnFailed(reason: reason)
                if QuotaSignal.isQuotaFailure(reason) {
                    services.report(.quotaExhausted(speaker))
                    break showLoop
                }
            case .notSent, .completionUnconfirmed:
                // A program that quit did not take too long, and the owner has to look somewhere else.
                if let reason = session.exitReason {
                    services.report(.agentExited(name: memberName(speaker), reason: reason))
                } else {
                    services.report(.turnTimedOut(name: memberName(speaker), seconds: turnTimeoutSeconds))
                }
                break showLoop
            }
            let spoke = bodyEntry != nil
            let cause = silence.turnEnded(by: speaker, spoke: spoke, failure: failure)
            if failure == nil, !spoke { notes[speaker] = cause.map(LiveBodyNote.received) ?? .silentTurn }
            bodyEntry = nil
            last = speaker
            cues.turnEnded(speaker)
            persist()
            if let cause, silence.nobodyCanSpeak(among: Set(hosts(in: roomID))) {
                services.report(.nobodyCanSpeak(name: memberName(speaker), reason: cause))
                break
            }
            if config.turnDelaySeconds > 0 {
                do { try await Task.sleep(nanoseconds: UInt64(config.turnDelaySeconds) * 1_000_000_000) }
                catch { break }
            }
        }
    }

    /// Who can take a turn now: still in the room and switched on, and in the show since it opened.
    /// A member switched on later has no body yet.
    private func hosts(in roomID: UUID) -> [MemberID] {
        archive.enabledParticipants(of: roomID).filter { sessions[$0] != nil }
    }

    /// The latest reading of the account `member`'s session really uses.
    private func quotaExhausted(_ member: MemberID) -> Bool {
        guard let program = programs[member], let exhausted = services.programQuotaExhausted else {
            return services.quotaExhausted(member)
        }
        return exhausted(program)
    }

    /// Stops the hub and every agent session; `run` cleans up when its turn returns.
    func stop() {
        let confirmed = showID != nil
        showID = nil
        hub?.stop()
        openingSession?.stop()
        for session in sessions.values { session.stop() }
        if confirmed {
            sessions.removeAll()
            unheard.removeAll()
        }
    }

    /// Tells every agent in the show what just happened in the room.
    func broadcast(_ text: String, except: MemberID? = nil) {
        for agent in sessions.keys where agent != except { tell(agent, text) }
    }

    /// Sends `text` to a host's agent, or keeps it until its account has room again.
    private func tell(_ member: MemberID, _ text: String) {
        unheard[member, default: []].append(text)
        if !quotaExhausted(member) { catchUp(member) }
    }

    private func catchUp(_ member: MemberID) {
        for text in unheard.removeValue(forKey: member) ?? [] { sessions[member]?.send(text) }
    }

    /// A body connected to VTube Studio and was given a token to keep.
    private func saveToken(_ agent: MemberID, _ token: String) {
        archive.liveStage.updateCharacter(agent) { $0.vtsToken = token }
        persist()
    }

    /// A body started (or finished) a line. Only the floor holder's lines count.
    private func spoke(roomID: UUID, member: MemberID, text: String, done: Bool) {
        guard !done, hub?.floor == member,
              let index = archive.rooms.firstIndex(where: { $0.id == roomID }) else { return }
        let line = String(text.prefix(LiveBodyTools.maxLine))
        if let current = bodyEntry, current.member == member,
           let entry = archive.rooms[index].entries.firstIndex(where: { $0.id == current.entryID }) {
            archive.rooms[index].entries[entry].body += "\n" + line
        } else {
            let entry = RoomEntry(speaker: .assistant, agent: member, displayName: memberName(member),
                                  body: line, delivery: .completed)
            archive.rooms[index].entries.append(entry)
            bodyEntry = (member, entry.id)
        }
        archive.rooms[index].updatedAt = .now
        cues.spoke(member, line)
        persist()
        let heard = LiveBodyPrompt.heard(memberName(member), line, english: archive.settings.language == .english)
        broadcast(heard, except: member)
    }
}
