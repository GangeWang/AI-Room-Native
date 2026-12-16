import XCTest
@testable import AIROOMCore

/// The App's OBS tests (RecoveryTests, LiveStoreTests) cover the show's output handling through
/// the SwiftUI wrapper. These check what the director promises to any front end on its own.
final class OBSShowDirectorTests: XCTestCase {
    /// Answers every request like an OBS with an empty scene list and no AI Room inputs yet.
    private actor EmptyOBS: OBSControlClient {
        private(set) var requests: [String] = []
        func connect(port: Int, password: String, timeout: TimeInterval) async throws -> String { "31.0.0" }
        func setOnConnectionLost(_ handler: (@Sendable () -> Void)?) async {}
        func setOnOutputEvent(_ handler: (@Sendable (OBSOutputEvent) -> Void)?) async {}
        func disconnect() async {}
        func request(_ type: String, _ data: [String: JSONValue], timeout: TimeInterval) async throws -> JSONValue {
            requests.append(type)
            switch type {
            case "GetVideoSettings": return .object(["baseWidth": .number(1280), "baseHeight": .number(720)])
            case "GetSceneList": return .object(["scenes": .array([])])
            case "GetInputSettings": throw OBSError.requestFailed(type, "No source was found")
            default: return .object(["sceneItemId": .number(1)])
            }
        }
        func startOutput(_ output: OBSOutputEvent.Output, timeout: TimeInterval,
                         onReply: @escaping @Sendable (OBSStartReply) -> Void) async throws {}
        func stopOutput(_ output: OBSOutputEvent.Output, lifecycle: UUID, timeout: TimeInterval) async throws {}
    }

    @MainActor
    func testChangesAreReportedAfterTheyHappen() async {
        let director = OBSShowDirector(client: EmptyOBS(), writeBackground: { _, _ in "/tmp/bg.png" })
        var seen: [OBSShowDirector.Connection] = []
        director.onChange = { seen.append(director.connection) }
        await director.connect(OBSSettings(enabled: true))
        XCTAssertEqual(seen.first, .connecting, "the callback already sees the new value")
        XCTAssertEqual(seen.last, .connected(version: "31.0.0"))
        XCTAssertTrue(director.isConnected)
    }

    @MainActor
    func testMissingSourcesKeepHostAndStreamInParticipantOrder() async {
        let director = OBSShowDirector(client: EmptyOBS(), writeBackground: { _, _ in "/tmp/bg.png" })
        await director.connect(OBSSettings(enabled: true))
        var scenes: [OBSSceneStatus] = []
        director.onChange = { [weak director] in
            if let scene = director?.snapshot.scene { scenes.append(scene) }
        }
        await director.buildScene(hosts: [("Zed", 8002), ("voice only", nil), ("Ada", 8001)], topic: "Tea")
        let absent: [OBSSceneStatus.MissingSource] = [
            .init(host: "Zed", stream: OBSProtocol.vtsNDIName(port: 8002)),
            .init(host: "Ada", stream: OBSProtocol.vtsNDIName(port: 8001))
        ]
        XCTAssertEqual(scenes, [.building, .missingSources(absent)])
        XCTAssertEqual(director.sceneStatus, .missingSources(absent))
        XCTAssertNil(director.snapshot.warning)
        XCTAssertNil(director.snapshot.output)
    }

    @MainActor
    func testSceneFailureRetainsProtocolCodeAndInput() async {
        let problem = OBSError.requestFailed("background", "fixture denied")
        let director = OBSShowDirector(client: EmptyOBS(), writeBackground: { _, _ in throw problem })
        await director.connect(OBSSettings(enabled: true))
        await director.buildScene(hosts: [], topic: "Tea")
        XCTAssertEqual(director.sceneStatus, .failed(.client(problem)))
        XCTAssertEqual(director.snapshot.scene, director.sceneStatus)
        XCTAssertTrue(director.isConnected)
        XCTAssertFalse(director.showInProgress)
    }

    @MainActor
    func testTheSceneIsBuiltWithTheInjectedBackgroundForTheCanvasSize() async {
        let client = EmptyOBS()
        var drawn: [(Int, Int)] = []
        let director = OBSShowDirector(client: client, writeBackground: { drawn.append(($0, $1)); return "/tmp/bg.png" })
        await director.buildScene(hosts: [], topic: "t")
        XCTAssertEqual(director.sceneStatus, .notConnected, "nothing is built before connecting")
        XCTAssertTrue(drawn.isEmpty)

        await director.connect(OBSSettings(enabled: true))
        await director.buildScene(hosts: [(name: "Claude", vtsPort: nil)], topic: "t")
        XCTAssertEqual(drawn.map(\.0), [1280])
        XCTAssertEqual(drawn.map(\.1), [720])
        XCTAssertEqual(director.sceneStatus, .ready(scene: OBSProtocol.sceneName))
        let requests = await client.requests
        XCTAssertTrue(requests.contains("CreateScene"))
        XCTAssertGreaterThanOrEqual(requests.count { $0 == "CreateInput" }, 4, "background, host, audio, topic and chat")
    }
}
