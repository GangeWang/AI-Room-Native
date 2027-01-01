import Foundation

/// The OBS WebSocket calls AI Room makes; tests pass a stand-in.
public protocol OBSControlClient: Sendable {
    func connect(port: Int, password: String, timeout: TimeInterval) async throws -> String
    func setOnConnectionLost(_ handler: (@Sendable () -> Void)?) async
    func setOnOutputEvent(_ handler: (@Sendable (OBSOutputEvent) -> Void)?) async
    func disconnect() async
    func request(_ type: String, _ data: [String: JSONValue], timeout: TimeInterval) async throws -> JSONValue
    func startOutput(_ output: OBSOutputEvent.Output, timeout: TimeInterval,
                     onReply: @escaping @Sendable (OBSStartReply) -> Void) async throws
    func stopOutput(_ output: OBSOutputEvent.Output, lifecycle: UUID, timeout: TimeInterval) async throws
}

extension OBSClient: OBSControlClient {}

public extension OBSControlClient {
    @discardableResult
    func request(_ type: String, _ data: [String: JSONValue] = [:]) async throws -> JSONValue {
        try await request(type, data, timeout: 10)
    }
}

/// AI Room's side of OBS: holds the connection, runs a show from its opening to the last
/// confirmed stop, and says how it stands. The scene is `OBSSceneBuilder`'s, the texts are
/// `OBSTextPanels`', and which outputs are this show's to stop is `OBSOutputLedger`'s to know.
/// It only touches the scene and inputs named "AI Room …".
@MainActor
public final class OBSShowDirector: LiveBroadcasting {
    public enum Connection: Equatable, Sendable {
        case off, connecting, connected(version: String), failed(OBSFailure)
    }

    /// Called after any of the state below changed (the App copies it into its published state).
    public var onChange: (() -> Void)?
    public private(set) var connection: Connection = .off { didSet { onChange?() } }
    public private(set) var sceneStatus: OBSSceneStatus? { didSet { onChange?() } }
    public private(set) var lastWarning: OBSWarning? { didSet { onChange?() } }
    /// Which OBS outputs this show started, stopped or needs the owner to verify.
    public private(set) var outputStatus: OBSOutputStatus? { didSet { onChange?() } }
    public private(set) var showInProgress = false { didSet { onChange?() } }
    public enum StopActions: Equatable, Sendable {
        case confirm, retryOrConfirm
    }
    public private(set) var stopActions: StopActions? { didSet { onChange?() } }
    public var canRetryStop: Bool { stopActions == .retryOrConfirm }

    public struct Snapshot: Equatable, Sendable {
        public let connection: Connection
        public let scene: OBSSceneStatus?
        public let warning: OBSWarning?
        public let output: OBSOutputStatus?
        public let showInProgress: Bool
        public let stopActions: StopActions?
    }

    public var snapshot: Snapshot {
        Snapshot(connection: connection, scene: sceneStatus, warning: lastWarning,
                 output: outputStatus, showInProgress: showInProgress, stopActions: stopActions)
    }

    private typealias Output = OBSOutputEvent.Output

    private enum ConnectionEvent: Sendable {
        case output(OBSOutputEvent)
        case startReply(Output, UUID, OBSStartReply)
        case lost
    }

    private var outputs = OBSOutputLedger()
    private var showSettings: OBSSettings?
    private var starting: Task<Void, Never>?
    private var stopping: Task<Void, Never>?
    #if os(Windows)
    private var pendingStops: Set<Output> = []
    private var stopInProgress: Bool { stopping != nil || !pendingStops.isEmpty }
    package var hasPendingStart: Bool { outputs.hasPendingStart }
    #else
    private var stopInProgress: Bool { stopping != nil }
    #endif
    private var stopRequested = false
    /// The first line stopped waiting before the opening was done.
    private var openingOverran = false
    /// Captions can finish on the same connection after the next show begins.
    private var showID = UUID()
    private var connectionID: UUID?
    private var eventReader: Task<Void, Never>?
    private var eventWriter: AsyncStream<ConnectionEvent>.Continuation?
    private var settings = OBSSettings()
    private let client: any OBSControlClient
    private let panels: OBSTextPanels
    private let scene: OBSSceneBuilder
    private let audio: OBSApplicationAudio
    private let program: OBSProgramScene
    /// How long the first line may wait for OBS. Normally the opening takes a fraction of a
    /// second; each request of an unresponsive OBS would otherwise add its own timeout.
    private let openingLimit: Duration
    private let clock: OBSClock
    private let stopWait: OBSStopWait

