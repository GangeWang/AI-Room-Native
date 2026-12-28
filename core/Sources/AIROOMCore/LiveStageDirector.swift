import Foundation

/// The voice and avatar stage the show plays lines on.
@MainActor
public protocol LiveStagePerforming: AnyObject {
    func drivesRig(_ agent: MemberID) -> Bool
    func handOver(_ agent: MemberID)
    func takeBack(_ agent: MemberID)
    func stop()
    /// Returns once the line has been spoken.
    func perform(_ events: [LiveEvent], stage: LiveStageSettings, language: InterfaceLanguage) async
    func resetAvatars() async
}

/// Plays LiveEvents one at a time: emotion hotkey → TTS with lip sync → next.
/// Each co-host drives its own VTube Studio instance (own port, own model).
/// The live loop awaits `perform`, so two co-hosts never talk over each other.
@MainActor
public final class LiveStageDirector: LiveStagePerforming {
    public enum Connection: Equatable, Sendable {
        case off, connecting, connected(model: String), reconnecting(attempt: Int), failed(LiveStageIssue)
    }

    /// Called before any of the state below changes.
    public var onChange: (() -> Void)?
    public private(set) var connections: [MemberID: Connection] = [:] { willSet { onChange?() } }
    public private(set) var hotkeys: [MemberID: [VTSHotkey]] = [:] { willSet { onChange?() } }
    public private(set) var models: [MemberID: [VTSModel]] = [:] { willSet { onChange?() } }
    public private(set) var speaking: MemberID? { willSet { onChange?() } }
    public private(set) var subtitle = "" { willSet { onChange?() } }
    public private(set) var lastWarning: LiveStageIssue? { willSet { onChange?() } }
    /// Set while "Open VTube Studio" is starting instances.
    public private(set) var launchStatus: LiveStageLaunch? { willSet { onChange?() } }
    public private(set) var rigStatus: [MemberID: LiveRigSample] = [:] { willSet { onChange?() } }
    private var rigTrace: [MemberID: LiveRigSample.Trace] = [:]

    /// What a member's link was opened with, kept so a dropped link can be
    /// reopened. Removed when the user disconnects.
    private struct Link {
        let id = UUID()
        var port: Int
        var token: String
        var modelID: String
        var aiRig: Bool
        var mouthParameter: String
        var onNewToken: (String) -> Void
    }

    private let makeClient: () -> VTubeStudioClient
    private var clients: [MemberID: VTubeStudioClient] = [:]
    private var links: [MemberID: Link] = [:]
    private var retries: [MemberID: Task<Void, Never>] = [:]
    private let speech: any SpeechPlaying
    /// Expression hotkey currently switched on per model (VTS expressions toggle).
    private var activeExpression: [MemberID: String] = [:]
    private var stopped = false
    private var rehearsalID: UUID?
    /// Agents whose rig the stage drives: keyframes from their lines plus idle
    /// motion, sent as VTS tracking inputs at 30 Hz while connected.
    private var animators: [MemberID: LivePoseAnimator] = [:]
    private var lastEmotion: [MemberID: LiveEmotion] = [:]
    private var rigTasks: [MemberID: Task<Void, Never>] = [:]
    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private let launcher: VTubeStudioLauncher

    public init(speech: any SpeechPlaying, launcher: VTubeStudioLauncher,
                makeClient: @escaping () -> VTubeStudioClient) {
        self.speech = speech
        self.launcher = launcher
        self.makeClient = makeClient
    }

    /// Waits before each automatic reconnect: quickly at first, then every
    /// 10 s for about five minutes.
    public static let reconnectDelays: [TimeInterval] = [1, 2, 5] + Array(repeating: 10, count: 27)

    public func connection(_ agent: MemberID) -> Connection { connections[agent] ?? .off }
    public func hotkeys(_ agent: MemberID) -> [VTSHotkey] { hotkeys[agent] ?? [] }
    public func models(_ agent: MemberID) -> [VTSModel] { models[agent] ?? [] }
    public func isConnected(_ agent: MemberID) -> Bool {
        if case .connected = connection(agent) { return true } else { return false }
    }
    public func isBusy(_ agent: MemberID) -> Bool {
        if changingModel[agent] != nil { return true }
        switch connection(agent) {
        case .connecting, .reconnecting: return true
        default: return false
        }
    }

