#if os(Windows)
import AIROOMCore
@testable import AIROOMWindowsStage
import Foundation
import XCTest

/// OBS has a single global input catalogue. A change to an input is visible in
/// every scene that references it. No real sender, scene or image is opened.
private actor Catalogue: OBSControlClient {
    enum Situation: CaseIterable {
        case ours, legacy, foreign, shared, grouped, nested, orphan, wrongKind, alias, duplicate, changed, missingList
        case multipleCanvases, badCanvas, brokenCanvas, brokenVersion
    }
    private(set) var writes: [String] = []
    private(set) var changed: [String] = []
    private(set) var names: [String] = []
    private var situation: Situation
    private let target: String
    private let inputID = "11111111-1111-1111-1111-111111111111"
    private var kind: String {
        if situation == .wrongKind { return "foreign_kind" }
        if target == OBSProtocol.backgroundInput { return OBSProtocol.imageKind }
        if target == OBSProtocol.chatInput || target == OBSProtocol.topicInput { return "text_gdiplus_v3" }
        return OBSProtocol.ndiKind
    }

    init(_ situation: Situation, input: String) {
        self.situation = situation
        target = input
    }

    func connect(port: Int, password: String, timeout: TimeInterval) async throws -> String { "fixture" }
    func disconnect() async {}
    func setOnConnectionLost(_ handler: (@Sendable () -> Void)?) async {}
    func setOnOutputEvent(_ handler: (@Sendable (OBSOutputEvent) -> Void)?) async {}
    func startOutput(_ kind: OBSOutputEvent.Output, timeout: TimeInterval,
                     onReply: @escaping @Sendable (OBSStartReply) -> Void) async throws { XCTFail("No broadcast") }
    func stopOutput(_ kind: OBSOutputEvent.Output, lifecycle: UUID, timeout: TimeInterval) async throws {
        XCTFail("No broadcast")
    }

    func request(_ type: String, _ data: [String: JSONValue], timeout: TimeInterval) async throws -> JSONValue {
        let scene = data["sceneName"]?.string
        let name = data["inputUuid"]?.string == inputID ? target : data["inputName"]?.string
        let own = scene == OBSProtocol.sceneName
        let item: JSONValue = .object(["sceneItemId": .number(42)])
        names.append(type)
        if !type.hasPrefix("Get") { writes.append(type) }
        switch type {
        case "GetVersion":
            if situation == .brokenVersion { return .object(["availableRequests": .array([.number(1)])]) }
            let requests = situation == .legacy ? ["GetSceneList"] : ["GetSceneList", "GetCanvasList"]
            return .object(["availableRequests": .array(requests.map(JSONValue.string))])
        case "GetCanvasList":
            XCTAssertNotEqual(situation, .legacy, "An older OBS must not receive a canvas request.")
            if situation == .badCanvas { return .object([:]) }
            if situation == .brokenCanvas { return .object(["canvases": .array([.null])]) }
            var canvases = [JSONValue.object(["canvasName": .string("Main")])]
            if situation == .multipleCanvases { canvases.append(.object(["canvasName": .string("Other")])) }
            return .object(["canvases": .array(canvases)])
        case "GetVideoSettings":
            return .object(["baseWidth": .number(1280), "baseHeight": .number(720)])
        case "GetSceneList":
            return .object(["scenes": .array([OBSProtocol.sceneName, "Personal"].map { .object(["sceneName": .string($0)]) })])
        case "GetGroupList":
            return .object(["groups": .array(situation == .grouped ? [.string("Cameras")] : [])])
        case "GetInputList":
            guard situation != .missingList else { return .object([:]) }
            var existing: [String: JSONValue] = ["inputName": .string(target), "inputKind": .string(kind)]
            if situation != .legacy { existing["inputUuid"] = .string(inputID) }
            if situation == .alias { existing["inputName"] = .string(target.lowercased()) }
            return .object(["inputs": .array([.object(existing)])])
        case "GetSceneItemList", "GetGroupSceneItemList":
            var items: [JSONValue] = []
            if !own && situation == .grouped && scene == "Personal" {
                items.append(.object(["sourceName": .string("Cameras"), "isGroup": .bool(true)]))
            }
            if !own && situation == .nested {
                items.append(.object(["sourceName": .string(OBSProtocol.sceneName), "isGroup": .bool(false)]))
            }
            let present = own ? ![.foreign, .orphan].contains(situation)
                : [.foreign, .shared].contains(situation) || scene == "Cameras"
            if present {
                var entry: [String: JSONValue] = [
                    "sourceName": .string(target), "inputKind": .string(kind), "sceneItemId": .number(42)
                ]
                if situation != .legacy { entry["sourceUuid"] = .string(situation == .changed ? "other" : inputID) }
                items.append(.object(entry))
                if situation == .duplicate { items.append(.object(entry)) }
            }
            return .object(["sceneItems": .array(items)])
        case "GetInputSettings":
            guard name == target else { throw OBSError.inputNotFound("absent") }
            return .object(["inputKind": .string(kind), "inputSettings": .object([:])])
        case "GetSceneItemId":
            if [.foreign, .orphan].contains(situation) { throw OBSError.requestFailed(type, "absent") }
            return item
        case "GetInputPropertiesListPropertyItems":
            return .object(["propertyItems": .array([.object(["itemValue": .string("TEST (Live2D Camera NDI5)")])])])
        case "CreateInput", "CreateSceneItem": return item
        case "SetInputSettings":
            if name == target {
                changed.append(target)
                if situation == .ours {
                    XCTAssertEqual(data["inputUuid"]?.string, inputID)
                    XCTAssertNil(data["inputName"])
                } else if situation == .legacy {
                    XCTAssertEqual(data["inputName"]?.string, target)
                    XCTAssertNil(data["inputUuid"])
                }
            }
        case "SetSceneItemIndex", "SetSceneItemTransform": break
        default: XCTFail("Unexpected request \(type)")
        }
        return .object([:])
    }
}