    public convenience init(client: any OBSControlClient,
                            writeBackground: @escaping (_ width: Int, _ height: Int) throws -> String) {
        self.init(client: client, applicationAudioID: nil, writeBackground: writeBackground)
    }

    package init(client: any OBSControlClient, applicationAudioID: String?, openingLimit: Duration = .seconds(10),
                 stopLimit: Duration = .seconds(3), sceneInputs: OBSSceneInputs = .standard,
                 clock: OBSClock = .continuous,
                 writeBackground: @escaping (_ width: Int, _ height: Int) throws -> String) {
        self.openingLimit = openingLimit
        self.clock = clock
        stopWait = OBSStopWait(limit: stopLimit, clock: clock)
        self.client = client
        panels = OBSTextPanels()
        scene = OBSSceneBuilder(client: client, panels: panels, writeBackground: writeBackground, inputs: sceneInputs)
        audio = OBSApplicationAudio(client: client, applicationID: applicationAudioID)
        program = OBSProgramScene(client: client, clock: clock)
    }
    deinit { eventReader?.cancel() }

    public var isConnected: Bool { if case .connected = connection { return true } else { return false } }

    public func connect(_ settings: OBSSettings) async {
        await connect(settings, id: UUID())
    }

    private func connect(_ settings: OBSSettings, id: UUID) async {
        guard connection != .connecting else { return }
        if connectionID != nil { invalidateConnection() }
        #if os(Windows)
        if sceneStatus == .notConnected { sceneStatus = nil }
        #endif
        self.settings = settings
        connection = .connecting
        lastWarning = nil

        connectionID = id
        let (events, continuation) = AsyncStream<ConnectionEvent>.makeStream()
        eventWriter = continuation
        eventReader = Task { [weak self] in
            for await event in events {
                guard let self, self.connectionID == id else { return }
                switch event {
                case .output(let output): self.receive(output)
                case .startReply(let output, let attempt, let reply): self.receiveStartReply(output, attempt: attempt, reply)
                case .lost:
                    self.invalidateConnection()
                    self.connection = .failed(.client(.disconnected))
                }
            }
        }
        await client.setOnOutputEvent { continuation.yield(.output($0)) }
        await client.setOnConnectionLost { continuation.yield(.lost); continuation.finish() }
        do {
            let version = try await client.connect(port: settings.port, password: settings.password, timeout: 8)
            guard connectionID == id else { return }
            connection = .connected(version: version)
        } catch {
            guard connectionID == id else { return }
            invalidateConnection()
            connection = .failed(OBSFailure(error))
        }
    }

    public func disconnect() async {
        invalidateConnection()
        await client.disconnect()
        connection = .off
    }

    /// Called only after this show has finished. A restored archive gets no
    /// connection, saved credential or scene result from the previous one.
    package func leaveStudio() async {
        guard !showInProgress else { return }
        await disconnect()
        settings = OBSSettings()
        panels.clearChat()
        sceneStatus = nil
        outputStatus = nil
        lastWarning = nil
    }

    private func invalidateConnection() {
        connectionID = nil
        #if os(Windows)
        sceneStatus = nil
        #endif
        eventReader?.cancel()
        eventReader = nil
        eventWriter?.finish()
        eventWriter = nil
        outputs.loseConnection()
        updateOutputStatus()
    }

    /// Makes sure the scene and every AI Room input exist and sit where they belong.
    /// Existing items are moved back into place; nothing else in OBS is changed.
    public func buildScene(hosts: [(name: String, vtsPort: Int?)], topic: String) async {
        guard isConnected else { sceneStatus = .notConnected; return }
        #if os(Windows)
        guard let id = connectionID, sceneStatus != .building else { return }
        var scene = self.scene
        scene.current = { [weak self] in self?.connectionID == id && self?.isConnected == true }
        #endif
        sceneStatus = .building
        do {
            let missing = try await scene.build(hosts: hosts, topic: topic)
            #if os(Windows)
            guard scene.current() else { return }
            #endif
            sceneStatus = missing.isEmpty ? .ready(scene: OBSProtocol.sceneName) : .missingSources(missing)
        } catch {
            #if os(Windows)
            guard scene.current() else { return }
            #endif
            sceneStatus = .failed(OBSFailure(error))
        }
    }