    package var tracksSetup = false
    private var changingModel: [MemberID: UUID] = [:] { didSet { onChange?() } }
    package private(set) var isRehearsing = false { didSet { onChange?() } }

    /// A host that replaces its archive must not reuse connections, models
    /// or actions that belonged to the previous set of members.
    package func leaveStudio() {
        stop()
        for id in Array(links.keys) { disconnect(id) }
        clients.removeAll()
        connections.removeAll()
        hotkeys.removeAll()
        models.removeAll()
        rigStatus.removeAll()
        rigTrace.removeAll()
        animators.removeAll()
        lastEmotion.removeAll()
        activeExpression.removeAll()
        lastWarning = nil
        subtitle = ""
    }

    // MARK: VTube Studio

    public func connect(_ agent: MemberID, port: Int, token: String, modelID: String, aiRig: Bool,
                        mouthParameter: String, onNewToken: @escaping (String) -> Void) {
        retries.removeValue(forKey: agent)?.cancel()
        links[agent] = Link(port: port, token: token, modelID: modelID, aiRig: aiRig,
                            mouthParameter: mouthParameter, onNewToken: onNewToken)
        let attempt = links[agent]?.id
        connections[agent] = .connecting
        Task {
            guard links[agent]?.id == attempt else { return }
            do { try await open(agent, mayAsk: true) }
            catch { if links[agent]?.id == attempt { connections[agent] = .failed(LiveStageIssue(error)) } }
        }
    }

    public func disconnect(_ agent: MemberID) {
        links[agent] = nil
        stopRig(agent)
        retries.removeValue(forKey: agent)?.cancel()
        activeExpression[agent] = nil
        hotkeys[agent] = nil
        connections[agent] = .off
        if tracksSetup {
            changingModel[agent] = nil
            models[agent] = nil
            rigStatus[agent] = nil
            if let client = clients.removeValue(forKey: agent) { Task { await client.disconnect() } }
        } else if let client = clients[agent] { Task { await client.disconnect() } }
    }

    /// Switches the member's VTS to `modelID` now (when connected) and keeps
    /// it for later connects.
    public func useModel(_ agent: MemberID, modelID: String) {
        links[agent]?.modelID = modelID
        guard !modelID.isEmpty, isConnected(agent), let client = clients[agent] else { return }
        let change = UUID()
        if tracksSetup { changingModel[agent] = change }
        Task {
            defer { if changingModel[agent] == change { changingModel[agent] = nil } }
            do {
                try await loadIfNeeded(agent, modelID: modelID, client: client, current: nil)
                guard clients[agent] === client else { return }
                await refreshHotkeys(agent)
            } catch { if clients[agent] === client { lastWarning = LiveStageIssue(error) } }
        }
    }

    /// Turns the agent's rig control on or off (and picks up a new mouth input).
    public func setRig(_ agent: MemberID, on: Bool, mouthParameter: String) {
        links[agent]?.aiRig = on
        links[agent]?.mouthParameter = mouthParameter
        if on && isConnected(agent) { startRig(agent) } else { stopRig(agent) }
    }

    public func drivesRig(_ agent: MemberID) -> Bool { rigTasks[agent] != nil }

    /// Members whose own agent drives their avatar through its body right now;
    /// the stage sends nothing for them, so the two never fight over a parameter.
    private var handedOver: Set<MemberID> = []

    public func handOver(_ agent: MemberID) {
        handedOver.insert(agent)
        stopRig(agent)
    }

    public func takeBack(_ agent: MemberID) {
        guard handedOver.remove(agent) != nil else { return }
        if links[agent]?.aiRig == true && isConnected(agent) { startRig(agent) }
    }

