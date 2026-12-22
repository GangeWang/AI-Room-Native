import XCTest
@testable import AIROOMCore

final class OBSAudioRefreshTests: XCTestCase {
    private actor Client: OBSControlClient {
        var kind = OBSProtocol.audioKind
        var mode = 1.0
        var target = "dev.airoom.native"
        var lookupFailure: OBSError?
        func failLookup(_ error: OBSError?) { lookupFailure = error }
        /// The first request that fails also brings OBS back, unless switching the scene fails too.
        var recovers = false
        var sceneFails = false
        func timeOutOnce(sceneFails: Bool = false) {
            lookupFailure = .timedOut("GetInputSettings")
            recovers = true
            self.sceneFails = sceneFails
        }
        var fail = false
        var listed = true
        var active: String?
        var calls: [String] = []
        var patches: [[String: JSONValue]] = []
        var paused: CheckedContinuation<Void, Never>?
        var hold = false
        var heldRequest: String?
        func holdRequest(_ type: String?) { heldRequest = type }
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
            if type == heldRequest { await withCheckedContinuation { paused = $0 } }
            try Task.checkCancellation()
            switch type {
            case "GetInputSettings":
                if let error = lookupFailure {
                    if recovers { lookupFailure = nil }
                    throw error
                }
                XCTAssertEqual(data["inputName"], .string(OBSProtocol.audioInput))
                return .object(["inputKind": .string(kind), "inputSettings": .object([
                    "type": .number(mode), "application": .string(target), "custom": .bool(true)])])
            case "GetInputPropertiesListPropertyItems":
                XCTAssertEqual(data["inputName"], .string(OBSProtocol.audioInput))
                XCTAssertEqual(data["propertyName"], .string("type"))
                if hold { await withCheckedContinuation { paused = $0 } }
                try Task.checkCancellation()
                if fail { throw OBSError.timedOut(type) }
                if !listed { return .object(["propertyItems": .array([])]) }
                return .object(["propertyItems": .array([.object(["itemValue": .number(1)])])])
            case "SetInputSettings":
                if data["inputName"] == .string(OBSProtocol.chatInput) {
                    calls.append(data["inputSettings"]?["text"]?.string == "" ? "clear" : "caption")
                }
                if data["inputName"] == .string(OBSProtocol.audioInput) {
                    patches.append(data)
                    calls.append("refresh")
                }
            case "SetCurrentProgramScene" where sceneFails:
                throw OBSError.timedOut(type)
            case "GetCurrentProgramScene":
                if sceneFails { throw OBSError.timedOut(type) }
                return .object(["currentProgramSceneName": .string(OBSProtocol.sceneName)])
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
    func testHostNoteDuringOpeningSurvivesTheSceneChange() async throws {
        let client = Client()
        await client.configure(hold: true)
        let director = OBSShowDirector(client: client, applicationAudioID: "dev.airoom.native", writeBackground: { _, _ in "" })
        director.showStarted(OBSSettings(enabled: true), topic: "fixture")
        for _ in 0..<300 where await client.paused == nil { try await Task.sleep(for: .milliseconds(5)) }
        guard await client.paused != nil else { return XCTFail("Did not reach source discovery") }
        await director.note("Host", "Opening comment")
        await client.resume()
        await director.waitForOpening()
        let calls = await client.calls
        XCTAssertTrue(calls.contains("caption"))
        XCTAssertFalse(calls.contains("clear"))
        XCTAssertTrue(calls.contains("SetCurrentProgramScene"))
        director.showEnded()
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
    private func exerciseOpening(bodies: Bool, stopWhileOpening: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("opening-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = OBSSettings(enabled: true)
        let state = try SealedState(SavedState(
            rooms: [TeamRoom(title: "Opening", participants: [.claude], isLiveRoom: true)],
            liveShow: LiveShowSettings(topic: "Opening", turnDelaySeconds: 5, maxTurns: 2),
            liveStage: LiveStageSettings(speechEnabled: true, agentBodies: bodies, obs: settings)), root: root)
        let runner = ScriptedRunner(), activity = ActivityState(), stage = SilentStage()
        let hub = FakeBodyHub()
        let body = FakeBodySession(agent: .claude, hub: hub)
        let client = Client()
        await client.configure(active: "GetRecordStatus", hold: true)
        let obs = OBSShowDirector(client: client, applicationAudioID: "dev.airoom.native", writeBackground: { _, _ in "" })
        await obs.connect(settings)
        let engine = LiveShowEngine(state: state, services: LiveShowServices(
            runner: runner, workspace: root, stage: { stage }, broadcast: obs,
            executor: { _ in .claude }, quotaExhausted: { _ in false }, activity: activity,
            bodyExecutable: { URL(fileURLWithPath: CommandLine.arguments[0]) },
            makeHub: { _ in hub }, makeSession: { _, _, _, _, _ in body }))

        engine.start()
        for _ in 0..<400 where await client.paused == nil { try await Task.sleep(for: .milliseconds(5)) }
        let reachedModes = await client.paused != nil
        XCTAssertTrue(reachedModes)
        XCTAssertTrue(engine.isRunning)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertTrue(body.sent.isEmpty)
        XCTAssertEqual(stage.performed, 0)
        if stopWhileOpening {
            engine.stop()
            for _ in 0..<300 where engine.isRunning { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertFalse(engine.isRunning)
        }
        await client.resume()
        if !stopWhileOpening {
            for _ in 0..<400 {
                if bodies ? !body.sent.isEmpty : stage.performed > 0 { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            if bodies {
                XCTAssertFalse(body.sent.isEmpty)
                XCTAssertTrue(runner.requests.isEmpty)
            } else {
                XCTAssertGreaterThan(stage.performed, 0)
                for _ in 0..<300 where !(await client.calls).contains("caption") {
                    try await Task.sleep(for: .milliseconds(5))
                }
                let order = await client.calls.filter { ["refresh", "clear", "caption"].contains($0) }
                XCTAssertEqual(Array(order.prefix(3)), ["refresh", "clear", "caption"])
            }
            engine.stop()
        }
        for _ in 0..<400 where engine.isRunning || obs.showInProgress { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(engine.isRunning || obs.showInProgress)
        if stopWhileOpening {
            let calls = await client.calls
            XCTAssertFalse(calls.contains("refresh"))
            XCTAssertFalse(calls.contains("caption"))
            XCTAssertTrue(runner.requests.isEmpty && body.sent.isEmpty)
        }
    }

    @MainActor
    func testOpeningFinishesBeforeFirstVoiceAndCaption() async throws {
        try await exerciseOpening(bodies: false, stopWhileOpening: false)
    }

    @MainActor
    func testOpeningFinishesBeforeBodySessionSpeaks() async throws {
        try await exerciseOpening(bodies: true, stopWhileOpening: false)
    }

    @MainActor
    func testStoppingDuringOpeningReleasesTheShowWithoutSpeaking() async throws {
        try await exerciseOpening(bodies: false, stopWhileOpening: true)
    }

    @MainActor
    func testAnUnresponsiveOpeningStopsHoldingTheFirstLineAtTheLimit() async throws {
        let client = Client()
        await client.configure(hold: true)
        let director = OBSShowDirector(client: client, applicationAudioID: "dev.airoom.native",
                                       openingLimit: .milliseconds(100), writeBackground: { _, _ in "" })
        director.showStarted(OBSSettings(enabled: true), topic: "fixture")
        let released = expectation(description: "released")
        Task { await director.waitForOpening(); released.fulfill() }
        await fulfillment(of: [released], timeout: 2)
        let stillOpening = await client.paused != nil
        XCTAssertTrue(stillOpening)
        XCTAssertEqual(director.lastWarning, .openingDelayed)
        // The opening itself goes on, and keeps what was said meanwhile.
        await director.caption(speaker: "Host", line: "Already speaking")
        await client.resume()
        for _ in 0..<300 {
            if await client.calls.contains("SetCurrentProgramScene") { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let calls = await client.calls
        XCTAssertTrue(calls.contains("refresh"))
        XCTAssertTrue(calls.contains("SetCurrentProgramScene"))
        XCTAssertFalse(calls.contains("clear"))
        XCTAssertEqual(director.lastWarning, .openingDelayed)
        director.showEnded()
    }

    @MainActor
    func testAPromptOpeningNeitherWaitsForTheLimitNorWarns() async throws {
        let director = OBSShowDirector(client: Client(), applicationAudioID: "dev.airoom.native",
                                       openingLimit: .seconds(60), writeBackground: { _, _ in "" })
        director.showStarted(OBSSettings(enabled: true), topic: "fixture")
        let start = ContinuousClock.now
        await director.waitForOpening()
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
        XCTAssertNil(director.lastWarning)
        director.showEnded()
    }

    @MainActor
    func testOnlyAWaiterOfARunningShowReportsTheDelay() async throws {
        enum Ending { case cancelled, showEnded }
        for ending in [Ending.cancelled, .showEnded] {
            let client = Client()
            await client.configure(hold: true)
            let director = OBSShowDirector(client: client, applicationAudioID: "dev.airoom.native",
                                           openingLimit: .seconds(1), writeBackground: { _, _ in "" })
            director.showStarted(OBSSettings(enabled: true), topic: "fixture")
            let released = expectation(description: "released")
            let waiting = Task { await director.waitForOpening(); released.fulfill() }
            for _ in 0..<300 where await client.paused == nil { try await Task.sleep(for: .milliseconds(5)) }
            switch ending {
            case .cancelled: waiting.cancel()
            case .showEnded: director.showEnded()
            }
            await fulfillment(of: [released], timeout: 5)
            XCTAssertNil(director.lastWarning)
            await client.resume()
            director.showEnded()
        }
    }

    @MainActor
    func testTheDelayNeverReplacesAMoreSpecificWarning() async throws {
        let client = Client()
        await client.failLookup(.timedOut("GetInputSettings"))
        await client.holdRequest("SetCurrentProgramScene")
        let director = OBSShowDirector(client: client, applicationAudioID: "dev.airoom.native",
                                       openingLimit: .milliseconds(200), writeBackground: { _, _ in "" })
        director.showStarted(OBSSettings(enabled: true), topic: "fixture")
        let released = expectation(description: "released")
        Task { await director.waitForOpening(); released.fulfill() }
        await fulfillment(of: [released], timeout: 2)
        let stillOpening = await client.paused != nil
        XCTAssertTrue(stillOpening)
        XCTAssertEqual(director.lastWarning, .inputUpdateFailed(name: OBSProtocol.audioInput,
                                                               cause: .client(.timedOut("GetInputSettings"))))
        await client.resume()
        director.showEnded()
    }

    @MainActor
    private func open(_ client: Client, limit: Duration = .seconds(60)) async throws -> OBSShowDirector {
        let director = OBSShowDirector(client: client, applicationAudioID: "dev.airoom.native",
                                       openingLimit: limit, writeBackground: { _, _ in "" })
        director.showStarted(OBSSettings(enabled: true, output: .record), topic: "fixture")
        await awaitOpening(director)
        return director
    }

    /// Bounded, so a missing limit fails the test instead of hanging the suite.
    @MainActor
    private func awaitOpening(_ director: OBSShowDirector) async {
        let released = expectation(description: "released")
        Task { await director.waitForOpening(); released.fulfill() }
        await fulfillment(of: [released], timeout: 5)
    }

    @MainActor
    func testAudioIsReloadedOnceOBSAnswersAgainAndBeforeRecording() async throws {
        let client = Client()
        await client.timeOutOnce()
        let director = try await open(client)
        let calls = await client.calls
        XCTAssertEqual(calls.count { $0 == "refresh" }, 1)
        let refresh = try XCTUnwrap(calls.firstIndex(of: "refresh"))
        XCTAssertLessThan(try XCTUnwrap(calls.firstIndex(of: "SetCurrentProgramScene")), refresh)
        XCTAssertLessThan(refresh, try XCTUnwrap(calls.firstIndex(of: "start")))
        XCTAssertNil(director.lastWarning.flatMap { if case .startRejected = $0 { nil } else { $0 } })
        director.showEnded()
    }

    @MainActor
    func testAudioIsNotRetriedWhileOBSStillFailsToAnswer() async throws {
        let client = Client()
        await client.timeOutOnce(sceneFails: true)
        let director = try await open(client)
        let calls = await client.calls
        XCTAssertEqual(calls.count { $0 == "GetInputSettings" }, 1)
        XCTAssertFalse(calls.contains("refresh"))
        director.showEnded()
    }

    @MainActor
    func testRecoveringAfterTheLimitStillReportsTheMissedOpening() async throws {
        let client = Client()
        await client.timeOutOnce()
        await client.holdRequest("SetCurrentProgramScene")
        let director = OBSShowDirector(client: client, applicationAudioID: "dev.airoom.native",
                                       openingLimit: .seconds(1), writeBackground: { _, _ in "" })
        director.showStarted(OBSSettings(enabled: true), topic: "fixture")
        await awaitOpening(director)
        XCTAssertEqual(director.lastWarning, .inputUpdateFailed(name: OBSProtocol.audioInput,
                                                               cause: .client(.timedOut("GetInputSettings"))))
        await client.resume()
        for _ in 0..<300 {
            if await client.calls.contains("refresh"), director.lastWarning == .openingDelayed { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let calls = await client.calls
        XCTAssertTrue(calls.contains("refresh"))
        XCTAssertEqual(director.lastWarning, .openingDelayed)

        // The next show recovers in time and must not inherit the missed opening.
        director.showEnded()
        for _ in 0..<300 where director.showInProgress { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(director.showInProgress)
        await client.holdRequest(nil)
        await client.timeOutOnce()
        director.showStarted(OBSSettings(enabled: true), topic: "fixture")
        await awaitOpening(director)
        let refreshes = await client.calls.count { $0 == "refresh" }
        XCTAssertEqual(refreshes, 2)
        XCTAssertNil(director.lastWarning)
        director.showEnded()
    }

    @MainActor
    func testAudioIsNotRetriedAfterAnAnswerThatIsNotATimeout() async throws {
        let client = Client()
        await client.failLookup(.requestFailed("GetInputSettings", "denied"))
        let director = try await open(client)
        let calls = await client.calls
        XCTAssertEqual(calls.count { $0 == "GetInputSettings" }, 1)
        XCTAssertTrue(calls.contains("SetCurrentProgramScene"))
        director.showEnded()
    }

    @MainActor
    func testOptionalSourceNotFoundDoesNotReportARefreshFailure() async throws {
        let client = Client()
        await client.failLookup(.inputNotFound("fixture"))
        let director = try await run(client)
        let calls = await client.calls
        XCTAssertFalse(calls.contains("refresh"))
        XCTAssertTrue(calls.contains("SetCurrentProgramScene"))
        XCTAssertNil(director.lastWarning)
    }

    @MainActor
    func testAudioSettingsTimeoutWarnsWithoutChangingTheSource() async throws {
        for error in [OBSError.timedOut("GetInputSettings"), .requestFailed("GetInputSettings", "busy")] {
            let client = Client()
            await client.failLookup(error)
            let director = try await run(client)
            let calls = await client.calls
            XCTAssertFalse(calls.contains("refresh"))
            XCTAssertTrue(calls.contains("SetCurrentProgramScene"))
            XCTAssertEqual(director.lastWarning, .inputUpdateFailed(name: OBSProtocol.audioInput, cause: .client(error)))
        }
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
