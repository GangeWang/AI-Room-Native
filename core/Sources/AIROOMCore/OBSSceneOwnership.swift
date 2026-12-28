#if os(Windows)
import Foundation

/// The client can reconnect while a request is suspended. A build may only
/// use replies and send subsequent commands on its original connection.
@MainActor
struct OBSSceneConnection {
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

/// Input settings in OBS are global. A matching name and kind alone cannot
/// authorize a change. Only one direct reference in the AI Room scene may do so.
@MainActor
struct OBSSceneOwnership {
    struct Input: Equatable {
        let kind: String
        let id: Double
        let uuid: String?
        func selector(name: String) -> [String: JSONValue] {
            if let uuid { return ["inputUuid": .string(uuid)] }
            return ["inputName": .string(name)]
        }
    }
    private struct Candidate {
        let kind: String
        let uuid: String?
    }
    let connection: OBSSceneConnection

    /// A show can start without building the scene. The operator may also
    /// share a source between two lines, even when it still has the same UUID.
    func panel(_ name: String, kind: String) async throws -> [String: JSONValue] {
        guard let input = try await source(name, kind: kind, cameras: nil) else { throw OBSError.missingTextInput(name) }
        return input.selector(name: name)
    }

    /// A UUID still identifies an input shared during a suspended rebuild.
    /// Recheck both sole ownership and the original scene item before editing.
    func recheck(_ name: String, expected: Input, cameras: Set<String>) async throws {
        guard try await source(name, kind: expected.kind, cameras: cameras) == expected else {
            throw OBSError.ambiguousSceneInput(name)
        }
    }

    private func source(_ name: String, kind: String, cameras: Set<String>?) async throws -> Input? {
        guard let scenes = try await connection.request("GetSceneList")["scenes"]?.array else {
            throw OBSError.incompleteSceneList
        }
        return try await inspect([name: kind], scenes: scenes, cameras: cameras)[name]
    }

