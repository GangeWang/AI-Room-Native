import Foundation
import XCTest
@testable import AIROOMCore

/// An OBS that can answer late, change scenes or be replaced during an opening.
/// No socket is opened. A Start only records the request and the connection used.
@MainActor
final class OBSOpeningSafetyTests: XCTestCase {
    private actor Wire: OBSControlClient {
        enum Scene { case selected, timeout, rejected, missing }
        enum Program { case target, other, unknown, unavailable, slow, targetAfter(Duration), staleAfter(Duration) }
        private var elapse: (@MainActor @Sendable (Duration) -> Void)?
        func advanceReplies(using elapse: @escaping @MainActor @Sendable (Duration) -> Void) {
            self.elapse = elapse
        }
        private let scene: Scene
        private let programs: [Program]
        private let audioTimeout: Bool
        private(set) var history: [String] = []
        private(set) var starts: [String] = []
        private(set) var queries = 0
        private(set) var limits: [TimeInterval] = []
        private var lookups = 0
        private var connection = 0

        init(scene: Scene = .selected, programs: [Program] = [.target], audioTimeout: Bool = false) {
            self.scene = scene
            self.programs = programs
            self.audioTimeout = audioTimeout
        }

        private var held: String?
        private var pending: CheckedContinuation<Void, Never>?
        var isWaiting: Bool { pending != nil }
        func hold(_ event: String) { held = event }
        func release() {
            held = nil
            pending?.resume()
            pending = nil
        }
        private func pause(_ event: String) async {
            guard held == event else { return }
            await withCheckedContinuation { pending = $0 }
        }

        func connect(port: Int, password: String, timeout: TimeInterval) async throws -> String {
            connection += 1
            if connection == 1 { await pause("connect") }
            return "fixture"
        }
        func disconnect() async {}
        func setOnConnectionLost(_ handler: (@Sendable () -> Void)?) async {}
        func setOnOutputEvent(_ handler: (@Sendable (OBSOutputEvent) -> Void)?) async {}
        func request(_ type: String, _ data: [String: JSONValue], timeout: TimeInterval) async throws -> JSONValue {
            history.append(type)
            await pause(type)
            switch type {
            case "GetInputSettings":
                lookups += 1
                if lookups == 2 { await pause("retry") }
                if audioTimeout && lookups == 1 { throw OBSError.timedOut(type) }
                return .object(["inputKind": .string(OBSProtocol.audioKind), "inputSettings": .object([
                    "type": .number(1), "application": .string("dev.airoom.native")])])
            case "GetInputPropertiesListPropertyItems":
                return .object(["propertyItems": .array([.object(["itemValue": .number(1)])])])
            case "SetInputSettings":
                if data["inputName"] == .string(OBSProtocol.chatInput),
                   data["inputSettings"]?["text"]?.string != "", held == "caption" {
                    await pause("caption")
                    throw OBSError.timedOut(type)
                }
                if data["inputName"] == .string(OBSProtocol.audioInput) { history.append("refresh") }
            case "SetCurrentProgramScene":
                XCTAssertEqual(data["sceneName"], .string(OBSProtocol.sceneName))
                switch scene {
                case .selected: break
                case .timeout: throw OBSError.timedOut(type)
                case .rejected: throw OBSError.requestFailed(type, "denied")
                case .missing: throw OBSError.sceneNotFound("fixture")
                }
            case "GetCurrentProgramScene":
                let program = programs[min(queries, programs.count - 1)]
                limits.append(timeout)
                queries += 1
                switch program {
                case .target: return .object(["currentProgramSceneName": .string(OBSProtocol.sceneName)])
                case .targetAfter(let delay):
                    // A reply can be scheduled after its deadline even if the transport succeeded.
                    guard let elapse else { throw OBSError.unexpected("No clock") }
                    await elapse(delay)
                    return .object(["currentProgramSceneName": .string(OBSProtocol.sceneName)])
                case .staleAfter(let delay):
                    guard let elapse else { throw OBSError.unexpected("No clock") }
                    await elapse(delay)
                    return .object(["currentProgramSceneName": .string("Another scene")])
                case .slow:
                    guard let elapse else { throw OBSError.unexpected("No clock") }
                    await elapse(.seconds(min(timeout, 1.6)))
                    guard timeout >= 1.6 else { throw OBSError.timedOut(type) }
                    return .object(["currentProgramSceneName": .string(OBSProtocol.sceneName)])
                case .other: return .object(["currentProgramSceneName": .string("Another scene")])
                case .unavailable: throw OBSError.timedOut(type)
                case .unknown: return .object(["currentPreviewSceneName": .string(OBSProtocol.sceneName)])
                }
            case "GetRecordStatus", "GetStreamStatus":
                return .object(["outputActive": .bool(false)])
            default: XCTFail("Unexpected request \(type)")
            }
            return .object([:])
        }
        func startOutput(_ output: OBSOutputEvent.Output, timeout: TimeInterval,
                         onReply: @escaping @Sendable (OBSStartReply) -> Void) async throws {
            starts.append("\(output.rawValue)-\(connection)")
            history.append("start" + output.rawValue)
            await pause("start" + output.rawValue)
            onReply(.accepted)
        }
        func stopOutput(_ output: OBSOutputEvent.Output, lifecycle: UUID, timeout: TimeInterval) async throws {
            XCTFail("No observed output lifecycle")
        }
    }