@MainActor
final class WindowsSourceTests: XCTestCase {
    private let avatar = OBSProtocol.hostInput("Avatar")

    private func director(_ peer: Catalogue, drawingAllowed: Bool) -> OBSShowDirector {
        var inputs = WindowsStudio.inputs
        inputs.ndiHostName = { "TEST" }
        return OBSShowDirector(client: peer, applicationAudioID: nil, sceneInputs: inputs) { _, _ in
            if !drawingAllowed { XCTFail("An unverified source must stop scene creation before rendering.") }
            return "image.png"
        }
    }

    private func check(_ situation: Catalogue.Situation, name: String) async throws {
        let allowed = situation == .ours || situation == .legacy
        let peer = Catalogue(situation, input: name)
        let obs = director(peer, drawingAllowed: allowed)
        await obs.connect(OBSSettings(enabled: true))
        await obs.buildScene(hosts: [("Avatar", 8001)], topic: "Example")
        await obs.disconnect()
        let changed = await peer.changed, writes = await peer.writes
        if allowed {
            XCTAssertEqual(obs.sceneStatus, .ready(scene: OBSProtocol.sceneName), "\(situation)")
            XCTAssertEqual(changed, [name], "\(situation)")
            XCTAssertFalse(writes.contains("CreateSceneItem"))
        } else {
            XCTAssertTrue(changed.isEmpty, "Overwrote \(name) in \(situation)")
            XCTAssertTrue(writes.isEmpty, "Partial edit in \(situation): \(writes)")
            if case .failed = obs.sceneStatus { return }
            XCTFail("Declared \(situation) ready without verifying ownership")
        }
    }

    func testRebuildPreservesDedicatedInputsWithOrWithoutUUIDs() async throws {
        for situation in [Catalogue.Situation.ours, .legacy] {
            for name in [avatar, OBSProtocol.backgroundInput, OBSProtocol.topicInput, OBSProtocol.chatInput] {
                try await check(situation, name: name)
            }
        }
    }

    func testForeignAndOrphanedInputsCannotBeClaimed() async throws {
        for situation in [Catalogue.Situation.foreign, .orphan] { try await check(situation, name: avatar) }
    }

    func testSharedInputsGroupsAndNestedScenesAreNotModified() async throws {
        for situation in [Catalogue.Situation.shared, .grouped, .nested] {
            try await check(situation, name: avatar)
        }
    }

    func testSharedTitleBackgroundAndChatAreCheckedBeforeTheFirstChange() async throws {
        for name in [OBSProtocol.topicInput, OBSProtocol.chatInput, OBSProtocol.backgroundInput] {
            try await check(.shared, name: name)
        }
    }

    func testAmbiguousMissingOrInconsistentOwnershipNeverAuthorizesRebuild() async throws {
        for situation in [Catalogue.Situation.alias, .duplicate, .wrongKind, .changed, .missingList] {
            try await check(situation, name: avatar)
        }
    }

    func testAdditionalOrUnknownCanvasesDoNotGrantOwnershipFromTheMainCanvasAlone() async throws {
        for situation in [Catalogue.Situation.multipleCanvases, .badCanvas, .brokenCanvas, .brokenVersion] {
            try await check(situation, name: avatar)
        }
    }
}
#endif
