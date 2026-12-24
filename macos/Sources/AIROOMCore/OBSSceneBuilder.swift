import Foundation

/// Builds, or repairs, the one OBS scene that is AI Room's: the background, a source per
/// host, the sound and the two text panels. Nothing else in OBS is changed.
@MainActor
struct OBSSceneBuilder {
    let client: any OBSControlClient
    let panels: OBSTextPanels
    /// Draws the scene's background picture for a canvas size and returns the file's path.
    let writeBackground: (_ width: Int, _ height: Int) throws -> String
    /// NDI names carry this computer's name; asked only when a stream is not listed yet.
    var computerName: () -> String = { ProcessInfo.processInfo.hostName }

    /// Makes sure the scene and every AI Room input exist and sit where they belong.
    /// Existing items are moved back into place. Returns the hosts' streams OBS does not list yet.
    func build(hosts: [(name: String, vtsPort: Int?)], topic: String) async throws -> [OBSSceneStatus.MissingSource] {
        let video = try await client.request("GetVideoSettings")
        let width = video["baseWidth"]?.number ?? 1920, height = video["baseHeight"]?.number ?? 1080
        panels.fitTopic(width: width, height: height)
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
                let source = listed ?? OBSProtocol.localNDIName(stream: wanted, hostName: computerName())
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
                         settings: OBSProtocol.textSettings(panels.topicText(topic),
                                                            size: Int((38 * height / 1080).rounded()),
                                                            wrapWidth: width * OBSProtocol.stageFraction * 0.85),
                         placement: OBSProtocol.topicPlacement(width: width, height: height), overwrite: true)
        let chatSize = (26 * height / 1080).rounded()
        panels.fitChat(width: width, height: height, fontSize: chatSize)
        try await ensure(OBSProtocol.chatInput, kind: OBSProtocol.textKind,
                         settings: OBSProtocol.textSettings(panels.chatText, size: Int(chatSize),
                                                            wrapWidth: OBSProtocol.chatWrapWidth(width: width, height: height),
                                                            outlined: false, color: 0xFFE6EEF5),
                         placement: OBSProtocol.chatPlacement(width: width, height: height), overwrite: true)
        return missing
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
}
