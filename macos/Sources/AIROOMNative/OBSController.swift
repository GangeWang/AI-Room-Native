import Foundation
import AIROOMCore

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
    /// What AI Room itself started for the current show, so it never stops a stream
    /// or recording the user started.
    private var startedStream = false
    private var startedRecord = false
    /// The chat panel: every spoken line, host cut-in and audience comment of this show.
    private var chat: [String] = []
    /// Full-width cells per chat line, from the canvas the scene was built for.
    private var topicColumns = 26.0
    private var chatRows = OBSProtocol.chatRows(height: 1080, fontSize: 26)
    private var chatColumns = OBSProtocol.columns(wrapWidth: OBSProtocol.chatWrapWidth(width: 1920, height: 1080), fontSize: 26)
    private var settings = OBSSettings()
    private var client = OBSClient()

    var isConnected: Bool { if case .connected = connection { return true } else { return false } }

    func connect(_ settings: OBSSettings) async {
        self.settings = settings
        connection = .connecting
        lastWarning = nil
        do {
            let version = try await client.connect(port: settings.port, password: settings.password)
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

    func showStarted(_ settings: OBSSettings, topic: String) async {
        self.settings = settings
        chat = []
        outputStatus = nil
        startedStream = false; startedRecord = false
        OBSLog.note("showStarted enabled=\(settings.enabled) output=\(settings.output.rawValue) connected=\(isConnected)")
        guard settings.enabled else { return }
        if !isConnected { await connect(settings) }
        guard isConnected else { lastWarning = "OBS 沒連上，這場直播不會更新 OBS。"; return }
        await setText(OBSProtocol.topicInput, OBSProtocol.wrap(topic, columns: topicColumns))
        await setText(OBSProtocol.chatInput, "")
        do {
            try await client.request("SetCurrentProgramScene", ["sceneName": .string(OBSProtocol.sceneName)])
        } catch {
            lastWarning = "OBS 裡找不到場景「\(OBSProtocol.sceneName)」，請先按「建立直播場景」。"
        }
        if settings.output.records {
            let active = (try? await client.request("GetRecordStatus"))?["outputActive"]?.bool ?? false
            if !active {
                do { try await client.request("StartRecord"); startedRecord = true }
                catch {
                    // The reply can be late while the file opens; ask again before giving up.
                    startedRecord = (try? await client.request("GetRecordStatus"))?["outputActive"]?.bool ?? false
                    if !startedRecord { lastWarning = "OBS 沒有開始錄影：\(error.localizedDescription)" }
                }
            }
        }
        if settings.output.streams {
            let active = (try? await client.request("GetStreamStatus"))?["outputActive"]?.bool ?? false
            if !active {
                do { try await client.request("StartStream"); startedStream = true }
                catch {
                    startedStream = (try? await client.request("GetStreamStatus"))?["outputActive"]?.bool ?? false
                    if !startedStream { lastWarning = "OBS 沒有開始推流：\(error.localizedDescription)" }
                }
            }
        }
        OBSLog.note("showStarted done startedRecord=\(startedRecord) startedStream=\(startedStream)")
        if startedRecord || startedStream {
            outputStatus = [startedStream ? "推流中" : nil, startedRecord ? "錄影中" : nil].compactMap { $0 }.joined(separator: "、")
        }
    }

    /// A host's spoken line, for the chat panel.
    func caption(speaker: String, line: String) async {
        guard settings.enabled, isConnected else { return }
        await addChat(speaker, line)
    }

    func note(_ who: String, _ text: String) async {
        guard settings.enabled, isConnected else { return }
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

    /// Stops only what AI Room started. The chat stays up as the show's last frame.
    func showEnded() async {
        OBSLog.note("showEnded startedRecord=\(startedRecord) startedStream=\(startedStream) connected=\(isConnected)")
        guard startedStream || startedRecord else { return }
        if !isConnected { await connect(settings) }
        var stopped: [String] = [], failed: [String] = []
        if startedStream {
            do { try await client.request("StopStream", timeout: 30); stopped.append("推流") }
            catch { failed.append("推流（\(error.localizedDescription)）") }
            startedStream = false
        }
        if startedRecord {
            // StopRecord answers once the file is closed, which can take a moment.
            do { try await client.request("StopRecord", timeout: 30); stopped.append("錄影") }
            catch { failed.append("錄影（\(error.localizedDescription)）") }
            startedRecord = false
        }
        outputStatus = stopped.isEmpty ? nil : "收播時已停止" + stopped.joined(separator: "、") + "。"
        if !failed.isEmpty { lastWarning = "收播時沒能停止 OBS 的" + failed.joined(separator: "、") + "，請到 OBS 手動停止。" }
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
