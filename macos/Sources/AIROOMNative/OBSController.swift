import Foundation
import AIROOMCore

protocol OBSControlClient: Sendable {
    func connect(port: Int, password: String, timeout: TimeInterval) async throws -> String
    func setOnConnectionLost(_ handler: (@Sendable () -> Void)?) async
    func disconnect() async
    func request(_ type: String, _ data: [String: JSONValue], timeout: TimeInterval) async throws -> JSONValue
}

extension OBSClient: OBSControlClient {}

extension OBSControlClient {
    @discardableResult
    func request(_ type: String, _ data: [String: JSONValue] = [:]) async throws -> JSONValue {
        try await request(type, data, timeout: 10)
    }
}

/// AI Room's side of OBS: builds (or repairs) its own scene, keeps the topic
/// and notes up to date during a show, and starts/stops recording or streaming when the
/// user asked for that. It only touches the scene and inputs named "AI Room …".
@MainActor
final class OBSController: ObservableObject {
    enum Connection: Equatable {
        case off, connecting, connected(version: String), failed(String)
    }

    @Published private(set) var connection: Connection = .off
    @Published private(set) var sceneStatus: String?
    @Published private(set) var lastWarning: String?
    /// What AI Room did with OBS's output this show ("錄影中", "收播時已停止錄影。").
    @Published private(set) var outputStatus: String?
    @Published private(set) var showInProgress = false
    @Published private(set) var canRetryStop = false

    private enum Output: String {
        case record = "Record", stream = "Stream"
        var title: String { self == .record ? "錄影" : "推流" }
    }
    private var startedOutputs: Set<Output> = []
    private var showSettings: OBSSettings?
    private var starting: Task<Void, Never>?
    private var stopping: Task<Void, Never>?
    private var stopRequested = false
    private var unconfirmedStarts: Set<Output> = []
    /// The chat panel: every spoken line, host cut-in and audience comment of this show.
    private var chat: [String] = []
    /// Full-width cells per chat line, from the canvas the scene was built for.
    private var topicColumns = 26.0
    private var chatRows = OBSProtocol.chatRows(height: 1080, fontSize: 26)
    private var chatColumns = OBSProtocol.columns(wrapWidth: OBSProtocol.chatWrapWidth(width: 1920, height: 1080), fontSize: 26)
    private var settings = OBSSettings()
    private let client: any OBSControlClient

    init(client: any OBSControlClient = OBSClient()) { self.client = client }

    var isConnected: Bool { if case .connected = connection { return true } else { return false } }

    func connect(_ settings: OBSSettings) async {
        self.settings = settings
        connection = .connecting
        lastWarning = nil
        do {
            let version = try await client.connect(port: settings.port, password: settings.password, timeout: 8)
            await client.setOnConnectionLost { [weak self] in
                Task { @MainActor in self?.connection = .failed("和 OBS 的連線中斷了。") }
            }
            connection = .connected(version: version)
        } catch {
            connection = .failed(error.localizedDescription)
        }
    }

    func disconnect() async {
        await client.disconnect()
        connection = .off
    }