    // MARK: During a show

    public func showStarted(_ settings: OBSSettings, topic: String) {
        // A disabled next show clears old warnings, never pending stop decisions.
        guard !showInProgress else { return }
        showID = UUID()
        guard settings.enabled else {
            lastWarning = nil
            return
        }
        self.settings = settings
        showSettings = settings
        stopRequested = false
        openingOverran = false
        panels.clearChat()
        outputs = OBSOutputLedger()
        let existing = connectionID
        starting = Task { [weak self] in
            await self?.startShow(settings, topic: topic, existing: existing)
        }
        // A synchronous observer may stop the show as soon as it becomes visible.
        showInProgress = true
        if !stopRequested { outputStatus = nil }
        if !stopRequested { lastWarning = nil }
    }

    public func waitForOpening() async {
        guard let starting else { return }
        let waitingFor = showID
        // A waiter that is cancelled or reaches the limit must leave promptly without
        // cancelling OBS Start. stopOutputs still needs its result to pair Start with
        // the right Stop.
        let (ready, completion) = AsyncStream<Void>.makeStream()
        Task {
            await starting.value
            completion.yield()
            completion.finish()
        }
        let limit = Task { [openingLimit, clock] in
            try? await clock.sleep(openingLimit)
            completion.finish()
        }
        defer { limit.cancel() }
        var opened = false
        for await _ in ready { opened = true }
        guard !opened, !Task.isCancelled, !stopRequested, waitingFor == showID else { return }
        openingOverran = true
        // A more specific warning from the opening itself says more than this one.
        if lastWarning == nil { lastWarning = .openingDelayed }
    }

    private func startShow(_ settings: OBSSettings, topic: String, existing: UUID?) async {
        guard !stopRequested, existing == connectionID else { return }
        let id = existing ?? UUID()
        if existing == nil { await connect(settings, id: id) }
        guard !stopRequested else { return }
        guard isConnected else { lastWarning = .notConnected; return }
        guard connectionID == id else { return }
        let audioAnswered = await refreshApplicationAudio(connection: id)
        guard canOpen(on: id) else { return }
        await setText(OBSProtocol.topicInput, panels.topicText(topic))
        guard canOpen(on: id) else { return }
        // A host can still interject while the scene is being prepared.
        await setText(OBSProtocol.chatInput, panels.chatText)
        guard canOpen(on: id) else { return }
        guard isOnAir(await program.select(while: { canOpen(on: id) })) else { return }
        // The scene switch or its readback proves OBS is responding again.
        if !audioAnswered { await refreshApplicationAudio(connection: id) }
        await startOutputs(settings.output, connection: id)
        updateOutputStatus()
    }

    private func canOpen(on id: UUID) -> Bool {
        !stopRequested && isConnected && connectionID == id
    }

    private func isOnAir(_ outcome: OBSProgramScene.Outcome) -> Bool {
        switch outcome {
        case .onAir: return true
        case .abandoned: break
        case .missing: lastWarning = .missingScene(OBSProtocol.sceneName)
        case .unconfirmed: lastWarning = .sceneUnconfirmed(OBSProtocol.sceneName)
        }
        return false
    }

    /// The first line waits for this up to `openingLimit`. Returns false when OBS did not
    /// answer in time, so trying again later may help.
    @discardableResult
    private func refreshApplicationAudio(connection id: UUID) async -> Bool {
        let name = OBSProtocol.audioInput
        switch await audio.refresh(while: { canOpen(on: id) }) {
        case .untouched: return true
        case .refreshed:
            if case .inputUpdateFailed(name, _) = lastWarning { lastWarning = openingOverran ? .openingDelayed : nil }
            return true
        case .failed(let error):
            lastWarning = .inputUpdateFailed(name: name, cause: OBSFailure(error))
            if case OBSError.timedOut = error { return false }
            return true
        }
    }

