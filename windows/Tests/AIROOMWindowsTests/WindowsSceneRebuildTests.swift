#if os(Windows)
import AIROOMCore
@testable import AIROOMWindowsStage
import Foundation
import XCTest

/// An OBS catalogue that can change between the initial inspection and a
/// write. It never starts a process, opens a socket or creates a real input.
private actor ScenePeer: OBSControlClient {
    enum Change {
        case none, shareCamera, shareTitle, replaceTitle, replaceLegacyItem, revealCamera, replaceCameraItem, suspend
    }
    enum Extra {
        case none, visible, hidden, grouped, nested, personal, hiddenGroup
    }
    struct Source {
        let kind: String
        var id: Int
        var uuid: String?
    }

    private let camera = OBSProtocol.hostInput("A")
    private let old = OBSProtocol.hostInput("B")
    private var sources: [String: Source]
    private var lost: (@Sendable () -> Void)?
    private let change: Change
    private let extra: Extra
    private var shared: String?
    private var revealed = false
    private(set) var waiting = false
    private(set) var commands = [String]()
    private(set) var changes = [String]()
    private(set) var chat = [String]()
    private(set) var cameras = [String]()

    init(change: Change = .none, extra: Extra = .none, withCamera: Bool = false) {
        self.change = change
        self.extra = extra
        let titleID = change == .replaceLegacyItem ? nil : UUID().uuidString
        sources = [
            OBSProtocol.topicInput: Source(kind: "text_gdiplus_v3", id: 1, uuid: titleID),
            OBSProtocol.chatInput: Source(kind: "text_gdiplus_v3", id: 2, uuid: UUID().uuidString),
            OBSProtocol.backgroundInput: Source(kind: OBSProtocol.imageKind, id: 3, uuid: UUID().uuidString)
        ]
        if withCamera { sources[camera] = Source(kind: OBSProtocol.ndiKind, id: 4, uuid: UUID().uuidString) }
        if extra != .none { sources[old] = Source(kind: OBSProtocol.ndiKind, id: 5, uuid: UUID().uuidString) }
    }

    func release() { waiting = false }
    func drop() { lost?() }
    func setOnConnectionLost(_ handler: (@Sendable () -> Void)?) async { lost = handler }
    func setOnOutputEvent(_ handler: (@Sendable (OBSOutputEvent) -> Void)?) async {}
    func connect(port: Int, password: String, timeout: TimeInterval) async throws -> String { "local fixture" }
    func disconnect() async {}
    func startOutput(_ output: OBSOutputEvent.Output, timeout: TimeInterval,
                     onReply: @escaping @Sendable (OBSStartReply) -> Void) async throws { XCTFail("No output") }
    func stopOutput(_ output: OBSOutputEvent.Output, lifecycle: UUID, timeout: TimeInterval) async throws { XCTFail("No output") }

    private func item(_ name: String) -> JSONValue {
        guard let source = sources[name] else { return .null }
        var entry: [String: JSONValue] = [
            "sourceName": .string(name), "inputKind": .string(source.kind),
            "sceneItemId": .number(Double(source.id)), "sceneItemEnabled": .bool(name != old || extra != .hidden || revealed)
        ]
        if let uuid = source.uuid { entry["sourceUuid"] = .string(uuid) }
        return .object(entry)
    }

    private func items(_ scene: String?) -> [JSONValue] {
        switch scene {
        case OBSProtocol.sceneName:
            var entries = sources.keys.filter { $0 != old }.map(item)
            switch extra {
            case .visible, .hidden: entries.append(item(old))
            case .grouped, .hiddenGroup:
                entries.append(.object(["sourceName": .string("Group"), "isGroup": .bool(true),
                                        "sceneItemEnabled": .bool(extra == .grouped)]))
            case .nested: entries.append(.object(["sourceName": .string("Personal"), "sceneItemEnabled": .bool(true)]))
            default: break
            }
            return entries
        case "Personal":
            if let shared { return [item(shared)] }
            return [.personal, .nested].contains(extra) ? [item(old)] : []
        case "Group": return [item(old)]
        default: return []
        }
    }

    func request(_ type: String, _ data: [String: JSONValue], timeout: TimeInterval) async throws -> JSONValue {
        commands.append(type)
        let name = data["inputName"]?.string ?? sources.first { $0.value.uuid == data["inputUuid"]?.string }?.key ?? ""
        switch type {
        case "GetVersion": return .object(["availableRequests": .array([.string("GetSceneList")])])
        case "GetVideoSettings": return .object(["baseWidth": .number(1280), "baseHeight": .number(720)])
        case "GetSceneList": return .object(["scenes": .array([OBSProtocol.sceneName, "Personal"].map { .object(["sceneName": .string($0)]) })])
        case "GetInputList":
            return .object(["inputs": .array(sources.map { name, source in
                var entry: [String: JSONValue] = ["inputName": .string(name), "inputKind": .string(source.kind)]
                if let uuid = source.uuid { entry["inputUuid"] = .string(uuid) }
                return .object(entry)
            })])
        case "GetSceneItemList", "GetGroupSceneItemList": return .object(["sceneItems": .array(items(data["sceneName"]?.string))])
        case "CreateInput":
            guard sources[name] == nil else { throw OBSError.requestFailed(type, "already exists") }
            let id = sources.count + 10, uuid = UUID().uuidString
            sources[name] = Source(kind: try XCTUnwrap(data["inputKind"]?.string), id: id, uuid: uuid)
            changes.append(name)
            return .object(["sceneItemId": .number(Double(id)), "inputUuid": .string(uuid)])
        case "GetInputPropertiesListPropertyItems":
            switch change {
            case .none, .replaceCameraItem: break
            case .revealCamera: revealed = true
            case .shareCamera: shared = camera
            case .shareTitle: shared = OBSProtocol.topicInput
            case .replaceTitle: sources[OBSProtocol.topicInput]?.uuid = UUID().uuidString
            case .replaceLegacyItem: sources[OBSProtocol.topicInput]?.id = 500
            case .suspend:
                waiting = true
                let limit = ContinuousClock.now + .seconds(5)
                while waiting, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
            }
            return .object(["propertyItems": .array(["", " 2"].map { .object(["itemValue": .string("LOCAL (Live2D Camera NDI5\($0))")]) })])
        case "SetInputSettings":
            changes.append(name.isEmpty ? "<unmatched>" : name)
            guard !name.isEmpty else { throw OBSError.requestFailed(type, "missing input") }
            if name == OBSProtocol.chatInput { chat.append(data["inputSettings"]?["text"]?.string ?? "missing") }
            if let value = data["inputSettings"]?[OBSProtocol.ndiSourceSetting]?.string { cameras.append(value) }
        case "SetSceneItemIndex":
            if change == .replaceCameraItem { sources[camera]?.id = 500 }
        case "SetSceneItemTransform":
            if !sources.values.contains(where: { Double($0.id) == data["sceneItemId"]?.number }) {
                changes.append("<moved a replacement>")
            }
        case "SetCurrentProgramScene": break
        default: XCTFail("Unexpected command \(type)")
        }
        return .object([:])
    }
}