    func inspect(_ kinds: [String: String], scenes: [JSONValue],
                 cameras: Set<String>? = nil) async throws -> [String: Input] {
        guard let inputs = try await connection.request("GetInputList")["inputs"]?.array else {
            throw OBSError.incompleteSceneList
        }
        var expected: [String: String] = [:]
        for name in kinds.keys { expected[OBSSceneNames.key(name)] = name }
        var present: [String: Candidate] = [:]
        var receivers: Set<String> = []
        for input in inputs {
            guard let name = input["inputName"]?.string, !name.isEmpty else { throw OBSError.incompleteSceneList }
            if cameras != nil, input["inputKind"]?.string == OBSProtocol.ndiKind { receivers.insert(name) }
            guard let exact = expected[OBSSceneNames.key(name)] else { continue }
            guard exact.utf8.elementsEqual(name.utf8), present[exact] == nil,
                  let kind = input["inputKind"]?.string, kind == kinds[exact] else {
                throw OBSError.ambiguousSceneInput(exact)
            }
            let uuid = input["inputUuid"]?.string
            guard input["inputUuid"] == nil || uuid.flatMap(UUID.init(uuidString:)) != nil else {
                throw OBSError.ambiguousSceneInput(exact)
            }
            present[name] = Candidate(kind: kind, uuid: uuid)
        }
        // Since obs-websocket 5.7 GetSceneList covers one canvas. Its items
        // alone cannot authorize edits to sources shared across canvases.
        if !present.isEmpty || scenes.contains(where: { $0["sceneName"]?.string == OBSProtocol.sceneName }) {
            let version = try await connection.request("GetVersion")
            guard let requests = version["availableRequests"]?.array, requests.contains(.string("GetSceneList")),
                  requests.allSatisfy({ $0.string != nil }) else { throw OBSError.incompleteSceneList }
            if requests.contains(.string("GetCanvasList")) {
                let result = try await connection.request("GetCanvasList")
                guard let canvases = result["canvases"]?.array, canvases.count == 1,
                      case .object = canvases[0] else { throw OBSError.incompleteSceneList }
            }
        }
        var accepted: [String: Input] = [:]
        var groups: Set<String> = []
        var seenScenes: Set<String> = []
        var contents: [String: [JSONValue]] = [:]
        for scene in scenes {
            guard let name = scene["sceneName"]?.string, !name.isEmpty, seenScenes.insert(name).inserted else {
                throw OBSError.incompleteSceneList
            }
            let owned = name == OBSProtocol.sceneName
            if !owned && OBSSceneNames.key(name) == OBSSceneNames.key(OBSProtocol.sceneName) {
                throw OBSError.ambiguousSceneInput(OBSProtocol.sceneName)
            }
            let items = try await list(name, group: false)
            if cameras != nil { contents[name] = items }
            for item in items {
                guard let source = item["sourceName"]?.string, !source.isEmpty else { throw OBSError.incompleteSceneList }
                if source == OBSProtocol.sceneName { throw OBSError.ambiguousSceneInput(source) }
                if item["isGroup"]?.bool == true { groups.insert(source) }
                guard let exact = expected[OBSSceneNames.key(source)] else { continue }
                guard owned, exact.utf8.elementsEqual(source.utf8), accepted[exact] == nil,
                      let candidate = present[exact], candidate.kind == item["inputKind"]?.string,
                      item["sourceUuid"] == nil || item["sourceUuid"]?.string != nil,
                      candidate.uuid == item["sourceUuid"]?.string,
                      let id = item["sceneItemId"]?.number, UInt32(exactly: id) != nil else {
                    throw OBSError.ambiguousSceneInput(exact)
                }
                accepted[exact] = Input(kind: candidate.kind, id: id, uuid: candidate.uuid)
            }
        }
        for missing in present.keys where accepted[missing] == nil {
            throw OBSError.ambiguousSceneInput(missing)
        }
        var inspected: Set<String> = []
        while let group = groups.popFirst() {
            guard inspected.insert(group).inserted else { continue }
            let items = try await list(group, group: true)
            if cameras != nil { contents[group] = items }
            for item in items {
                guard let source = item["sourceName"]?.string, !source.isEmpty else { throw OBSError.incompleteSceneList }
                if source == OBSProtocol.sceneName || expected[OBSSceneNames.key(source)] != nil {
                    throw OBSError.ambiguousSceneInput(source)
                }
                if item["isGroup"]?.bool == true { groups.insert(source) }
            }
        }
        if let cameras { try checkVisibility(contents, receivers: receivers, cameras: cameras) }
        return accepted
    }

    /// Reuse the ownership scan. Only enabled paths from our scene can put an
    /// old camera on air. A hidden group or an independent scene is harmless.
    private func checkVisibility(_ contents: [String: [JSONValue]], receivers: Set<String>, cameras: Set<String>) throws {
        var pending = [OBSProtocol.sceneName]
        var visited: Set<String> = []
        while let name = pending.popLast() {
            guard visited.insert(name).inserted else { continue }
            for item in contents[name] ?? [] where item["sceneItemEnabled"]?.bool != false {
                guard let source = item["sourceName"]?.string else { throw OBSError.incompleteSceneList }
                if !cameras.contains(source), receivers.contains(source) || item["inputKind"]?.string == OBSProtocol.ndiKind {
                    throw OBSError.unexpectedNDIInput(source)
                }
                if contents[source] != nil { pending.append(source) }
            }
        }
    }

    private func list(_ name: String, group: Bool) async throws -> [JSONValue] {
        let command = group ? "GetGroupSceneItemList" : "GetSceneItemList"
        let result = try await connection.request(command, ["sceneName": .string(name)])
        guard let items = result["sceneItems"]?.array else { throw OBSError.incompleteSceneList }
        return items
    }
}
#endif