    private func open(_ wire: Wire, output: OBSSettings.Output = .streamAndRecord,
                      observePause: @escaping @MainActor @Sendable (Duration) -> Void = { _ in }) async -> OBSShowDirector {
        let time = OBSTestClock()
        defer { time.finish() }
        await wire.advanceReplies { time.advance(by: $0) }
        // Only automatic scene retries advance time here. Keep a real
        // watchdog for a stalled test and never spend it on a simulated wait.
        let simulated = OBSClock(now: time.clock.now, sleep: { duration in
            if duration < .seconds(1) {
                XCTAssertEqual(duration, .milliseconds(180))
                observePause(duration)
                time.advance(by: duration)
            } else {
                try await Task.sleep(for: duration)
            }
        })
        let director = OBSShowDirector(client: wire, applicationAudioID: "dev.airoom.native",
                                       clock: simulated, writeBackground: { _, _ in "" })
        director.showStarted(OBSSettings(enabled: true, output: output), topic: "fixture")
        await director.waitForOpening()
        return director
    }

    func testNoOutputWhenSceneSwitchTimesOutAndProgramIsUnconfirmed() async {
        for program: Wire.Program in [.other, .unknown, .unavailable] {
            let wire = Wire(scene: .timeout, programs: [program], audioTimeout: true)
            let director = await open(wire)
            let history = await wire.history
            XCTAssertTrue(history.contains("GetCurrentProgramScene"))
            XCTAssertFalse(history.contains("refresh"))
            let starts = await wire.starts
            XCTAssertTrue(starts.isEmpty)
            XCTAssertEqual(director.lastWarning, .sceneUnconfirmed(OBSProtocol.sceneName))
            director.showEnded()
        }
    }

    func testStaleProgramRightAfterATimedOutSwitchIsCheckedAgain() async {
        let wire = Wire(scene: .timeout, programs: [.other, .target])
        let director = await open(wire)
        let starts = await wire.starts
        XCTAssertEqual(starts, ["Record-1", "Stream-1"])
        let limits = await wire.limits
        XCTAssertEqual(limits, [10, 0.82, 10, 10])
        let order = await wire.history.filter { $0 == "GetCurrentProgramScene" || $0.hasPrefix("start") }
        XCTAssertEqual(order, ["GetCurrentProgramScene", "GetCurrentProgramScene",
                               "GetCurrentProgramScene", "startRecord", "GetCurrentProgramScene", "startStream"])
        XCTAssertNil(director.lastWarning)
        director.showEnded()
    }

    func testAnUnansweredProgramLookupIsNotRepeated() async {
        let wire = Wire(scene: .timeout, programs: [.unavailable, .target])
        let director = await open(wire)
        let queries = await wire.queries
        XCTAssertEqual(queries, 1)
        XCTAssertEqual(director.lastWarning, .sceneUnconfirmed(OBSProtocol.sceneName))
        director.showEnded()
    }

