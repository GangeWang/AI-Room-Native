import Foundation

/// The host supplies its own OBS input types. Scene layout, output ownership,
/// timing and the broadcast protocol stay shared across systems.
package struct OBSSceneInputs {
    package typealias Text = (_ text: String, _ size: Int, _ width: Double, _ outline: Bool, _ color: UInt32) -> [String: JSONValue]
    let textKind: String
    let text: Text
    let audio: (kind: String, settings: [String: JSONValue])?
    let reservedHosts: Bool
    let retired: [String]
    #if os(Windows)
    package var ndiHostName: () throws -> String = { ProcessInfo.processInfo.hostName }
    package var checkOwnership = false
    #endif

    package init(textKind: String, text: @escaping Text, audio: (kind: String, settings: [String: JSONValue])? = nil,
                 reservedHosts: Bool = false, retired: [String] = []) {
        self.textKind = textKind
        self.text = text
        self.audio = audio
        self.reservedHosts = reservedHosts
        self.retired = retired
    }

    package static var standard: Self {
        Self(textKind: OBSProtocol.textKind, text: OBSProtocol.textSettings,
             audio: (OBSProtocol.audioKind, ["type": .number(0)]), reservedHosts: true, retired: OBSProtocol.retiredInputs)
    }
}

/// Builds, or repairs, the one OBS scene that is AI Room's: the background, a source per
/// host, the sound and the two text panels. Nothing else in OBS is changed.
@MainActor
struct OBSSceneBuilder {
    let client: any OBSControlClient
    let panels: OBSTextPanels
    /// Draws the scene's background picture for a canvas size and returns the file's path.
    let writeBackground: (_ width: Int, _ height: Int) throws -> String
    let inputs: OBSSceneInputs
    /// NDI names carry this computer's name. Windows also checks listed senders.
    var computerName: () -> String = { ProcessInfo.processInfo.hostName }
    #if os(Windows)
    var current: @MainActor () -> Bool = { true }
    #endif

