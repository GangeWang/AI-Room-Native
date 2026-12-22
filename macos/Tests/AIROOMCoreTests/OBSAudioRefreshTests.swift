import XCTest
@testable import AIROOMCore

final class OBSAudioRefreshTests: XCTestCase {
    private actor Client: OBSControlClient {
        var kind = OBSProtocol.audioKind
        var mode = 1.0
        var target = "dev.airoom.native"
        var fail = false
        var listed = true
        var active: String?
        var calls: [String] = []
        var patches: [[String: JSONValue]] = []
        var paused: CheckedContinuation<Void, Never>?
        var hold = false
        func configure(kind: String = OBSProtocol.audioKind, mode: Double = 1, target: String = "dev.airoom.native",
                       active: String? = nil, fail: Bool = false, listed: Bool = true, hold: Bool = false) {
            self.kind = kind
            self.mode = mode
            self.target = target
            self.active = active
            self.fail = fail
            self.listed = listed
            self.hold = hold
        }
        func connect(port: Int, password: String, timeout: TimeInterval) async throws -> String { "33.0.3" }
        var onLost: (@Sendable () -> Void)?
        func lose() { onLost?() }
        func setOnConnectionLost(_ handler: (@Sendable () -> Void)?) async { onLost = handler }
        func setOnOutputEvent(_ handler: (@Sendable (OBSOutputEvent) -> Void)?) async {}
        func disconnect() async {}
        func resume() { paused?.resume(); paused = nil }
        func request(_ type: String, _ data: [String: JSONValue], timeout: TimeInterval) async throws -> JSONValue {
            calls.append(type)
            switch type {
            case "GetInputSettings":
                XCTAssertEqual(data["inputName"], .string(OBSProtocol.audioInput))
                return .object(["inputKind": .string(kind), "inputSettings": .object([
                    "type": .number(mode), "application": .string(target), "custom": .bool(true)])])
            case "GetInputPropertiesListPropertyItems":
                XCTAssertEqual(data["inputName"], .string(OBSProtocol.audioInput))
                XCTAssertEqual(data["propertyName"], .string("type"))
                if hold { await withCheckedContinuation { paused = $0 } }
                if fail { throw OBSError.timedOut(type) }
                if !listed { return .object(["propertyItems": .array([])]) }
                return .object(["propertyItems": .array([.object(["itemValue": .number(1)])])])
            case "SetInputSettings":
                if data["inputName"] == .string(OBSProtocol.audioInput) {
                    patches.append(data)
                    calls.append("refresh")
                }
            case "GetStreamStatus", "GetRecordStatus":
                return .object(["outputActive": .bool(active == type)])
            default: break
            }
            return .object([:])
        }
        func startOutput(_ output: OBSOutputEvent.Output, timeout: TimeInterval,
                         onReply: @escaping @Sendable (OBSStartReply) -> Void) async throws {
            calls.append("start")
            onReply(.rejected("fixture"))
        }
        func stopOutput(_ output: OBSOutputEvent.Output, lifecycle: UUID, timeout: TimeInterval) async throws {
            XCTFail("Never stop an output belonging to someone else")
        }
    }