    func testMissingSceneSaysToBuildItAndStartsNothing() async {
        let wire = Wire(scene: .missing)
        let director = await open(wire)
        let starts = await wire.starts
        XCTAssertTrue(starts.isEmpty)
        XCTAssertEqual(director.lastWarning, .missingScene(OBSProtocol.sceneName))
        director.showEnded()
    }

    func testStaleSceneEventuallyConfirmedDoesNotWeakenTheLastCheck() async {
        let wire = Wire(scene: .timeout, programs: [.other, .target, .other, .target])
        let director = await open(wire)
        let starts = await wire.starts
        let queries = await wire.queries
        XCTAssertTrue(starts.isEmpty)
        XCTAssertEqual(queries, 3)
        XCTAssertEqual(director.lastWarning, .sceneUnconfirmed(OBSProtocol.sceneName))
        director.showEnded()
    }

    func testTimeoutDuringRecheckDoesNotSpendAnotherTenSeconds() async {
        let wire = Wire(scene: .timeout, programs: [.other, .unavailable, .target])
        let director = await open(wire)
        let limits = await wire.limits
        let starts = await wire.starts
        XCTAssertTrue(starts.isEmpty)
        XCTAssertEqual(limits.count, 2)
        XCTAssertEqual(limits.first, 10)
        XCTAssertLessThanOrEqual(limits.last ?? 10, 1.0)
        director.showEnded()
    }

    func testNoRecheckOfAnUnreadableProgram() async {
        let wire = Wire(scene: .timeout, programs: [.unknown, .target])
        let director = await open(wire)
        let starts = await wire.starts
        let queries = await wire.queries
        XCTAssertTrue(starts.isEmpty)
        XCTAssertEqual(queries, 1)
        XCTAssertEqual(director.lastWarning, .sceneUnconfirmed(OBSProtocol.sceneName))
        director.showEnded()
    }

    func testRecheckStopsBeforeAnotherLookupIfStoppedOrReconnected() async throws {
        for stop in [true, false] {
            let wire = Wire(scene: .timeout, programs: [.other, .target])
            let time = OBSTestClock()
            defer { time.finish() }
            let director = begin(wire, clock: time.clock)
            try await time.until("first stale scene received; waiting for recheck") {
                time.pending == [.milliseconds(180)]
            }
            let before = await wire.queries
            XCTAssertEqual(before, 1)
            if stop {
                director.showEnded()
            } else {
                await director.disconnect()
                await director.connect(OBSSettings(enabled: true, port: 4467))
            }
            time.advance(by: .milliseconds(300))
            await director.waitForOpening()
            let starts = await wire.starts
            let queries = await wire.queries
            XCTAssertEqual(queries, 1)
            XCTAssertTrue(starts.isEmpty)
            XCTAssertNil(director.lastWarning)
            director.showEnded()
        }
    }

    func testNoLookupIfTheRetryWakesAtOrAfterTheDeadline() async throws {
        for paused in [1000, 1300] {
            let time = OBSTestClock()
            defer { time.finish() }
            let wire = Wire(scene: .timeout, programs: [.other, .target])
            let director = begin(wire, clock: time.clock)
            try await time.until("waiting before the second lookup") { time.pending == [.milliseconds(180)] }
            time.advance(by: .milliseconds(paused))
            await director.waitForOpening()
            let limits = await wire.limits
            let starts = await wire.starts
            XCTAssertEqual(limits, [10])
            XCTAssertTrue(starts.isEmpty)
            XCTAssertEqual(director.lastWarning, .sceneUnconfirmed(OBSProtocol.sceneName))
            director.showEnded()
        }
    }

    func testStaleSceneCannotBeRetriedIndefinitely() async {
        let wire = Wire(scene: .timeout, programs: [.other])
        let director = await open(wire)
        let starts = await wire.starts
        let queries = await wire.queries
        XCTAssertTrue(starts.isEmpty)
        XCTAssertEqual(queries, 6)
        let limits = await wire.limits
        XCTAssertEqual(limits, [10, 0.82, 0.64, 0.46, 0.28, 0.10])
        XCTAssertEqual(director.lastWarning, .sceneUnconfirmed(OBSProtocol.sceneName))
        director.showEnded()
    }