    private func status(_ output: Output) async throws -> Bool {
        guard let active = try await client.request("Get\(output.rawValue)Status")["outputActive"]?.bool else {
            throw OBSError.unexpected(output.rawValue)
        }
        return active
    }

    private func startOutputs(_ requested: OBSSettings.Output, connection id: UUID) async {
        for output in [Output.record, .stream] {
            guard output == .record ? requested.records : requested.streams else { continue }
            guard canOpen(on: id) else { return }
            do {
                if try await status(output) { continue }
            } catch {
                guard canOpen(on: id) else { return }
                lastWarning = .statusUnavailable(output, OBSFailure(error))
                continue
            }
            // The operator can change scenes while audio, status or the other
            // output is pending. Confirm the live program, never the preview.
            guard isOnAir(await program.confirm(while: { canOpen(on: id) })) else { return }
            await startOutput(output, connection: id)
        }
    }

    private func startOutput(_ output: Output, connection id: UUID) async {
        guard canOpen(on: id), let eventWriter else { return }
        let attempt = outputs.request(output)
        updateOutputStatus()
        // Until Start has actually been sent, a stop needs no matching Stop.
        guard canOpen(on: id) else {
            outputs.withdraw(output)
            return
        }
        do {
            try await client.startOutput(output, timeout: 10) { reply in
                eventWriter.yield(.startReply(output, attempt, reply))
            }
        } catch {
            if connectionID == id, outputs.awaitsReply(output) {
                lastWarning = .startPending(output)
            }
        }
    }

    private func receiveStartReply(_ output: Output, attempt: UUID, _ reply: OBSStartReply) {
        guard outputs.isCurrent(attempt, for: output) else { return }
        switch reply {
        case .accepted:
            outputs.accept(output)
            if lastWarning == .startPending(output) { lastWarning = nil }
            if outputs.activateAfterReply(output), stopRequested { stopOutputs() }
        case .rejected(let reason):
            outputs.forget(output)
            lastWarning = .startRejected(output, reason: reason)
        }
        updateOutputStatus()
    }

    private func receive(_ event: OBSOutputEvent) {
        switch outputs.record(event, stopRequested: stopRequested) {
        case .ignored: return
        case .changed: break
        case .running: if stopRequested { stopOutputs() }
        }
        updateOutputStatus()
    }

    /// A host's spoken line, for the chat panel.
    public func caption(speaker: String, line: String) async {
        guard showInProgress, !stopRequested, settings.enabled, isConnected else { return }
        await addChat(speaker, line)
    }

    public func note(_ who: String, _ text: String) async {
        guard showInProgress, !stopRequested, settings.enabled, isConnected else { return }
        await addChat(who, text)
    }

    private func addChat(_ who: String, _ text: String) async {
        guard settings.notes else { return }
        guard panels.addChat(who, text) else { return }
        await setText(OBSProtocol.chatInput, panels.chatText)
    }

    /// Record the stop request immediately and keep listening on the same connection for late starts.
    public func showEnded() {
        guard showSettings != nil, !stopRequested else { return }
        stopRequested = true
        stopOutputs()
    }

    public func retryStop() {
        guard canRetryStop else { return }
        stopOutputs(retry: true)
    }

    public func confirmOutputsStopped() {
        guard stopActions != nil else { return }
        outputs = OBSOutputLedger()
        finishShow()
        outputStatus = .confirmed
        lastWarning = nil
    }

    private func stopOutputs(retry: Bool = false) {
        #if os(Windows)
        guard showSettings != nil else { return }
        // The host may have only its EOF grace period left. An outstanding Start,
        // status query or Stop for one output must not hold up the other output.
        if let opening = starting, stopping == nil {
            stopping = Task { [weak self] in
                await opening.value
                guard let self else { return }
                self.starting = nil
                self.stopping = nil
                self.updateOutputStatus()
            }
        }
        for output in Output.allCases where outputs.canStop(output, retrying: retry) {
            guard pendingStops.insert(output).inserted else { continue }
            Task { [weak self] in
                guard let self else { return }
                if self.outputs.canStop(output, retrying: retry) { await self.stopOutput(output) }
                self.pendingStops.remove(output)
                self.updateOutputStatus()
            }
        }
        #else
        guard stopping == nil, showSettings != nil else { return }
        let inFlight = starting
        stopping = Task { [weak self] in
            await inFlight?.value
            guard let self else { return }
            self.starting = nil
            for output in Output.allCases {
                if self.outputs.canStop(output, retrying: retry) { await self.stopOutput(output) }
            }
            self.stopping = nil
            // An event for another output may have arrived while awaiting the preceding Stop.
            if !self.outputs.active.isEmpty { self.stopOutputs() }
            self.updateOutputStatus()
        }
        #endif
        updateOutputStatus()
    }