    /// Makes sure the scene and every AI Room input exist and sit where they belong.
    /// Existing items are moved back into place; nothing else in OBS is changed.
    func buildScene(hosts: [(name: String, vtsPort: Int?)], topic: String) async {
        guard isConnected else { sceneStatus = "請先連上 OBS。"; return }
        sceneStatus = "正在建立場景……"
        do {
            let video = try await client.request("GetVideoSettings")
            let width = video["baseWidth"]?.number ?? 1920, height = video["baseHeight"]?.number ?? 1080
            topicColumns = OBSProtocol.columns(wrapWidth: width * OBSProtocol.stageFraction * 0.85, fontSize: (38 * height / 1080).rounded())
            let scenes = try await client.request("GetSceneList")["scenes"]?.array ?? []
            if !scenes.contains(where: { $0["sceneName"]?.string == OBSProtocol.sceneName }) {
                try await client.request("CreateScene", ["sceneName": .string(OBSProtocol.sceneName)])
            }
            var missing: [String] = []
            for old in OBSProtocol.retiredInputs where (try? await client.request("GetInputSettings", ["inputName": .string(old)])) != nil {
                _ = try? await client.request("RemoveInput", ["inputName": .string(old)])
            }
            let file = try OBSBackground.write(width: Int(width), height: Int(height))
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
                    if listed == nil { missing.append("\(host.name)（\(wanted)）") }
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
            sceneStatus = missing.isEmpty
                ? "場景「\(OBSProtocol.sceneName)」已就緒。"
                : "場景已建立。OBS 還沒看到這些 NDI 畫面，已先填好名稱，出現後會自動接上：\(missing.joined(separator: "、"))。若一直是黑的，請確認那個 VTube Studio 有開 NDI 輸出。"
        } catch {
            sceneStatus = "建立場景失敗：\(error.localizedDescription)"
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

    func showStarted(_ settings: OBSSettings, topic: String) {
        guard settings.enabled, !showInProgress else { return }
        self.settings = settings
        showSettings = settings
        showInProgress = true
        stopRequested = false
        chat = []
        outputStatus = nil
        lastWarning = nil
        unconfirmedStarts.removeAll()
        starting = Task { [weak self] in await self?.startShow(settings, topic: topic) }
    }

    private func startShow(_ settings: OBSSettings, topic: String) async {
        guard !stopRequested else { return }
        if !isConnected { await connect(settings) }
        guard !stopRequested else { return }
        guard isConnected else { lastWarning = "OBS 沒連上，這場直播不會更新 OBS。"; return }
        await setText(OBSProtocol.topicInput, OBSProtocol.wrap(topic, columns: topicColumns))
        guard !stopRequested else { return }
        await setText(OBSProtocol.chatInput, "")
        guard !stopRequested else { return }
        do {
            try await client.request("SetCurrentProgramScene", ["sceneName": .string(OBSProtocol.sceneName)])
        } catch {
            lastWarning = "OBS 裡找不到場景「\(OBSProtocol.sceneName)」，請先按「建立直播場景」。"
        }
        if settings.output.records { await startOutput(.record) }
        if settings.output.streams { await startOutput(.stream) }
        if !stopRequested, !startedOutputs.isEmpty {
            outputStatus = startedOutputs.map { $0.title + "中" }.sorted().joined(separator: "、")
        }
    }

    private func status(_ output: Output) async throws -> Bool {
        guard let active = try await client.request("Get\(output.rawValue)Status")["outputActive"]?.bool else {
            throw OBSError.unexpected(output.rawValue)
        }
        return active
    }

    private func startOutput(_ output: Output) async {
        guard !stopRequested else { return }
        do {
            let active = try await status(output)
            guard !stopRequested, !active else { return }
        } catch {
            lastWarning = "無法確認 OBS 的\(output.title)狀態：\(error.localizedDescription)"
            return
        }
        do {
            try await client.request("Start\(output.rawValue)")
            startedOutputs.insert(output)
        } catch OBSError.requestFailed(_, let reason) {
            lastWarning = "OBS 沒有開始\(output.title)：\(reason)"
        } catch {
            // OBS can start the output before returning a response. It was idle
            // just before our request, so check its state before giving up.
            let startError = error
            do {
                var active = try await status(output)
                if !active {
                    try await Task.sleep(for: .milliseconds(250))
                    active = try await status(output)
                }
                if active { startedOutputs.insert(output) }
                else { lastWarning = "OBS 沒有開始\(output.title)：\(startError.localizedDescription)" }
            } catch {
                unconfirmedStarts.insert(output)
                lastWarning = "OBS 啟動\(output.title)的結果待確認，收播時會再次查詢。"
            }
        }
    }

    /// A host's spoken line, for the chat panel.
    func caption(speaker: String, line: String) async {
        guard showInProgress, !stopRequested, settings.enabled, isConnected else { return }
        await addChat(speaker, line)
    }

    func note(_ who: String, _ text: String) async {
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

    /// Record the stop request immediately, then wait for any already-issued Start.
    func showEnded() {
        guard showSettings != nil, !stopRequested else { return }
        stopRequested = true
        stopOutputs()
    }

    func retryStop() {
        guard canRetryStop else { return }
        stopOutputs()
    }

    /// The user already checked the outputs in OBS. Release the previous
    /// show's tracking only after an explicit acknowledgement.
    func confirmOutputsStopped() {
        guard canRetryStop, stopping == nil else { return }
        startedOutputs.removeAll()
        unconfirmedStarts.removeAll()
        showSettings = nil
        canRetryStop = false
        showInProgress = false
        outputStatus = "已確認 OBS 輸出狀態。"
        lastWarning = nil
    }

    private func stopOutputs() {
        guard stopping == nil, let settings = showSettings else { return }
        canRetryStop = false
        outputStatus = "OBS 收播處理中……"
        let inFlight = starting
        stopping = Task { [weak self] in
            await inFlight?.value
            guard let self else { return }
            await self.finishOutputs(settings)
            self.starting = nil
            self.stopping = nil
            self.canRetryStop = !self.startedOutputs.isEmpty || !self.unconfirmedStarts.isEmpty
            if !self.canRetryStop {
                self.showSettings = nil
                self.showInProgress = false
            }
        }
    }

    private func finishOutputs(_ settings: OBSSettings) async {
        let targets = startedOutputs.union(unconfirmedStarts)
        if !isConnected, !targets.isEmpty { await connect(settings) }
        var stopped: [String] = []
        for output in [Output.stream, .record] where targets.contains(output) {
            do {
                // A start with an unknown response must be reconciled before sending Stop.
                let active = unconfirmedStarts.contains(output)
                    ? try await status(output) : (try? await status(output)) != false
                if active {
                    unconfirmedStarts.remove(output)
                    startedOutputs.insert(output)
                    try await client.request("Stop\(output.rawValue)", [:], timeout: 30)
                }
                startedOutputs.remove(output)
                unconfirmedStarts.remove(output)
                stopped.append(output.title)
            } catch {
                if (try? await status(output)) == false {
                    startedOutputs.remove(output)
                    unconfirmedStarts.remove(output)
                    stopped.append(output.title)
                }
            }
        }
        let pending = startedOutputs.union(unconfirmedStarts).map(\.title).sorted()
        outputStatus = pending.isEmpty
            ? (stopped.isEmpty ? nil : "收播時已停止" + stopped.joined(separator: "、") + "。")
            : "OBS 停止待確認"
        if !pending.isEmpty {
            lastWarning = "請到 OBS 確認" + pending.joined(separator: "、") + "是否已停止。"
        } else if !stopped.isEmpty {
            lastWarning = nil
        }
    }

    private func setText(_ input: String, _ text: String) async {
        do {
            try await client.request("SetInputSettings", ["inputName": .string(input),
                                                          "inputSettings": .object(["text": .string(text)])])
        } catch {
            lastWarning = "OBS 更新「\(input)」失敗：\(error.localizedDescription)"
        }
    }
}