    @MainActor
    private func run(_ client: Client, stopWhilePaused: Bool = false) async throws -> OBSShowDirector {
        let director = OBSShowDirector(client: client, applicationAudioID: "dev.airoom.native", writeBackground: { _, _ in "" })
        director.showStarted(OBSSettings(enabled: true), topic: "fixture")
        for _ in 0..<300 {
            let calls = await client.calls
            if stopWhilePaused ? await client.paused != nil : calls.contains("SetCurrentProgramScene") { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        director.showEnded()
        if stopWhilePaused { await client.resume() }
        for _ in 0..<300 where director.showInProgress { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(director.showInProgress)
        return director
    }

    @MainActor
    func testReloadsOnlyAIroomAudioWithoutOverwritingSettingsBeforeSceneSwitch() async throws {
        let client = Client()
        let director = try await run(client)
        let calls = await client.calls
        let steps = calls.filter { ["GetInputPropertiesListPropertyItems", "refresh", "SetCurrentProgramScene"].contains($0) }
        XCTAssertEqual(steps, ["GetInputPropertiesListPropertyItems", "refresh", "SetCurrentProgramScene"])
        let patches = await client.patches
        XCTAssertEqual(patches, [["inputName": .string(OBSProtocol.audioInput),
                                  "inputSettings": .object([:]), "overlay": .bool(true)]])
        XCTAssertNil(director.lastWarning)
    }

    @MainActor
    func testRefreshesWhenTheOwnerIsAlreadyRecordingOrStreaming() async throws {
        for output in ["GetRecordStatus", "GetStreamStatus"] {
            let client = Client()
            await client.configure(active: output)
            let director = try await run(client)
            let calls = await client.calls
            XCTAssertTrue(calls.contains("refresh"), output)
            XCTAssertNil(director.lastWarning)
        }
    }

    @MainActor
    func testSkipsDesktopAndCustomSources() async throws {
        for n in 0..<3 {
            let client = Client()
            switch n {
            case 0: await client.configure(mode: 0)
            case 1: await client.configure(kind: "other")
            default: await client.configure(target: "unrelated")
            }
            _ = try await run(client)
            let calls = await client.calls
            XCTAssertTrue(calls.contains("SetCurrentProgramScene"))
            XCTAssertFalse(calls.contains("GetInputPropertiesListPropertyItems"))
            XCTAssertFalse(calls.contains("refresh"))
        }
    }

    @MainActor
    func testStopDuringDiscoveryDoesNotRefreshOrSwitchScene() async throws {
        let client = Client()
        await client.configure(hold: true)
        _ = try await run(client, stopWhilePaused: true)
        let calls = await client.calls
        XCTAssertTrue(calls.contains("GetInputPropertiesListPropertyItems"))
        XCTAssertFalse(calls.contains("refresh"))
        XCTAssertFalse(calls.contains("SetCurrentProgramScene"))
    }

    @MainActor
    func testLosingTheConnectionDuringDiscoverySendsNothingMore() async throws {
        let client = Client()
        await client.configure(hold: true)
        let director = OBSShowDirector(client: client, applicationAudioID: "dev.airoom.native", writeBackground: { _, _ in "" })
        director.showStarted(OBSSettings(enabled: true), topic: "fixture")
        for _ in 0..<300 {
            if await client.paused != nil { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let before = await client.calls
        await client.lose()
        for _ in 0..<300 where director.isConnected { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(director.isConnected)
        await client.resume()
        try await Task.sleep(for: .milliseconds(50))
        let after = await client.calls
        XCTAssertEqual(after, before)
        XCTAssertNil(director.lastWarning)
    }

    @MainActor
    func testUnsupportedCaptureModeNeverRetargetsTheInput() async throws {
        let client = Client()
        await client.configure(listed: false)
        let director = try await run(client)
        let calls = await client.calls
        XCTAssertTrue(calls.contains("GetInputPropertiesListPropertyItems"))
        XCTAssertFalse(calls.contains("refresh"))
        XCTAssertNotNil(director.lastWarning)
    }

    @MainActor
    func testAudioRefreshErrorIsVisibleAndDoesNotRetargetTheInput() async throws {
        let client = Client()
        await client.configure(fail: true)
        let director = try await run(client)
        let calls = await client.calls
        XCTAssertFalse(calls.contains("refresh"))
        XCTAssertTrue(calls.contains("SetCurrentProgramScene"))
        XCTAssertEqual(director.lastWarning, .inputUpdateFailed(name: OBSProtocol.audioInput,
            cause: .client(.timedOut("GetInputPropertiesListPropertyItems"))))
    }
}