    private func stopOutput(_ output: Output) async {
        guard let id = connectionID, isConnected, let lifecycle = outputs.lifecycle(of: output) else { return }
        do {
            let active: Bool
            do { active = try await status(output) }
            catch OBSError.timedOut {
                guard connectionID == id, outputs.canStop(output, retrying: true) else { return }
                active = try await status(output)
            }
            guard connectionID == id, outputs.lifecycle(of: output) == lifecycle,
                  outputs.canStop(output, retrying: true) else { return }
            guard active else { outputs.awaitStopped(output); return }
            outputs.requestStop(output)
            try await client.stopOutput(output, lifecycle: lifecycle, timeout: 30)
            if connectionID == id { outputs.acceptStop(output) }
        } catch {
            if connectionID == id { outputs.failStop(output) }
        }
    }

    private func updateOutputStatus() {
        guard showSettings != nil else { return }
        if stopRequested {
            if stopInProgress {
                stopActions = nil
                outputStatus = .stopping
            } else if isConnected, outputs.onlyAwaitsStopped, !stopWait.isOver {
                stopActions = nil
                outputStatus = .stopping
                // An earlier stop that failed asked the owner to check OBS; this one was accepted.
                if case .verifyStopped = lastWarning { lastWarning = nil }
                stopWait.begin { [weak self] in self?.updateOutputStatus() }
            } else if !outputs.isEmpty {
                stopActions = isConnected && outputs.hasRetryable ? .retryOrConfirm : .confirm
                outputStatus = connectionID == nil ? .disconnected : .awaitingStop
                lastWarning = .verifyStopped(outputs.open)
            } else {
                let stopped = outputs.confirmedStops
                outputStatus = stopped.isEmpty ? nil : .stopped(stopped)
                if !stopped.isEmpty { lastWarning = nil }
                finishShow()
            }
        } else if outputs.isEmpty {
            outputStatus = nil
        } else if connectionID == nil {
            outputStatus = .disconnected
        } else {
            let active = outputs.active
            outputStatus = active.isEmpty ? .awaitingStart : .active(active)
        }
    }

    private func finishShow() {
        #if os(Windows)
        // Rebuilding off air must not send a previous show's comments.
        panels.clearChat()
        #endif
        stopWait.reset()
        showSettings = nil
        stopActions = nil
        showInProgress = false
    }

    private func setText(_ input: String, _ text: String) async {
        guard let id = connectionID, canOpen(on: id) else { return }
        let sendingFor = showID
        #if os(Windows)
        let current: @MainActor () -> Bool = { [self] in
            !Task.isCancelled && sendingFor == showID && canOpen(on: id)
                && lastWarning != .missingScene(OBSProtocol.sceneName)
                && (input != OBSProtocol.chatInput || text == panels.chatText)
        }
        #endif
        do {
            var reference = ["inputName": JSONValue.string(input)]
            #if os(Windows)
            if scene.inputs.checkOwnership {
                let inspection = OBSSceneOwnership(connection: .init(client: client, current: current))
                reference = try await inspection.panel(input, kind: scene.inputs.textKind)
                guard current() else { return }
            }
            #endif
            reference["inputSettings"] = .object(["text": .string(text)])
            try await client.request("SetInputSettings", reference)
            #if os(Windows)
            if scene.inputs.checkOwnership, current(), case .inputUpdateFailed(let name, _) = lastWarning, name == input {
                lastWarning = nil
            }
            #endif
        } catch {
            guard sendingFor == showID, canOpen(on: id) else { return }
            #if os(Windows)
            if scene.inputs.checkOwnership && !current() { return }
            #endif
            lastWarning = .inputUpdateFailed(name: input, cause: OBSFailure(error))
        }
    }
}