    private func startRig(_ agent: MemberID) {
        guard rigTasks[agent] == nil, !handedOver.contains(agent), let client = clients[agent] else { return }
        if animators[agent] == nil { animators[agent] = LivePoseAnimator() }
        rigTasks[agent] = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                guard let self, let animator = self.animators[agent], let link = self.links[agent] else { return }
                await client.inject(animator.frame(at: Self.now(), mouthParameter: link.mouthParameter,
                                                   arms: LivePoseAnimator.ArmInputs(member: agent)))
                tick += 1
                if tick % 6 == 0 {
                    // Five times a second: what is sent, and what VTS says about it.
                    let frames = await client.injectedFrames
                    let error = await client.lastUnmatchedError
                    let headX = animator.frame(at: Self.now()).first { $0.0 == LivePoseAnimator.Input.headX }?.1 ?? 0
                    self.rigStatus[agent] = LiveRigSample(frames: frames, headX: headX, mouth: animator.mouth,
                                                          trace: self.rigTrace[agent], error: error)
                }
                try? await Task.sleep(nanoseconds: 33_000_000)
            }
        }
    }

    private func stopRig(_ agent: MemberID) {
        rigTasks.removeValue(forKey: agent)?.cancel()
    }

    public func refreshHotkeys(_ agent: MemberID) async {
        guard let client = clients[agent] else { return }
        do {
            let found = try await client.hotkeys()
            if clients[agent] === client { hotkeys[agent] = found }
        } catch { if clients[agent] === client { lastWarning = LiveStageIssue(error) } }
    }

    public func refreshModels(_ agent: MemberID) async {
        guard let client = clients[agent] else { return }
        do {
            let found = try await client.availableModels()
            if clients[agent] === client { models[agent] = found }
        } catch { if clients[agent] === client { lastWarning = LiveStageIssue(error) } }
    }

    private func client(for agent: MemberID) async -> VTubeStudioClient {
        if let existing = clients[agent] { return existing }
        let client = makeClient()
        clients[agent] = client
        await client.setOnConnectionLost { [weak self, weak client] in
            Task { @MainActor in
                guard let client, self?.clients[agent] === client else { return }
                self?.connectionLost(agent)
            }
        }
        return client
    }

    /// Connects, authenticates, puts on the member's model and reads its hotkeys.
    private func open(_ agent: MemberID, mayAsk: Bool) async throws {
        guard let link = links[agent] else { return }
        let client = await client(for: agent)
        guard !tracksSetup || (links[agent]?.id == link.id && clients[agent] === client) else { return }
        activeExpression[agent] = nil
        let result = try await client.connect(port: link.port, token: link.token,
                                              plugin: VTSProtocol.pluginName(for: agent), mayAsk: mayAsk)
        guard links[agent]?.id == link.id, clients[agent] === client else {
            if clients[agent] !== client || links[agent] == nil { await client.disconnect() }
            return
        }
        if result.token != link.token {
            links[agent]?.token = result.token
            link.onNewToken(result.token)
        }
        guard links[agent]?.id == link.id else { return }
        await refreshModels(agent)
        guard links[agent]?.id == link.id else { return }
        let wanted = links[agent]?.modelID ?? ""
        try await loadIfNeeded(agent, modelID: wanted, client: client, current: result.model)
        guard links[agent]?.id == link.id else { return }
        await refreshHotkeys(agent)
        if links[agent]?.id == link.id, links[agent]?.aiRig == true {
            await createArmInputs(agent, on: client)
            guard links[agent]?.id == link.id, links[agent]?.aiRig == true else { return }
            startRig(agent)
        }
    }

    /// The arm inputs live in VTS as this member's custom parameters; the
    /// model's parameter settings map them onto its arm rig.
    private func createArmInputs(_ agent: MemberID, on client: VTubeStudioClient) async {
        let names = LivePoseAnimator.ArmInputs(member: agent)
        let explain = ["AI Room：左上臂", "AI Room：右上臂", "AI Room：左手肘", "AI Room：右手肘"]
        for (name, text) in zip(names.all, explain) {
            do { try await client.createParameter(name, explanation: text, min: -1, max: 1, defaultValue: 0) }
            catch { lastWarning = .armParameter(name: name, cause: LiveStageIssue(error)) }
        }
    }

    private func loadIfNeeded(_ agent: MemberID, modelID: String, client: VTubeStudioClient,
                              current: VTSModel?) async throws {
        var model: VTSModel
        if let current { model = current } else { model = try await client.currentModel() }
        if !modelID.isEmpty && model.id != modelID {
            if models(agent).isEmpty || models(agent).contains(where: { $0.id == modelID }) {
                activeExpression[agent] = nil
                // A freshly started VTS refuses while its startup model is
                // still loading (error 154), so retry for about 15 s.
                var attempt = 0
                while true {
                    do { try await client.loadModel(id: modelID); break }
                    catch VTSError.api(let code, let message) {
                        attempt += 1
                        guard attempt < 10 else {
                            throw LiveStageIssue.failedModelChange(code: code, message: message)
                        }
                        try await Task.sleep(nanoseconds: 1_500_000_000)
                    }
                }
                // VTS answers before the new model has finished loading; wait for it
                // so the status and the hotkey list belong to the new model.
                model = try await client.currentModel()
                for _ in 0..<20 where !(model.loaded && model.id == modelID) {
                    try await Task.sleep(nanoseconds: 500_000_000)
                    model = try await client.currentModel()
                }
            } else {
                lastWarning = .modelUnavailable
            }
        }
        // CurrentModelRequest can report a model's original name after it was
        // renamed in VTS; the model list carries the current one.
        guard clients[agent] === client else { return }
        let listed = models(agent).first(where: { $0.id == model.id })?.name
        connections[agent] = .connected(model: model.loaded ? (listed ?? model.name) : "")
    }

    private func ownsRetry(_ agent: MemberID, _ attempt: UUID) -> Bool {
        guard let link = links[agent] else { return false }
        return !tracksSetup || (!Task.isCancelled && link.id == attempt)
    }

    private func connectionLost(_ agent: MemberID) {
        guard let attempt = links[agent]?.id, retries[agent] == nil else { return }
        stopRig(agent)
        activeExpression[agent] = nil
        hotkeys[agent] = nil
        retries[agent] = Task { [weak self] in
            for (index, delay) in Self.reconnectDelays.enumerated() {
                guard let self, self.ownsRetry(agent, attempt) else { return }
                self.connections[agent] = .reconnecting(attempt: index + 1)
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, self.ownsRetry(agent, attempt) else { return }
                do {
                    try await self.open(agent, mayAsk: false)
                    guard !self.tracksSetup || self.ownsRetry(agent, attempt) else { return }
                    self.retries[agent] = nil
                    return
                } catch VTSError.needsApproval {
                    guard !self.tracksSetup || self.ownsRetry(agent, attempt) else { return }
                    self.connections[agent] = .failed(.client(.needsApproval))
                    self.retries[agent] = nil
                    return
                } catch {
                    continue
                }
            }
            guard let self, self.ownsRetry(agent, attempt) else { return }
            self.connections[agent] = .failed(.reconnectTimedOut)
            self.retries[agent] = nil
        }
    }

    /// Starts native VTube Studio instances for these ports, lowest first.
    public func launchVTubeStudio(ports: [Int], then: @escaping () -> Void) {
        guard launchStatus == nil else { return }
        guard let app = launcher.locate() else {
            lastWarning = .launcher(.notInstalled)
            return
        }
        lastWarning = nil
        launchStatus = .checking
        Task {
            do {
                try await launcher.start(ports: ports, app: app) { port in
                    await MainActor.run { self.launchStatus = .opening(port: port) }
                }
                launchStatus = nil
                then()
            } catch {
                launchStatus = nil
                lastWarning = LiveStageIssue(error)
            }
        }
    }

    // MARK: Performance

    public func stop() {
        stopped = true
        rehearsalID = nil
        speech.stop()
    }

    public func perform(_ events: [LiveEvent], stage: LiveStageSettings, language: InterfaceLanguage) async {
        stopped = false
        lastWarning = nil
        for event in events.sorted(by: { $0.sequence < $1.sequence }) {
            guard !stopped else { break }
            let character = stage.character(event.speaker)
            let client = stage.vtsEnabled && character.drivesAvatar && isConnected(event.speaker)
                ? clients[event.speaker] : nil
            if let client { await show(event.emotion, for: character, on: client) }
            if tracksSetup && (stopped || Task.isCancelled) { break }
            let rig = client != nil && drivesRig(event.speaker)
            if rig, event.pose != nil || event.emotion != lastEmotion[event.speaker] {
                let pose = event.pose ?? LivePose.preset(for: event.emotion)
                animators[event.speaker]?.apply(pose, at: Self.now())
                rigTrace[event.speaker] = .pose(segment: event.sequence + 1, headX: pose.headX)
            } else {
                rigTrace[event.speaker] = .playback(segment: event.sequence + 1, rig: rig, client: client != nil,
                                                    connected: isConnected(event.speaker))
            }
            lastEmotion[event.speaker] = event.emotion
            speaking = event.speaker
            subtitle = event.utterance
            guard stage.speechEnabled else {
                // Without a voice, still give each pose time to be seen.
                if rig { try? await Task.sleep(nanoseconds: 1_200_000_000) }
                continue
            }
            let mouth = character.mouthParameter
            let agent = event.speaker
            await speech.speak(event.utterance, character: character, language: language) { value in
                if rig { await MainActor.run { self.animators[agent]?.mouth = value } }
                else { await client?.inject([(mouth, value)]) }
            }
        }
        // Close the mouth and settle back to rest after the line.
        for agent in Set(events.map(\.speaker)) where drivesRig(agent) {
            animators[agent]?.mouth = 0
            animators[agent]?.relax(at: Self.now() + 0.6, over: 1.2)
            lastEmotion[agent] = nil
        }
        speaking = nil
    }

    /// Clears any expression left on by the previous show.
    public func resetAvatars() async {
        for (agent, active) in activeExpression {
            activeExpression[agent] = nil
            try? await clients[agent]?.trigger(hotkeyID: active)
        }
    }

    public func rehearse(_ agent: MemberID, name: String, stage: LiveStageSettings, language: InterfaceLanguage,
                         script: String = "") {
        let custom = String(script.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2_000))
        let line = !custom.isEmpty ? custom : language == .english
            ? "[happy] Hi everyone, I'm \(name)! [thinking] [pose head=-14,6,10 gaze=up arms=0.8,0 elbows=0.8,0 in=0.7] This is a voice and expression test. [pose head=16,-2,-6 gaze=left smile=0.6 arms=0,0.8 elbows=0,-0.8 in=0.5] Over here, [surprised] can you see my mouth move? [shy] [pose head=8,-8,-10 gaze=down smile=0.8 arms=-0.6,-0.6 elbows=1,1 in=0.8] Thanks for watching."
            : "[happy] 大家好，我是\(name)！[thinking] [pose head=-14,6,10 gaze=up arms=0.8,0 elbows=0.8,0 in=0.7] 這是聲音和表情的測試。[pose head=16,-2,-6 gaze=left smile=0.6 arms=0,0.8 elbows=0,-0.8 in=0.5] 往這邊看，[surprised] 有看到我的嘴巴在動嗎？[shy] [pose head=8,-8,-10 gaze=down smile=0.8 arms=-0.6,-0.6 elbows=1,1 in=0.8] 謝謝收看。"
        let id = UUID()
        if tracksSetup {
            guard !isRehearsing else { return }
            rehearsalID = id
            isRehearsing = true
        }
        Task {
            defer {
                if isRehearsing { rehearsalID = nil; isRehearsing = false }
            }
            guard !tracksSetup || rehearsalID == id else { return }
            await perform(LiveCueParser.events(from: LiveCueParser.parse(line), speaker: agent),
                          stage: stage, language: language)
            await resetAvatars()
        }
    }

    private func show(_ emotion: LiveEmotion, for character: LiveCharacterStage, on client: VTubeStudioClient) async {
        let agent = character.agent
        let target = emotion == .neutral ? nil : character.emotionHotkeys[emotion.rawValue]
        guard target != activeExpression[agent] else { return }
        let toggles = { (id: String) in self.hotkeys(agent).first(where: { $0.id == id })?.toggles == true }
        do {
            if let active = activeExpression[agent], toggles(active) {
                try await client.trigger(hotkeyID: active) // switch the old expression off
            }
            activeExpression[agent] = nil
            if let target {
                try await client.trigger(hotkeyID: target)
                if toggles(target) { activeExpression[agent] = target }
            }
        } catch {
            // A dropped link reconnects by itself (see `connectionLost`).
            lastWarning = LiveStageIssue(error)
        }
    }
}
