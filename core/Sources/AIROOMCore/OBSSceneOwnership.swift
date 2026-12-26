#if os(Windows)
import Foundation

/// Input settings in OBS are global. A matching name and kind alone cannot
/// authorize a change. Only one direct reference in the AI Room scene may do so.
@MainActor
struct OBSSceneOwnership {
    struct Input {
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
    let client: any OBSControlClient

    func inspect(_ kinds: [String: String], scenes: [JSONValue]) async throws -> [String: Input] {
        guard let inputs = try await client.request("GetInputList")["inputs"]?.array else {
            throw OBSError.incompleteSceneList
        }
        var expected: [String: String] = [:]
        for name in kinds.keys { expected[OBSSceneNames.key(name)] = name }
        var present: [String: Candidate] = [:]
        for input in inputs {
            guard let name = input["inputName"]?.string, !name.isEmpty else { throw OBSError.incompleteSceneList }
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
            let version = try await client.request("GetVersion")
            guard let requests = version["availableRequests"]?.array, requests.contains(.string("GetSceneList")),
                  requests.allSatisfy({ $0.string != nil }) else { throw OBSError.incompleteSceneList }
            if requests.contains(.string("GetCanvasList")) {
                let result = try await client.request("GetCanvasList")
                guard let canvases = result["canvases"]?.array, canvases.count == 1,
                      case .object = canvases[0] else { throw OBSError.incompleteSceneList }
            }
        }
        var accepted: [String: Input] = [:]
        var groups: Set<String> = []
        var seenScenes: Set<String> = []
        for scene in scenes {
            guard let name = scene["sceneName"]?.string, !name.isEmpty, seenScenes.insert(name).inserted else {
                throw OBSError.incompleteSceneList
            }
            let owned = name == OBSProtocol.sceneName
            if !owned && OBSSceneNames.key(name) == OBSSceneNames.key(OBSProtocol.sceneName) {
                throw OBSError.ambiguousSceneInput(OBSProtocol.sceneName)
            }
            let items = try await list(name, group: false)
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
                accepted[exact] = Input(id: id, uuid: candidate.uuid)
            }
        }
        for missing in present.keys where accepted[missing] == nil {
            throw OBSError.ambiguousSceneInput(missing)
        }
        var inspected: Set<String> = []
        while let group = groups.popFirst() {
            guard inspected.insert(group).inserted else { continue }
            for item in try await list(group, group: true) {
                guard let source = item["sourceName"]?.string, !source.isEmpty else { throw OBSError.incompleteSceneList }
                if source == OBSProtocol.sceneName || expected[OBSSceneNames.key(source)] != nil {
                    throw OBSError.ambiguousSceneInput(source)
                }
                if item["isGroup"]?.bool == true { groups.insert(source) }
            }
        }
        return accepted
    }

    private func list(_ name: String, group: Bool) async throws -> [JSONValue] {
        let command = group ? "GetGroupSceneItemList" : "GetSceneItemList"
        let result = try await client.request(command, ["sceneName": .string(name)])
        guard let items = result["sceneItems"]?.array else { throw OBSError.incompleteSceneList }
        return items
    }
}
#endif
