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
    private var created: [(name: String, kind: String, id: Double)] = []
    private var situation: Situation
    private let legacy: Bool
    private let companion: String?
    private let companionID = "22222222-2222-2222-2222-222222222222"
    private(set) var companionUpdates = 0
    private(set) var texts: [String] = []
    private(set) var checking = false
    private var paused = false
    private let target: String
    private let inputID = "11111111-1111-1111-1111-111111111111"
    private var kind: String {
        if situation == .wrongKind { return "foreign_kind" }
        if target == OBSProtocol.backgroundInput { return OBSProtocol.imageKind }
        if target == OBSProtocol.chatInput || target == OBSProtocol.topicInput { return "text_gdiplus_v3" }
        return OBSProtocol.ndiKind
    }

    init(_ situation: Situation, input: String, includeBothPanels: Bool = false) {
        self.situation = situation
        legacy = situation == .legacy
        companion = includeBothPanels ? (input == OBSProtocol.topicInput ? OBSProtocol.chatInput : OBSProtocol.topicInput) : nil
        target = input
    }

    func share(_ shared: Bool) { situation = shared ? .shared : (legacy ? .legacy : .ours) }
    func pauseList(_ pause: Bool) { paused = pause }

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
        let uuid = data["inputUuid"]?.string
        let name = uuid == inputID ? target : (uuid == companionID ? companion : data["inputName"]?.string)
        let own = scene == OBSProtocol.sceneName
        let item: JSONValue = .object(["sceneItemId": .number(42)])
        names.append(type)
        if !type.hasPrefix("Get") { writes.append(type) }
        switch type {
        case "GetVersion":
            if situation == .brokenVersion { return .object(["availableRequests": .array([.number(1)])]) }
            let requests = legacy ? ["GetSceneList"] : ["GetSceneList", "GetCanvasList"]
            return .object(["availableRequests": .array(requests.map(JSONValue.string))])
        case "GetCanvasList":
            XCTAssertFalse(legacy, "An older OBS must not receive a canvas request.")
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
            if !legacy { existing["inputUuid"] = .string(inputID) }
            if situation == .alias { existing["inputName"] = .string(target.lowercased()) }
            var catalogue = [JSONValue.object(existing)]
            if let companion {
                var other: [String: JSONValue] = ["inputName": .string(companion), "inputKind": .string("text_gdiplus_v3")]
                if !legacy { other["inputUuid"] = .string(companionID) }
                catalogue.append(.object(other))
            }
            for entry in created {
                catalogue.append(.object(["inputName": .string(entry.name), "inputKind": .string(entry.kind)]))
            }
            return .object(["inputs": .array(catalogue)])
        case "GetSceneItemList", "GetGroupSceneItemList":
            if paused && !checking && scene == "Personal" {
                checking = true
                let until = ContinuousClock.now + .seconds(3)
                while paused && ContinuousClock.now < until { try await Task.sleep(for: .milliseconds(5)) }
                checking = false
            }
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
                if !legacy { entry["sourceUuid"] = .string(situation == .changed ? "other" : inputID) }
                items.append(.object(entry))
                if situation == .duplicate { items.append(.object(entry)) }
            }
            if own, let companion {
                var other: [String: JSONValue] = [
                    "sourceName": .string(companion), "inputKind": .string("text_gdiplus_v3"), "sceneItemId": .number(47)
                ]
                if !legacy { other["sourceUuid"] = .string(companionID) }
                items.append(.object(other))
            }
            if own {
                for entry in created {
                    items.append(.object(["sourceName": .string(entry.name), "inputKind": .string(entry.kind),
                                          "sceneItemId": .number(entry.id), "sceneItemEnabled": .bool(true)]))
                }
            }
            return .object(["sceneItems": .array(items)])
        case "SetCurrentProgramScene": break
        case "GetCurrentProgramScene": return .object(["currentProgramSceneName": .string(OBSProtocol.sceneName)])
        case "GetInputSettings":
            guard name == target else { throw OBSError.inputNotFound("absent") }
            return .object(["inputKind": .string(kind), "inputSettings": .object([:])])
        case "GetSceneItemId":
            if [.foreign, .orphan].contains(situation) { throw OBSError.requestFailed(type, "absent") }
            return item
        case "GetInputPropertiesListPropertyItems":
            return .object(["propertyItems": .array([.object(["itemValue": .string("TEST (Live2D Camera NDI5)")])])])
        case "CreateInput":
            let id = Double(100 + created.count)
            created.append((try XCTUnwrap(name), try XCTUnwrap(data["inputKind"]?.string), id))
            return .object(["sceneItemId": .number(id)])
        case "CreateSceneItem": return item
        case "SetInputSettings":
            if let companion, name == companion { companionUpdates += 1 }
            if name == target, let text = data["inputSettings"]?["text"]?.string { texts.append(text) }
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
        let status = obs.sceneStatus
        await obs.disconnect()
        XCTAssertNil(obs.sceneStatus)
        let changed = await peer.changed, writes = await peer.writes
        if allowed {
            XCTAssertEqual(status, .ready(scene: OBSProtocol.sceneName), "\(situation)")
            XCTAssertEqual(changed, [name], "\(situation)")
            XCTAssertFalse(writes.contains("CreateSceneItem"))
        } else {
            XCTAssertTrue(changed.isEmpty, "Overwrote \(name) in \(situation)")
            XCTAssertTrue(writes.isEmpty, "Partial edit in \(situation): \(writes)")
            if case .failed = status { return }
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

    func testOpeningWithoutABuildSkipsOnlyTheSharedTextPanel() async throws {
        for name in [OBSProtocol.topicInput, OBSProtocol.chatInput] {
            let peer = Catalogue(.shared, input: name, includeBothPanels: true)
            let obs = director(peer, drawingAllowed: false)
            obs.showStarted(OBSSettings(enabled: true), topic: "Synthetic")
            await obs.waitForOpening()
            let writes = await peer.changed, companion = await peer.companionUpdates
            XCTAssertTrue(writes.isEmpty)
            XCTAssertEqual(companion, 1, "The other panel belongs only to this scene.")
            XCTAssertEqual(obs.lastWarning, .inputUpdateFailed(name: name, cause: .client(.ambiguousSceneInput(name))))
            obs.showEnded()
            await obs.disconnect()
        }
    }

    func testEveryCaptionRechecksAReassignedSourceWithAndWithoutUUIDs() async throws {
        for situation in [Catalogue.Situation.ours, .legacy] {
            let name = OBSProtocol.chatInput
            let peer = Catalogue(situation, input: name, includeBothPanels: true)
            let obs = director(peer, drawingAllowed: false)
            obs.showStarted(OBSSettings(enabled: true), topic: "Synthetic")
            await obs.waitForOpening()
            let initial = await peer.changed
            XCTAssertEqual(initial, [name])
            await peer.share(true)
            await obs.caption(speaker: "Avatar", line: "Do not write to the shared source")
            await obs.note("Host", "Nothing to update here")
            let shared = await peer.changed
            XCTAssertEqual(shared, [name])
            XCTAssertEqual(obs.lastWarning, .inputUpdateFailed(name: name, cause: .client(.ambiguousSceneInput(name))))
            await peer.share(false)
            await obs.caption(speaker: "Avatar", line: "The source is ours again")
            let recovered = await peer.changed
            XCTAssertEqual(recovered, [name, name])
            XCTAssertNil(obs.lastWarning)
            obs.showEnded()
            await obs.disconnect()
        }
    }

    func testALateCheckCannotOverwriteANewerCaption() async throws {
        let peer = Catalogue(.ours, input: OBSProtocol.chatInput, includeBothPanels: true)
        let obs = director(peer, drawingAllowed: false)
        obs.showStarted(OBSSettings(enabled: true), topic: "Pending")
        await obs.waitForOpening()
        await peer.pauseList(true)
        let first = Task { await obs.caption(speaker: "Avatar", line: "First") }
        for _ in 0..<200 {
            if await peer.checking { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let paused = await peer.checking
        XCTAssertTrue(paused)
        await obs.note("Host", "Second")
        await peer.pauseList(false)
        await first.value
        let texts = await peer.texts
        XCTAssertEqual(texts.count, 2, "Only the empty panel and most recent transcript are written.")
        XCTAssertTrue(texts.last?.contains("Second") == true)
        obs.showEnded()
        await obs.disconnect()
    }

    func testStoppingDuringOwnershipReadPreventsTheLastWrite() async throws {
        let peer = Catalogue(.ours, input: OBSProtocol.topicInput, includeBothPanels: true)
        let obs = director(peer, drawingAllowed: false)
        await peer.pauseList(true)
        obs.showStarted(OBSSettings(enabled: true), topic: "Pending")
        for _ in 0..<200 {
            if await peer.checking { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let waited = await peer.checking
        XCTAssertTrue(waited)
        obs.showEnded()
        await peer.pauseList(false)
        await obs.waitForOpening()
        let changed = await peer.changed
        XCTAssertTrue(changed.isEmpty)
        await obs.disconnect()
    }

    func testNotesOffNeverSendsDialogueAndKeepsTheTitleWorking() async throws {
        let peer = Catalogue(.ours, input: OBSProtocol.chatInput, includeBothPanels: true)
        let obs = director(peer, drawingAllowed: false)
        obs.showStarted(OBSSettings(enabled: true, notes: false), topic: "Title remains active")
        await obs.waitForOpening()
        await obs.caption(speaker: "Avatar", line: "Never show this")
        await obs.note("Host", "No updates")
        let texts = await peer.texts, titleWrites = await peer.companionUpdates
        XCTAssertEqual(titleWrites, 1)
        XCTAssertTrue(texts.allSatisfy(\.isEmpty), "The initial clear must not include any conversation.")
        XCTAssertNil(obs.lastWarning)
        obs.showEnded()
        await obs.disconnect()
    }
}
#endif