    /// Makes sure the scene and every AI Room input exist and sit where they belong.
    /// Existing items are moved back into place. Returns the hosts' streams OBS does not list yet.
    func build(hosts: [(name: String, vtsPort: Int?)], topic: String) async throws -> [OBSSceneStatus.MissingSource] {
        let visible = hosts.filter { inputs.reservedHosts || $0.vtsPort != nil }
        #if os(Windows)
        let client = OBSSceneConnection(client: self.client, current: current)
        try OBSSceneNames.check(visible.map(\.name))
        let ports = visible.compactMap(\.vtsPort)
        guard ports.allSatisfy({ (8001...65535).contains($0) }),
              Set(ports.map(OBSProtocol.vtsNDIName)).count == ports.count else { throw OBSError.invalidNDIPorts }
        let machine = try hosts.contains { $0.vtsPort != nil } ? inputs.ndiHostName() : ""
        #endif
        let video = try await client.request("GetVideoSettings")
        let width = video["baseWidth"]?.number ?? 1920, height = video["baseHeight"]?.number ?? 1080
        #if os(Windows)
        // Validate before calculating text rows, allocating a bitmap or sending
        // any changes to a local peer which is not necessarily OBS.
        guard (64...8192).contains(width), (64...8192).contains(height), width * height <= 33_554_432,
              width.rounded() == width, height.rounded() == height else { throw OBSError.unexpected("GetVideoSettings") }
        #endif
        panels.fitTopic(width: width, height: height)
        let list = try await client.request("GetSceneList")["scenes"]?.array
        let scenes = list ?? []
        var editor = OBSSceneEditor(client: client)
        #if os(Windows)
        if inputs.checkOwnership {
            guard let list else { throw OBSError.incompleteSceneList }
            var kinds = [OBSProtocol.backgroundInput: OBSProtocol.imageKind,
                         OBSProtocol.topicInput: inputs.textKind, OBSProtocol.chatInput: inputs.textKind]
            let cameras = Set(visible.map { OBSProtocol.hostInput($0.name) })
            for camera in cameras { kinds[camera] = OBSProtocol.ndiKind }
            let ownership = OBSSceneOwnership(client: self.client, while: current)
            editor.verified = try await ownership.inspect(kinds, scenes: list, cameras: cameras)
        }
        #endif
        if !scenes.contains(where: { $0["sceneName"]?.string == OBSProtocol.sceneName }) {
            try await client.request("CreateScene", ["sceneName": .string(OBSProtocol.sceneName)])
        }
        var missing: [OBSSceneStatus.MissingSource] = []
        #if !os(Windows)
        for old in inputs.retired where (try? await client.request("GetInputSettings", ["inputName": .string(old)])) != nil {
            _ = try? await client.request("RemoveInput", ["inputName": .string(old)])
        }
        #endif
        let file = try writeBackground(Int(width), Int(height))
        let background = try await editor.ensure(OBSProtocol.backgroundInput, kind: OBSProtocol.imageKind,
                                                 settings: ["file": .string(file)], placement: nil, overwrite: true)
        if let background {
            // Always the bottom layer, under the hosts and the text.
            try await client.request("SetSceneItemIndex", ["sceneName": .string(OBSProtocol.sceneName),
                                                           "sceneItemId": .number(background), "sceneItemIndex": .number(0)])
        }
        for (index, host) in visible.enumerated() {
            let input = OBSProtocol.hostInput(host.name)
            var ndi: [String: JSONValue] = [:]
            try await editor.ensure(input, kind: OBSProtocol.ndiKind, settings: [:],
                                    placement: OBSProtocol.hostPlacement(index: index, count: visible.count, width: width, height: height),
                                    overwrite: false)
            if let port = host.vtsPort {
                let wanted = OBSProtocol.vtsNDIName(port: port)
                let items = try await client.request("GetInputPropertiesListPropertyItems",
                                                     ["inputName": .string(input),
                                                      "propertyName": .string(OBSProtocol.ndiSourceSetting)])
                // Not listed yet (DistroAV may not have seen it): name it anyway, it connects when it appears.
                #if os(Windows)
                let local = OBSProtocol.localNDIName(stream: wanted, hostName: machine)
                let suffix = " (\(wanted))"
                // DistroAV can list another machine's identically named VTS output first.
                // Compare the complete computer label without relaxing the stream or port.
                let listed = (items["propertyItems"]?.array ?? []).lazy.compactMap { item -> String? in
                    guard item["itemEnabled"]?.bool != false else { return nil }
                    return (item["itemValue"] ?? item["itemName"])?.string
                }.first { name in
                    name.hasSuffix(suffix) && name.dropLast(suffix.count).uppercased() + suffix == local
                }
                let source = listed ?? local
                #else
                let names = (items["propertyItems"]?.array ?? []).compactMap { $0["itemValue"]?.string ?? $0["itemName"]?.string }
                let listed = OBSProtocol.ndiSource(for: wanted, among: names)
                let source = listed ?? OBSProtocol.localNDIName(stream: wanted, hostName: computerName())
                #endif
                if listed == nil { missing.append(.init(host: host.name, stream: wanted)) }
                ndi[OBSProtocol.ndiSourceSetting] = .string(source)
                ndi[OBSProtocol.ndiSyncSetting] = .number(OBSProtocol.ndiSyncNetwork)
                try await editor.update(input, settings: ndi)
            }
        }
        if let audio = inputs.audio {
            try await editor.ensure(OBSProtocol.audioInput, kind: audio.kind,
                                    settings: audio.settings, placement: nil, overwrite: false)
        }
        try await editor.ensure(OBSProtocol.topicInput, kind: inputs.textKind,
                                settings: inputs.text(panels.topicText(topic), Int((38 * height / 1080).rounded()),
                                                      width * OBSProtocol.stageFraction * 0.85, true, 0xFFFFFFFF),
                                placement: OBSProtocol.topicPlacement(width: width, height: height), overwrite: true)
        let chatSize = (26 * height / 1080).rounded()
        panels.fitChat(width: width, height: height, fontSize: chatSize)
        try await editor.ensure(OBSProtocol.chatInput, kind: inputs.textKind,
                                settings: inputs.text(panels.chatText, Int(chatSize),
                                                      OBSProtocol.chatWrapWidth(width: width, height: height), false, 0xFFE6EEF5),
                                placement: OBSProtocol.chatPlacement(width: width, height: height), overwrite: true)
        return missing
    }
}