    func testDelayedSecondLookupOutlivesTheRetryWindow() async {
        let wire = Wire(scene: .timeout, programs: [.other, .slow, .target])
        let director = await open(wire)
        let starts = await wire.starts
        let limits = await wire.limits
        XCTAssertEqual(limits.count, 2)
        XCTAssertTrue(starts.isEmpty)
        XCTAssertLessThan(limits.last ?? 10, 1)
        XCTAssertEqual(director.lastWarning, .sceneUnconfirmed(OBSProtocol.sceneName))
        director.showEnded()
    }

    func testCorrectAnswerAfterDeadlineIsNotTrusted() async {
        for delay in [820, 1050] {
            let wire = Wire(scene: .timeout, programs: [.other, .targetAfter(.milliseconds(delay)), .target])
            let director = await open(wire)
            let starts = await wire.starts
            let limits = await wire.limits
            XCTAssertEqual(limits, [10, 0.82])
            XCTAssertTrue(starts.isEmpty)
            XCTAssertEqual(director.lastWarning, .sceneUnconfirmed(OBSProtocol.sceneName))
            director.showEnded()
        }
    }

    func testFirstStaleReplyStartsTheGracePeriodAfterASlowLookup() async {
        // Two seconds spent on the ordinary lookup cannot use up the
        // one-second grace period. The next answer arrives 999 ms into it.
        let wire = Wire(scene: .timeout, programs: [.staleAfter(.seconds(2)), .targetAfter(.milliseconds(819)),
                                                    .target, .target])
        let director = await open(wire)
        defer { director.showEnded() }
        let limits = await wire.limits
        let starts = await wire.starts
        XCTAssertEqual(limits, [10, 0.82, 10, 10])
        XCTAssertEqual(starts, ["Record-1", "Stream-1"])
        XCTAssertNil(director.lastWarning)
    }

    func testTargetJustBeforeDeadlineStillNeedsBothFinalChecks() async {
        let wire = Wire(scene: .timeout, programs: [.other, .targetAfter(.milliseconds(819)), .target, .target])
        let director = await open(wire)
        let starts = await wire.starts
        let limits = await wire.limits
        XCTAssertEqual(limits, [10, 0.82, 10, 10])
        XCTAssertEqual(starts, ["Record-1", "Stream-1"])
        XCTAssertNil(director.lastWarning)
        director.showEnded()
    }

    func testAStaleReplySpendsTheBudgetBeforeSchedulingAnotherRetry() async {
        // A stale answer at 820 ms leaves exactly one pause and no time for
        // a response. At 819 ms there is one millisecond left after the pause.
        for latency in [639, 640] {
            var waits: [Duration] = []
            let wire = Wire(scene: .timeout, programs: [.other, .staleAfter(.milliseconds(latency)), .target])
            let director = await open(wire, observePause: { waits.append($0) })
            let starts = await wire.starts
            let limits = await wire.limits
            if latency == 639 {
                XCTAssertEqual(waits, [.milliseconds(180), .milliseconds(180)])
                XCTAssertEqual(limits, [10, 0.82, 0.001, 10, 10])
                XCTAssertEqual(starts, ["Record-1", "Stream-1"])
            } else {
                XCTAssertEqual(waits, [.milliseconds(180)])
                XCTAssertEqual(limits, [10, 0.82])
                XCTAssertTrue(starts.isEmpty)
                XCTAssertEqual(director.lastWarning, .sceneUnconfirmed(OBSProtocol.sceneName))
            }
            director.showEnded()
        }
    }

    func testRepeatedStaleAnswersShareOneDeadline() async throws {
        let wire = Wire(scene: .timeout, programs: [.other, .other, .target])
        let director = await open(wire)
        defer { director.showEnded() }
        let limits = await wire.limits
        let starts = await wire.starts
        XCTAssertEqual(starts, ["Record-1", "Stream-1"])
        XCTAssertEqual(limits, [10, 0.82, 0.64, 10, 10])
        let retries = limits.dropFirst().prefix(2)
        let first = try XCTUnwrap(retries.first)
        let second = try XCTUnwrap(retries.last)
        XCTAssertLessThanOrEqual(first, 1)
        XCTAssertLessThan(second, first - 0.15)
    }

