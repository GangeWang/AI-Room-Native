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

/// AI Room's side of OBS: builds (or repairs) its own scene, keeps the topic
/// and notes up to date during a show, and starts/stops recording or streaming when the
/// user asked for that. It only touches the scene and inputs named "AI Room …".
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

    private enum OutputPhase {
        case requested, starting, awaitingStartReply, active, stopRequested, stopping, retryable, needsConfirmation
    }

    private struct StartAttempt {
        let id = UUID()
        var accepted = false
    }

    private enum ConnectionEvent: Sendable {
        case output(OBSOutputEvent)
        case startReply(Output, UUID, OBSStartReply)
        case lost
    }

    private var outputs: [Output: OutputPhase] = [:]
    private var lifecycles: [Output: UUID] = [:]
    private var startAttempts: [Output: StartAttempt] = [:]
    private var confirmedStops: Set<Output> = []
    private var showSettings: OBSSettings?
    private var starting: Task<Void, Never>?
    private var stopping: Task<Void, Never>?
    private var stopRequested = false
    /// The first line stopped waiting before the opening was done.
    private var openingOverran = false
    /// Captions can finish on the same connection after the next show begins.
    private var showID = UUID()
    private var connectionID: UUID?
    private var eventReader: Task<Void, Never>?
    private var eventWriter: AsyncStream<ConnectionEvent>.Continuation?
    /// The chat panel: every spoken line, host cut-in and audience comment of this show.
    private var chat: [String] = []
    /// Full-width cells per chat line, from the canvas the scene was built for.
    private var topicColumns = 26.0
    private var chatRows = OBSProtocol.chatRows(height: 1080, fontSize: 26)
    private var chatColumns = OBSProtocol.columns(wrapWidth: OBSProtocol.chatWrapWidth(width: 1920, height: 1080), fontSize: 26)
    private var settings = OBSSettings()
    private let client: any OBSControlClient
    /// Draws the scene's background picture for a canvas size and returns the file's path.
    private let writeBackground: (_ width: Int, _ height: Int) throws -> String

    private let applicationAudioID: String?
    /// How long the first line may wait for OBS. Normally the opening takes a fraction of a
    /// second; each request of an unresponsive OBS would otherwise add its own timeout.
    private let openingLimit: Duration

    public convenience init(client: any OBSControlClient,
                            writeBackground: @escaping (_ width: Int, _ height: Int) throws -> String) {
        self.init(client: client, applicationAudioID: nil, writeBackground: writeBackground)
    }

    package init(client: any OBSControlClient, applicationAudioID: String?, openingLimit: Duration = .seconds(10),
                 writeBackground: @escaping (_ width: Int, _ height: Int) throws -> String) {
        self.applicationAudioID = applicationAudioID
        self.openingLimit = openingLimit
        self.client = client
        self.writeBackground = writeBackground
    }
    deinit { eventReader?.cancel() }

    public var isConnected: Bool { if case .connected = connection { return true } else { return false } }

    public func connect(_ settings: OBSSettings) async {
        await connect(settings, id: UUID())
    }

    private func connect(_ settings: OBSSettings, id: UUID) async {
        guard connection != .connecting else { return }
        if connectionID != nil { invalidateConnection() }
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

    private func invalidateConnection() {
        connectionID = nil
        eventReader?.cancel()
        eventReader = nil
        eventWriter?.finish()
        eventWriter = nil
        // The public OBS API cannot identify an output acquired across a broken connection.
        for output in outputs.keys { outputs[output] = .needsConfirmation }
        lifecycles.removeAll()
        startAttempts.removeAll()
        updateOutputStatus()
    }

    /// Makes sure the scene and every AI Room input exist and sit where they belong.
    /// Existing items are moved back into place; nothing else in OBS is changed.
    public func buildScene(hosts: [(name: String, vtsPort: Int?)], topic: String) async {
        guard isConnected else { sceneStatus = .notConnected; return }
        sceneStatus = .building
        do {
            let video = try await client.request("GetVideoSettings")
            let width = video["baseWidth"]?.number ?? 1920, height = video["baseHeight"]?.number ?? 1080
            topicColumns = OBSProtocol.columns(wrapWidth: width * OBSProtocol.stageFraction * 0.85, fontSize: (38 * height / 1080).rounded())
            let scenes = try await client.request("GetSceneList")["scenes"]?.array ?? []
            if !scenes.contains(where: { $0["sceneName"]?.string == OBSProtocol.sceneName }) {
                try await client.request("CreateScene", ["sceneName": .string(OBSProtocol.sceneName)])
            }
            var missing: [OBSSceneStatus.MissingSource] = []
            for old in OBSProtocol.retiredInputs where (try? await client.request("GetInputSettings", ["inputName": .string(old)])) != nil {
                _ = try? await client.request("RemoveInput", ["inputName": .string(old)])
            }
            let file = try writeBackground(Int(width), Int(height))
            let background = try await ensure(OBSProtocol.backgroundInput, kind: OBSProtocol.imageKind,
                                              settings: ["file": .string(file)], placement: nil, overwrite: true)
            if let background {
                // Always the bottom layer, under the hosts and the text.
                try await client.request("SetSceneItemIndex", ["sceneName": .string(OBSProtocol.sceneName),
                                                               "sceneItemId": .number(background), "sceneItemIndex": .number(0)])
            }
            for (index, host) in hosts.enumerated() {
                let input = OBSProtocol.hostInput(host.name)
                var ndi: [String: JSONValue] = [:]
                try await ensure(input, kind: OBSProtocol.ndiKind, settings: [:],
                                 placement: OBSProtocol.hostPlacement(index: index, count: hosts.count, width: width, height: height),
                                 overwrite: false)
                if let port = host.vtsPort {
                    let wanted = OBSProtocol.vtsNDIName(port: port)
                    let items = try await client.request("GetInputPropertiesListPropertyItems",
                                                         ["inputName": .string(input),
                                                          "propertyName": .string(OBSProtocol.ndiSourceSetting)])
                    let names = (items["propertyItems"]?.array ?? []).compactMap { $0["itemValue"]?.string ?? $0["itemName"]?.string }
                    // Not listed yet (DistroAV may not have seen it): name it anyway, it connects when it appears.
                    let listed = OBSProtocol.ndiSource(for: wanted, among: names)
                    let source = listed ?? OBSProtocol.localNDIName(stream: wanted, hostName: ProcessInfo.processInfo.hostName)
                    if listed == nil { missing.append(.init(host: host.name, stream: wanted)) }
                    ndi[OBSProtocol.ndiSourceSetting] = .string(source)
                    ndi[OBSProtocol.ndiSyncSetting] = .number(OBSProtocol.ndiSyncNetwork)
                    try await client.request("SetInputSettings", ["inputName": .string(input), "inputSettings": .object(ndi)])
                }
            }
            // Audio only: no placement. Kept as it is if the user already tuned it.
            try await ensure(OBSProtocol.audioInput, kind: OBSProtocol.audioKind,
                             settings: ["type": .number(0)], placement: nil, overwrite: false)
            try await ensure(OBSProtocol.topicInput, kind: OBSProtocol.textKind,
                             settings: OBSProtocol.textSettings(OBSProtocol.wrap(topic.isEmpty ? "AI Room 直播" : topic, columns: topicColumns),
                                                                size: Int((38 * height / 1080).rounded()),
                                                                wrapWidth: width * OBSProtocol.stageFraction * 0.85),
                             placement: OBSProtocol.topicPlacement(width: width, height: height), overwrite: true)
            let chatSize = (26 * height / 1080).rounded()
            chatColumns = OBSProtocol.columns(wrapWidth: OBSProtocol.chatWrapWidth(width: width, height: height), fontSize: chatSize)
            chatRows = OBSProtocol.chatRows(height: height, fontSize: chatSize)
            try await ensure(OBSProtocol.chatInput, kind: OBSProtocol.textKind,
                             settings: OBSProtocol.textSettings(OBSProtocol.chat(chat, columns: chatColumns, maxLines: chatRows), size: Int(chatSize),
                                                                wrapWidth: OBSProtocol.chatWrapWidth(width: width, height: height),
                                                                outlined: false, color: 0xFFE6EEF5),
                             placement: OBSProtocol.chatPlacement(width: width, height: height), overwrite: true)
            sceneStatus = missing.isEmpty ? .ready(scene: OBSProtocol.sceneName) : .missingSources(missing)
        } catch {
            sceneStatus = .failed(OBSFailure(error))
        }
    }

    /// Creates an input in AI Room's scene if needed; puts it back in place.
    /// `overwrite` rewrites its settings (text styling); otherwise only a new input gets them.
    @discardableResult
    private func ensure(_ name: String, kind: String, settings: [String: JSONValue],
                        placement: OBSProtocol.Placement?, overwrite: Bool) async throws -> Double? {
        let exists = (try? await client.request("GetInputSettings", ["inputName": .string(name)])) != nil
        var itemID: Double?
        if exists {
            if overwrite, !settings.isEmpty {
                try await client.request("SetInputSettings", ["inputName": .string(name), "inputSettings": .object(settings)])
            }
            itemID = (try? await client.request("GetSceneItemId", ["sceneName": .string(OBSProtocol.sceneName),
                                                                      "sourceName": .string(name)]))?["sceneItemId"]?.number
            if itemID == nil {
                itemID = try await client.request("CreateSceneItem", ["sceneName": .string(OBSProtocol.sceneName),
                                                                       "sourceName": .string(name)])["sceneItemId"]?.number
            }
        } else {
            itemID = try await client.request("CreateInput", ["sceneName": .string(OBSProtocol.sceneName),
                                                               "inputName": .string(name), "inputKind": .string(kind),
                                                               "inputSettings": .object(settings),
                                                               "sceneItemEnabled": .bool(true)])["sceneItemId"]?.number
        }
        if let itemID, let placement {
            try await client.request("SetSceneItemTransform", ["sceneName": .string(OBSProtocol.sceneName),
                                                               "sceneItemId": .number(itemID),
                                                               "sceneItemTransform": OBSProtocol.transform(placement)])
        }
        return itemID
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
        chat = []
        outputs.removeAll()
        lifecycles.removeAll()
        startAttempts.removeAll()
        confirmedStops.removeAll()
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
        let limit = Task { [openingLimit] in
            try? await Task.sleep(for: openingLimit)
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
        await setText(OBSProtocol.topicInput, OBSProtocol.wrap(topic, columns: topicColumns))
        guard canOpen(on: id) else { return }
        // A host can still interject while the scene is being prepared.
        await setText(OBSProtocol.chatInput, OBSProtocol.chat(chat, columns: chatColumns, maxLines: chatRows))
        guard canOpen(on: id) else { return }
        guard await selectProgramScene(connection: id) else { return }
        // The scene switch or its readback proves OBS is responding again.
        if !audioAnswered { await refreshApplicationAudio(connection: id) }
        await startOutputs(settings.output, connection: id)
        updateOutputStatus()
    }

    private func canOpen(on id: UUID) -> Bool {
        !stopRequested && isConnected && connectionID == id
    }

    private func selectProgramScene(connection id: UUID) async -> Bool {
        do {
            try await client.request("SetCurrentProgramScene", ["sceneName": .string(OBSProtocol.sceneName)])
            return canOpen(on: id)
        } catch OBSError.timedOut {
            // A late switch may have succeeded. Never infer that from output status.
            // An OBS that wakes up can answer the lookup before it finishes the queued switch.
            return await confirmProgramScene(connection: id, allowSettling: true)
        } catch OBSError.sceneNotFound {
            if canOpen(on: id) { lastWarning = .missingScene(OBSProtocol.sceneName) }
            return false
        } catch {
            if canOpen(on: id) { lastWarning = .sceneUnconfirmed(OBSProtocol.sceneName) }
            return false
        }
    }

    /// Only a timed-out switch can leave a valid but stale program name.
    /// Keep the normal first lookup. Five 180 ms pauses leave room for replies
    /// inside a one-second grace period measured from the first stale answer.
    private func confirmProgramScene(connection id: UUID, allowSettling: Bool = false) async -> Bool {
        let clock = ContinuousClock()
        var deadline: ContinuousClock.Instant?
        for _ in 0...(allowSettling ? 5 : 0) {
            var timeout: TimeInterval = 10
            if let deadline {
                guard clock.now.advanced(by: .milliseconds(180)) < deadline else { break }
                do { try await Task.sleep(for: .milliseconds(180)) }
                catch { return false }
                let remaining = clock.now.duration(to: deadline)
                guard remaining > .zero else { break }
                timeout = remaining / .seconds(1)
            }
            guard canOpen(on: id) else { return false }
            let reply = try? await client.request("GetCurrentProgramScene", [:], timeout: timeout)
            guard canOpen(on: id) else { return false }
            if let deadline, clock.now >= deadline { break }
            guard let scene = reply?["currentProgramSceneName"]?.string, !scene.isEmpty else { break }
            if scene == OBSProtocol.sceneName { return true }
            if deadline == nil { deadline = clock.now.advanced(by: .seconds(1)) }
        }
        lastWarning = .sceneUnconfirmed(OBSProtocol.sceneName)
        return false
    }

    /// OBS caches running applications when the source loads. Asking for its
    /// numeric capture modes rebuilds source properties without exporting the
    /// list of running apps. An empty overlay then restarts the existing capture.
    /// Also done while the owner is already recording or streaming: the source only
    /// carries AI Room's own sound, and the first line waits for this up to `openingLimit`.
    /// Returns false when OBS did not answer in time, so trying again later may help.
    @discardableResult
    private func refreshApplicationAudio(connection id: UUID) async -> Bool {
        let name = OBSProtocol.audioInput
        let input: [String: JSONValue] = ["inputName": .string(name)]
        guard canOpen(on: id), let app = applicationAudioID, !app.isEmpty else { return true }
        do {
            let config = try await client.request("GetInputSettings", input)
            guard canOpen(on: id),
                  config["inputKind"]?.string == OBSProtocol.audioKind,
                  config["inputSettings"]?["type"]?.number == 1,
                  config["inputSettings"]?["application"]?.string == app else { return true }
            let modes = try await client.request("GetInputPropertiesListPropertyItems",
                ["inputName": .string(name), "propertyName": .string("type")])
            guard canOpen(on: id) else { return true }
            guard modes["propertyItems"]?.array?.contains(where: { $0["itemValue"]?.number == 1 }) == true else {
                throw OBSError.unexpected(name)
            }
            try await client.request("SetInputSettings",
                ["inputName": .string(name), "inputSettings": .object([:]), "overlay": .bool(true)])
            guard canOpen(on: id) else { return true }
            if case .inputUpdateFailed(name, _) = lastWarning { lastWarning = openingOverran ? .openingDelayed : nil }
            return true
        } catch OBSError.inputNotFound {
            // The scene need not include an application audio source.
            return true
        } catch {
            guard canOpen(on: id) else { return true }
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
            guard await confirmProgramScene(connection: id) else { return }
            await startOutput(output, connection: id)
        }
    }

    private func startOutput(_ output: Output, connection id: UUID) async {
        guard canOpen(on: id), let eventWriter else { return }
        let attempt = StartAttempt()
        startAttempts[output] = attempt
        outputs[output] = .requested
        updateOutputStatus()
        // Until Start has actually been sent, a stop needs no matching Stop.
        guard canOpen(on: id) else {
            startAttempts.removeValue(forKey: output)
            outputs.removeValue(forKey: output)
            return
        }
        do {
            try await client.startOutput(output, timeout: 10) { reply in
                eventWriter.yield(.startReply(output, attempt.id, reply))
            }
        } catch {
            if connectionID == id, startAttempts[output]?.accepted == false {
                lastWarning = .startPending(output)
            }
        }
    }

    private func receiveStartReply(_ output: Output, attempt: UUID, _ reply: OBSStartReply) {
        guard startAttempts[output]?.id == attempt else { return }
        switch reply {
        case .accepted:
            startAttempts[output]?.accepted = true
            if lastWarning == .startPending(output) { lastWarning = nil }
            if outputs[output] == .awaitingStartReply {
                outputs[output] = .active
                if stopRequested { stopOutputs() }
            }
        case .rejected(let reason):
            outputs.removeValue(forKey: output)
            lifecycles.removeValue(forKey: output)
            startAttempts.removeValue(forKey: output)
            lastWarning = .startRejected(output, reason: reason)
        }
        updateOutputStatus()
    }

    private func receive(_ event: OBSOutputEvent) {
        let output = event.output
        guard let phase = outputs[output], phase != .needsConfirmation else { return }
        if phase != .requested, lifecycles[output] != event.lifecycle {
            outputs[output] = .needsConfirmation
            lifecycles.removeValue(forKey: output)
            updateOutputStatus()
            return
        }
        switch (phase, event.state) {
        case (.requested, .starting):
            guard let lifecycle = event.lifecycle else { return }
            lifecycles[output] = lifecycle
            outputs[output] = .starting
        case (.starting, .started):
            let accepted = startAttempts[output]?.accepted == true
            outputs[output] = accepted ? .active : .awaitingStartReply
            if accepted, stopRequested { stopOutputs() }
        case (.requested, .started):
            // With no STARTING event, this might be a manual output that appeared after our request.
            outputs[output] = .needsConfirmation
        case (.awaitingStartReply, .stopping), (.awaitingStartReply, .stopped):
            outputs[output] = .needsConfirmation
        case (.starting, .stopping) where startAttempts[output]?.accepted != true,
             (.starting, .stopped) where startAttempts[output]?.accepted != true:
            outputs[output] = .needsConfirmation
        case (.starting, .stopping), (.active, .stopping), (.retryable, .stopping), (.stopRequested, .stopping):
            outputs[output] = .stopping
        case (.starting, .stopped), (.active, .stopped), (.retryable, .stopped),
             (.stopRequested, .stopped), (.stopping, .stopped):
            outputs.removeValue(forKey: output)
            lifecycles.removeValue(forKey: output)
            startAttempts.removeValue(forKey: output)
            if stopRequested { confirmedStops.insert(output) }
        default:
            return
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
        let line = OBSProtocol.chatLine(speaker: who, line: text)
        guard !line.isEmpty else { return }
        chat.append(line)
        chat = Array(chat.suffix(40))
        await setText(OBSProtocol.chatInput, OBSProtocol.chat(chat, columns: chatColumns, maxLines: chatRows))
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
        outputs.removeAll()
        lifecycles.removeAll()
        startAttempts.removeAll()
        confirmedStops.removeAll()
        finishShow()
        outputStatus = .confirmed
        lastWarning = nil
    }

    private func stopOutputs(retry: Bool = false) {
        guard stopping == nil, showSettings != nil else { return }
        let inFlight = starting
        stopping = Task { [weak self] in
            await inFlight?.value
            guard let self else { return }
            self.starting = nil
            for output in Output.allCases {
                let phase = self.outputs[output]
                if phase == .active || (retry && phase == .retryable) {
                    await self.stopOutput(output)
                }
            }
            self.stopping = nil
            // An event for another output may have arrived while awaiting the preceding Stop.
            if self.outputs.values.contains(.active) { self.stopOutputs() }
            self.updateOutputStatus()
        }
        updateOutputStatus()
    }

    private func stopOutput(_ output: Output) async {
        guard let id = connectionID, isConnected, let lifecycle = lifecycles[output] else { return }
        do {
            let active: Bool
            do { active = try await status(output) }
            catch OBSError.timedOut {
                guard connectionID == id, outputs[output] == .active || outputs[output] == .retryable else { return }
                active = try await status(output)
            }
            guard connectionID == id, lifecycles[output] == lifecycle,
                  outputs[output] == .active || outputs[output] == .retryable else { return }
            guard active else {
                // An inactive status can describe a transition. Wait for the ordered STOPPED event.
                outputs[output] = .stopping
                return
            }
            outputs[output] = .stopRequested
            try await client.stopOutput(output, lifecycle: lifecycle, timeout: 30)
            if connectionID == id, outputs[output] == .stopRequested { outputs[output] = .stopping }
        } catch {
            guard connectionID == id, let phase = outputs[output],
                  [.active, .stopRequested, .retryable].contains(phase) else { return }
            outputs[output] = .retryable
        }
    }

    private func updateOutputStatus() {
        guard showSettings != nil else { return }
        if stopRequested {
            if stopping != nil {
                stopActions = nil
                outputStatus = .stopping
            } else if !outputs.isEmpty {
                stopActions = isConnected && outputs.values.contains(.retryable) ? .retryOrConfirm : .confirm
                outputStatus = connectionID == nil ? .disconnected : .awaitingStop
                lastWarning = .verifyStopped(Set(outputs.keys))
            } else {
                let stopped = confirmedStops
                outputStatus = stopped.isEmpty ? nil : .stopped(stopped)
                if !stopped.isEmpty { lastWarning = nil }
                finishShow()
            }
        } else if outputs.isEmpty {
            outputStatus = nil
        } else if connectionID == nil {
            outputStatus = .disconnected
        } else {
            let active = Set(outputs.filter { $0.value == .active }.keys)
            outputStatus = active.isEmpty ? .awaitingStart : .active(active)
        }
    }

    private func finishShow() {
        showSettings = nil
        stopActions = nil
        showInProgress = false
    }

    private func setText(_ input: String, _ text: String) async {
        guard let id = connectionID, canOpen(on: id) else { return }
        let sendingFor = showID
        do {
            try await client.request("SetInputSettings", ["inputName": .string(input),
                                                          "inputSettings": .object(["text": .string(text)])])
        } catch {
            guard sendingFor == showID, canOpen(on: id) else { return }
            lastWarning = .inputUpdateFailed(name: input, cause: OBSFailure(error))
        }
    }
}