#if os(Windows)
/// The client can reconnect while a request is suspended. A build may only
/// use replies and send subsequent commands on its original connection.
@MainActor
private struct OBSSceneConnection {
    let client: any OBSControlClient
    let current: @MainActor () -> Bool

    @discardableResult
    func request(_ type: String, _ data: [String: JSONValue] = [:]) async throws -> JSONValue {
        guard current(), !Task.isCancelled else { throw CancellationError() }
        let reply = try await client.request(type, data)
        guard current(), !Task.isCancelled else { throw CancellationError() }
        return reply
    }
}
#endif

/// One build, one set of inspected sources. A concurrently added name may
/// make CreateInput fail, but can never be adopted by a second lookup.
@MainActor
private struct OBSSceneEditor {
    #if os(Windows)
    let client: OBSSceneConnection
    var verified: [String: OBSSceneOwnership.Input]?
    #else
    let client: any OBSControlClient
    #endif

    func update(_ name: String, settings: [String: JSONValue]) async throws {
        var reference = ["inputName": JSONValue.string(name)]
        #if os(Windows)
        if let verified {
            guard let source = verified[name] else { throw OBSError.ambiguousSceneInput(name) }
            reference = source.selector(name: name)
        }
        #endif
        reference["inputSettings"] = .object(settings)
        try await client.request("SetInputSettings", reference)
    }

    private func exists(_ name: String, kind: String) async throws -> Bool {
        #if os(Windows)
        if let verified { return verified[name] != nil }
        #endif
        let existing = try? await client.request("GetInputSettings", ["inputName": .string(name)])
        guard existing != nil else { return false }
        #if os(Windows)
        if let actual = existing?["inputKind"]?.string, actual != kind {
            throw OBSError.unexpected("GetInputSettings: \(name) (\(actual))")
        }
        #endif
        return true
    }

    private func existingItem(_ name: String) async throws -> Double? {
        #if os(Windows)
        if let verified { return verified[name]?.id }
        #endif
        let data: [String: JSONValue] = ["sceneName": .string(OBSProtocol.sceneName), "sourceName": .string(name)]
        if let id = try? await client.request("GetSceneItemId", data)["sceneItemId"]?.number { return id }
        return try await client.request("CreateSceneItem", data)["sceneItemId"]?.number
    }

    /// Creates an input in AI Room's scene if needed; puts it back in place.
    /// `overwrite` rewrites its settings (text styling); otherwise only a new input gets them.
    @discardableResult
    mutating func ensure(_ name: String, kind: String, settings: [String: JSONValue],
                         placement: OBSProtocol.Placement?, overwrite: Bool) async throws -> Double? {
        var itemID: Double?
        if try await exists(name, kind: kind) {
            if overwrite, !settings.isEmpty {
                try await update(name, settings: settings)
            }
            itemID = try await existingItem(name)
        } else {
            let created = try await client.request("CreateInput", [
                "sceneName": .string(OBSProtocol.sceneName), "inputName": .string(name),
                "inputKind": .string(kind), "inputSettings": .object(settings), "sceneItemEnabled": .bool(true)
            ])
            itemID = created["sceneItemId"]?.number
            #if os(Windows)
            if verified != nil {
                let uuid = created["inputUuid"]?.string
                guard let itemID, UInt32(exactly: itemID) != nil,
                      created["inputUuid"] == nil || uuid.flatMap(UUID.init(uuidString:)) != nil else {
                    throw OBSError.incompleteSceneList
                }
                verified?[name] = .init(id: itemID, uuid: uuid)
            }
            #endif
        }
        if let itemID, let placement {
            try await client.request("SetSceneItemTransform", ["sceneName": .string(OBSProtocol.sceneName),
                                                               "sceneItemId": .number(itemID),
                                                               "sceneItemTransform": OBSProtocol.transform(placement)])
        }
        return itemID
    }
}