@MainActor
final class WindowsSceneRebuildTests: XCTestCase {
    private let settings = OBSSettings(enabled: true)

    private func director(_ peer: ScenePeer) -> OBSShowDirector {
        var inputs = WindowsStudio.inputs
        inputs.ndiHostName = { "LOCAL" }
        return OBSShowDirector(client: peer, applicationAudioID: nil, sceneInputs: inputs) { _, _ in "synthetic.png" }
    }

    private func wait(_ ready: @escaping () async -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(3)
        while !(await ready()) {
            guard ContinuousClock.now < limit else { XCTFail("timeout"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testRebuildAfterTheShowCannotReuseItsTranscript() async throws {
        let peer = ScenePeer(), obs = director(peer)
        obs.showStarted(settings, topic: "One")
        await obs.waitForOpening()
        await obs.caption(speaker: "A", line: "previous show")
        await obs.note("Viewer", "private comment")
        let first = await peer.chat
        XCTAssertTrue(first.last?.contains("private comment") == true)
        obs.showEnded()
        try await wait { !obs.showInProgress }
        // Toggling chat in stage settings need not disconnect the director.
        await obs.buildScene(hosts: [("Voice", nil)], topic: "Two")
        await obs.disconnect()
        await obs.connect(OBSSettings(enabled: true, notes: false))
        await obs.buildScene(hosts: [("Voice", nil)], topic: "Three")
        let writes = await peer.chat
        XCTAssertEqual(Array(writes.dropFirst(first.count)), ["", ""])
    }

    func testDisconnectAndReconnectionForgetEarlierResults() async throws {
        let peer = ScenePeer(), obs = director(peer)
        await obs.connect(settings)
        await obs.buildScene(hosts: [], topic: "Ready")
        XCTAssertEqual(obs.sceneStatus, .ready(scene: OBSProtocol.sceneName))
        await peer.drop()
        try await wait { !obs.isConnected }
        XCTAssertNil(obs.sceneStatus)
        await obs.connect(settings)
        XCTAssertNil(obs.sceneStatus)
        await obs.buildScene(hosts: [], topic: "New")
        XCTAssertEqual(obs.sceneStatus, .ready(scene: OBSProtocol.sceneName))
        await obs.disconnect()
        XCTAssertNil(obs.sceneStatus)
    }

    func testInterruptedBuildCannotEditOrPublishAResultOnTheReplacementConnection() async throws {
        let peer = ScenePeer(change: .suspend, withCamera: true), obs = director(peer)
        await obs.connect(settings)
        let building = Task { await obs.buildScene(hosts: [("A", 8001)], topic: "Earlier") }
        try await wait { await peer.waiting }
        let before = await peer.commands
        await obs.disconnect()
        await obs.connect(settings)
        await peer.release()
        await building.value
        let after = await peer.commands
        XCTAssertEqual(after, before)
        XCTAssertNil(obs.sceneStatus)
    }

    func testInvalidOrDuplicateCameraMappingStopsBeforeAnyOBSRequest() async {
        for ports in [[7999], [8000], [7999, 8001], [8002, 8002], [65_536], [Int.min], [Int.max]] {
            let peer = ScenePeer(), obs = director(peer)
            await obs.connect(settings)
            await obs.buildScene(hosts: ports.enumerated().map { ("Avatar\($0.offset)", $0.element) }, topic: "Check")
            let commands = await peer.commands
            XCTAssertTrue(commands.isEmpty, "\(ports)")
            XCTAssertEqual(obs.sceneStatus, .failed(.client(.invalidNDIPorts)), "\(ports)")
        }
    }

    func testUnexpectedVisibleCamerasStopRebuildingBeforeAnyEdit() async {
        for extra in [ScenePeer.Extra.visible, .grouped, .nested] {
            for voiceOnly in [true, false] {
                let peer = ScenePeer(extra: extra, withCamera: !voiceOnly), obs = director(peer)
                await obs.connect(settings)
                await obs.buildScene(hosts: [("A", voiceOnly ? nil : 8001)], topic: "Only A")
                let writes = await peer.commands.filter { !$0.hasPrefix("Get") }
                XCTAssertTrue(writes.isEmpty, "\(extra) \(writes)")
                XCTAssertEqual(obs.sceneStatus, .failed(.client(.unexpectedNDIInput(OBSProtocol.hostInput("B")))), "\(extra)")
            }
        }
    }

    func testHiddenAndUnrelatedInputsStayUntouched() async {
        for extra in [ScenePeer.Extra.hidden, .personal, .hiddenGroup] {
            let peer = ScenePeer(extra: extra), obs = director(peer)
            await obs.connect(settings)
            await obs.buildScene(hosts: [("A", nil)], topic: "Voice only")
            let changed = await peer.changes
            XCTAssertFalse(changed.contains(OBSProtocol.hostInput("B")))
            XCTAssertEqual(obs.sceneStatus, .ready(scene: OBSProtocol.sceneName), "\(extra)")
        }
    }

    func testTwoDistinctConfiguredCamerasCanStillBeUpdated() async {
        let peer = ScenePeer(extra: .visible, withCamera: true), obs = director(peer)
        await obs.connect(settings)
        await obs.buildScene(hosts: [("A", 8001), ("B", 8002)], topic: "Two")
        let targets = await peer.cameras
        XCTAssertEqual(targets, ["LOCAL (Live2D Camera NDI5)", "LOCAL (Live2D Camera NDI5 2)"])
        XCTAssertEqual(obs.sceneStatus, .ready(scene: OBSProtocol.sceneName))
    }

    func testSharingACameraDuringDiscoveryBlocksTheGlobalWriteForNewAndExistingInputs() async {
        for exists in [false, true] {
            let peer = ScenePeer(change: .shareCamera, withCamera: exists), obs = director(peer)
            await obs.connect(settings)
            await obs.buildScene(hosts: [("A", 8001)], topic: "Camera")
            let cameras = await peer.cameras
            XCTAssertTrue(cameras.isEmpty, "A global edit would affect the personal scene.")
            if case .failed = obs.sceneStatus { continue }
            XCTFail("Adopted a shared camera")
        }
    }

    func testDelayedTitleWriteRechecksOwnershipAndOriginalIdentity() async {
        for change in [ScenePeer.Change.shareTitle, .replaceTitle, .replaceLegacyItem] {
            let peer = ScenePeer(change: change, withCamera: true), obs = director(peer)
            await obs.connect(settings)
            await obs.buildScene(hosts: [("A", 8001)], topic: "Private title")
            let writes = await peer.changes
            XCTAssertFalse(writes.contains(OBSProtocol.topicInput), "\(change)")
            XCTAssertFalse(writes.contains("<unmatched>"), "A stale UUID was sent in \(change)")
            if case .failed = obs.sceneStatus { continue }
            XCTFail("Declared ready after \(change)")
        }
    }

    func testAnUnexpectedReceiverRevealedDuringDiscoveryStopsTheNextEdit() async {
        let peer = ScenePeer(change: .revealCamera, extra: .hidden, withCamera: true), obs = director(peer)
        await obs.connect(settings)
        await obs.buildScene(hosts: [("A", 8001)], topic: "A only")
        let cameras = await peer.cameras
        XCTAssertTrue(cameras.isEmpty)
        XCTAssertEqual(obs.sceneStatus, .failed(.client(.unexpectedNDIInput(OBSProtocol.hostInput("B")))))
    }

    func testStaleCameraItemIsNotMovedOrEditedAfterTheBackgroundChanges() async {
        let peer = ScenePeer(change: .replaceCameraItem, withCamera: true), obs = director(peer)
        await obs.connect(settings)
        await obs.buildScene(hosts: [("A", 8001)], topic: "Camera")
        let writes = await peer.changes
        XCTAssertEqual(writes, [OBSProtocol.backgroundInput])
        XCTAssertEqual(obs.sceneStatus, .failed(.client(.ambiguousSceneInput(OBSProtocol.hostInput("A")))))
    }
}
#endif