    func testSceneRejectionDoesNotStartAnOutput() async {
        let wire = Wire(scene: .rejected)
        let director = await open(wire)
        let starts = await wire.starts
        XCTAssertTrue(starts.isEmpty)
        XCTAssertEqual(director.lastWarning, .sceneUnconfirmed(OBSProtocol.sceneName))
        director.showEnded()
    }

    func testTimedOutSwitchConfirmedByProgramSceneRetriesAudioBeforeStarting() async throws {
        let wire = Wire(scene: .timeout, audioTimeout: true)
        let director = await open(wire)
        defer { director.showEnded() }
        let history = await wire.history
        let confirmed = try XCTUnwrap(history.firstIndex(of: "GetCurrentProgramScene"))
        let refreshed = try XCTUnwrap(history.firstIndex(of: "refresh"))
        XCTAssertLessThan(confirmed, refreshed)
        XCTAssertLessThan(refreshed, try XCTUnwrap(history.firstIndex(of: "startRecord")))
        let starts = await wire.starts
        XCTAssertEqual(starts, ["Record-1", "Stream-1"])
        XCTAssertNil(director.lastWarning)
    }

    func testSceneChangedBetweenOutputRequestsBlocksOnlyTheSecondStart() async {
        let wire = Wire(programs: [.target, .other])
        let director = await open(wire)
        let starts = await wire.starts
        XCTAssertEqual(starts, ["Record-1"])
        XCTAssertEqual(director.lastWarning, .sceneUnconfirmed(OBSProtocol.sceneName))
        director.showEnded()
    }

    func testNoNewOutputIfTheSceneChangedAfterSelection() async {
        for output: OBSSettings.Output in [.record, .stream, .streamAndRecord] {
            let wire = Wire(programs: [.other, .target])
            let director = await open(wire, output: output)
            let starts = await wire.starts
            XCTAssertTrue(starts.isEmpty)
            XCTAssertEqual(director.lastWarning, .sceneUnconfirmed(OBSProtocol.sceneName))
            director.showEnded()
        }
    }

    private func begin(_ wire: Wire, limit: Duration = .seconds(5),
                       output: OBSSettings.Output = .streamAndRecord, clock: OBSClock = .continuous) -> OBSShowDirector {
        let director = OBSShowDirector(client: wire, applicationAudioID: "dev.airoom.native", openingLimit: limit,
                                       clock: clock, writeBackground: { _, _ in "" })
        director.showStarted(OBSSettings(enabled: true, output: output), topic: "fixture")
        return director
    }

    private func expectPause(_ wire: Wire) async throws {
        for _ in 0..<400 where await !wire.isWaiting { try await Task.sleep(for: .milliseconds(5)) }
        let waiting = await wire.isWaiting
        XCTAssertTrue(waiting)
    }

    private func expectEnd(_ director: OBSShowDirector) async throws {
        for _ in 0..<400 where director.showInProgress { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(director.showInProgress)
    }

    func testStopWhileChangingScenesSkipsTheRetryAndAllNewRequests() async throws {
        for scene: Wire.Scene in [.selected, .timeout, .rejected] {
            let wire = Wire(scene: scene, audioTimeout: true)
            await wire.hold("SetCurrentProgramScene")
            let director = begin(wire)
            try await expectPause(wire)
            let before = await wire.history
            let warning = director.lastWarning
            director.showEnded()
            await wire.release()
            try await expectEnd(director)
            let after = await wire.history
            XCTAssertEqual(after, before)
            XCTAssertEqual(director.lastWarning, warning)
        }
    }

    func testReplacementConnectionCannotInheritAnOpening() async throws {
        for pause in ["connect", "SetCurrentProgramScene", "retry", "GetRecordStatus", "GetStreamStatus"] {
            let wire = Wire(audioTimeout: true)
            await wire.hold(pause)
            let director = begin(wire)
            try await expectPause(wire)
            let before = await wire.history
            await director.disconnect()
            await director.connect(OBSSettings(enabled: true, port: 4467))
            await wire.release()
            await director.waitForOpening()
            let after = await wire.history
            let starts = await wire.starts
            XCTAssertEqual(after, before, pause)
            XCTAssertFalse(starts.contains { $0.hasSuffix("-2") }, pause)
            director.showEnded()
        }
    }

    func testReplacementWhileStartingRecordingCannotInheritTheStream() async throws {
        let wire = Wire()
        await wire.hold("startRecord")
        let director = begin(wire)
        try await expectPause(wire)
        await director.disconnect()
        await director.connect(OBSSettings(enabled: true, port: 4467))
        await wire.release()
        await director.waitForOpening()
        let starts = await wire.starts
        XCTAssertEqual(starts, ["Record-1"])
        director.showEnded()
    }

    func testNoStartAfterStopOrReplacementDuringFinalSceneCheck() async throws {
        for stop in [true, false] {
            let wire = Wire()
            await wire.hold("GetCurrentProgramScene")
            let director = begin(wire)
            try await expectPause(wire)
            if stop {
                director.showEnded()
            } else {
                await director.disconnect()
                await director.connect(OBSSettings(enabled: true, port: 4467))
            }
            await wire.release()
            await director.waitForOpening()
            let starts = await wire.starts
            XCTAssertTrue(starts.isEmpty)
            XCTAssertNil(director.lastWarning)
            director.showEnded()
        }
    }

    func testStopFromInitialShowNotificationIsNotReset() async throws {
        let wire = Wire()
        let director = OBSShowDirector(client: wire, writeBackground: { _, _ in "" })
        var stopped = false
        director.onChange = { [weak director] in
            if director?.showInProgress == true, !stopped {
                stopped = true
                director?.showEnded()
            }
        }
        director.showStarted(OBSSettings(enabled: true, output: .record), topic: "fixture")
        await director.waitForOpening()
        let history = await wire.history
        XCTAssertTrue(stopped)
        XCTAssertTrue(history.isEmpty)
        if history.isEmpty { try await expectEnd(director) }
    }

    func testStopFromPendingOutputNotificationDoesNotSendStart() async throws {
        let wire = Wire()
        let director = OBSShowDirector(client: wire, applicationAudioID: "dev.airoom.native",
                                       writeBackground: { _, _ in "" })
        var stopped = false
        director.onChange = { [weak director] in
            if director?.outputStatus == .awaitingStart, !stopped {
                stopped = true
                director?.showEnded()
            }
        }
        director.showStarted(OBSSettings(enabled: true, output: .streamAndRecord), topic: "fixture")
        await director.waitForOpening()
        let starts = await wire.starts
        XCTAssertTrue(stopped)
        XCTAssertTrue(starts.isEmpty)
        if starts.isEmpty { try await expectEnd(director) }
    }

    func testDisabledNextShowClearsThePreviousDelay() async throws {
        let wire = Wire()
        await wire.hold("SetCurrentProgramScene")
        let director = begin(wire, limit: .milliseconds(100), output: .none)
        try await expectPause(wire)
        await director.waitForOpening()
        XCTAssertEqual(director.lastWarning, .openingDelayed)
        await wire.release()
        director.showEnded()
        try await expectEnd(director)
        let before = await wire.history
        director.showStarted(OBSSettings(enabled: false), topic: "no OBS")
        let after = await wire.history
        XCTAssertFalse(director.snapshot.showInProgress)
        XCTAssertNil(director.snapshot.warning)
        XCTAssertEqual(before, after)
    }

    func testDisablingOBSDoesNotDismissUnconfirmedOutputs() async throws {
        let wire = Wire()
        let director = await open(wire, output: .record)
        director.showEnded()
        for _ in 0..<400 where director.stopActions == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(director.lastWarning, .verifyStopped([.record]))
        director.showStarted(OBSSettings(enabled: false), topic: "not ready")
        XCTAssertEqual(director.lastWarning, .verifyStopped([.record]))
        XCTAssertTrue(director.showInProgress)
        director.confirmOutputsStopped()
    }

    func testLateCaptionErrorDoesNotWarnANewShow() async throws {
        let wire = Wire()
        let director = await open(wire, output: .none)
        await wire.hold("caption")
        let send = Task { await director.caption(speaker: "first", line: "test") }
        try await expectPause(wire)
        director.showEnded()
        try await expectEnd(director)
        director.showStarted(OBSSettings(enabled: true), topic: "second")
        await director.waitForOpening()
        await wire.release()
        await send.value
        XCTAssertNil(director.snapshot.warning)
        director.showEnded()
    }
}
