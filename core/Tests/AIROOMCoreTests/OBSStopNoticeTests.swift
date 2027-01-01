import XCTest
@testable import AIROOMCore

/// OBS reports an output stopped a moment after it accepts the stop.
@MainActor
final class OBSStopNoticeTests: XCTestCase {
    /// One recording. STOPPED is only reported when the test says so.
    private actor Recorder: OBSControlClient {
        private var recording = false
        private var lifecycle: UUID?
        private var onEvent: (@Sendable (OBSOutputEvent) -> Void)?
        private var onLost: (@Sendable () -> Void)?
        private(set) var stops = 0
        private var refusesStop = false, refusesText = false
        private var stopReply: AsyncStream<Void>?
        private(set) var waitingForStopReply = false

        func holdStopReply() -> AsyncStream<Void>.Continuation {
            let gate = AsyncStream<Void>.makeStream()
            stopReply = gate.stream
            return gate.continuation
        }

        func connect(port: Int, password: String, timeout: TimeInterval) async throws -> String { "fixture" }
        func setOnConnectionLost(_ handler: (@Sendable () -> Void)?) async { onLost = handler }
        func setOnOutputEvent(_ handler: (@Sendable (OBSOutputEvent) -> Void)?) async { onEvent = handler }
        func disconnect() async {}
        func request(_ type: String, _ data: [String: JSONValue], timeout: TimeInterval) async throws -> JSONValue {
            if refusesText, type == "SetInputSettings" { throw OBSError.timedOut(type) }
            return switch type {
            case "GetRecordStatus": .object(["outputActive": .bool(recording)])
            case "GetCurrentProgramScene": .object(["currentProgramSceneName": .string(OBSProtocol.sceneName)])
            default: .object([:])
            }
        }
        func startOutput(_ output: OBSOutputEvent.Output, timeout: TimeInterval,
                         onReply: @escaping @Sendable (OBSStartReply) -> Void) async throws {
            recording = true
            lifecycle = UUID()
            report(.starting)
            report(.started)
            onReply(.accepted)
        }
        func stopOutput(_ output: OBSOutputEvent.Output, lifecycle: UUID, timeout: TimeInterval) async throws {
            stops += 1
            if refusesStop { throw OBSError.timedOut("StopRecord") }
            recording = false
            report(.stopping)
            if let stopReply {
                waitingForStopReply = true
                for await _ in stopReply {}
                waitingForStopReply = false
                self.stopReply = nil
            }
        }
        func reportStopped() { report(.stopped) }
        func lose() { onLost?() }
        func refuseStop(_ refuse: Bool) { refusesStop = refuse }
        func refuseText() { refusesText = true }
        private func report(_ state: OBSOutputEvent.State) {
            onEvent?(OBSOutputEvent(output: .record, state: state, lifecycle: lifecycle))
        }
    }

    private lazy var time = OBSTestClock()

    private func record(_ client: Recorder) async throws -> OBSShowDirector {
        let director = OBSShowDirector(client: client, applicationAudioID: nil, clock: time.clock, writeBackground: { _, _ in "" })
        try await startShow(on: director)
        return director
    }

    private func startShow(on director: OBSShowDirector) async throws {
        director.showStarted(OBSSettings(enabled: true, output: .record), topic: "fixture")
        try await time.until("recording started") { director.outputStatus == .active([.record]) }
    }

    /// Receiving StopRecord is earlier than the director accepting its reply and arming the timer.
    private func waitForStop(_ client: Recorder, on director: OBSShowDirector, attempt: Int = 1) async throws {
        try await time.until("StopRecord \(attempt) accepted and timer armed") {
            await client.stops == attempt && (!self.time.pending.isEmpty || director.stopActions != nil)
        }
        XCTAssertEqual(time.pending, [.seconds(3)], "Stop \(attempt) gets the full production limit")
        XCTAssertNil(director.stopActions, "Stop \(attempt) starts waiting afresh")
        time.advance(by: .milliseconds(2_999))
        XCTAssertEqual(time.pending, [.milliseconds(1)])
        XCTAssertEqual(director.outputStatus, .stopping)
        XCTAssertTrue(director.showInProgress)
        XCTAssertNil(director.stopActions, "Stop \(attempt) still has time")
    }

    func testAnOrdinaryStopNeverAsksTheOwnerToCheckOBS() async throws {
        let client = Recorder()
        defer { time.finish() }
        let director = try await record(client)
        var asked = false, seen: [OBSOutputStatus] = []
        director.onChange = { [weak director] in
            guard let director else { return }
            if director.stopActions != nil || director.lastWarning != nil { asked = true }
            if let status = director.outputStatus, seen.last != status { seen.append(status) }
        }
        director.showEnded()
        try await waitForStop(client, on: director)
        await client.reportStopped()
        try await time.until("STOPPED cancelled the timer") { !director.showInProgress && self.time.pending.isEmpty }
        time.advance(by: .milliseconds(1))
        XCTAssertFalse(asked)
        XCTAssertFalse(seen.contains(.awaitingStop), "\(seen)")
        XCTAssertEqual(director.outputStatus, .stopped([.record]))
    }

    func testAStopOBSNeverConfirmsAsksTheOwner() async throws {
        let client = Recorder()
        defer { time.finish() }
        let director = try await record(client)
        for show in 1...2 {
            director.showEnded()
            try await waitForStop(client, on: director, attempt: show)
            XCTAssertNil(director.lastWarning, "Show \(show) is still waiting")
            time.advance(by: .milliseconds(1))
            try await time.until("show \(show) reached the stop limit") { director.stopActions == .confirm }
            XCTAssertEqual(director.outputStatus, .awaitingStop)
            XCTAssertEqual(director.lastWarning, .verifyStopped([.record]))
            XCTAssertTrue(director.showInProgress)
            // A late report still settles it.
            await client.reportStopped()
            try await time.until("show \(show) accepted late STOPPED") { !director.showInProgress }
            XCTAssertEqual(director.outputStatus, .stopped([.record]))
            XCTAssertNil(director.stopActions)
            XCTAssertNil(director.lastWarning)
            XCTAssertTrue(time.pending.isEmpty)
            if show == 1 { try await startShow(on: director) }
        }
    }

    func testStopLimitBeginsOnlyAfterOBSAcceptsTheRequest() async throws {
        let client = Recorder()
        let reply = await client.holdStopReply()
        defer { reply.finish(); time.finish() }
        let director = try await record(client)
        director.showEnded()
        try await time.until("StopRecord sent, reply withheld") { await client.waitingForStopReply }
        XCTAssertTrue(time.pending.isEmpty, "Sending StopRecord must not arm the confirmation timer")
        time.advance(by: .seconds(4))
        let stillWaiting = await client.waitingForStopReply
        XCTAssertTrue(stillWaiting)
        XCTAssertTrue(time.pending.isEmpty)
        XCTAssertEqual(director.outputStatus, .stopping)
        XCTAssertTrue(director.showInProgress)
        XCTAssertNil(director.lastWarning)
        XCTAssertNil(director.stopActions)
        reply.finish()
        try await waitForStop(client, on: director)
        XCTAssertNil(director.lastWarning)
        time.advance(by: .milliseconds(1))
        try await time.until("three seconds after the reply") { director.stopActions == .confirm }
        XCTAssertEqual(director.lastWarning, .verifyStopped([.record]))
        await client.reportStopped()
        try await time.until("late STOPPED cleared the warning") { !director.showInProgress }
        XCTAssertNil(director.lastWarning)
        XCTAssertNil(director.stopActions)
    }

    func testARetryOBSAcceptsNoLongerAsksTheOwner() async throws {
        let client = Recorder()
        defer { time.finish() }
        let director = try await record(client)
        await client.refuseStop(true)
        director.showEnded()
        try await time.until("StopRecord refused") { director.stopActions == .retryOrConfirm }
        XCTAssertEqual(director.lastWarning, .verifyStopped([.record]))
        XCTAssertTrue(time.pending.isEmpty)
        await client.refuseStop(false)
        director.retryStop()
        try await waitForStop(client, on: director, attempt: 2)
        XCTAssertNil(director.lastWarning)
        // OBS still has only so long to report it.
        time.advance(by: .milliseconds(1))
        try await time.until("retry reached the stop limit") { director.stopActions == .confirm }
        XCTAssertEqual(director.lastWarning, .verifyStopped([.record]))
        await client.reportStopped()
        try await time.until("retry accepted late STOPPED") { !director.showInProgress }
        XCTAssertNil(director.lastWarning)
    }

    func testWaitingForOBSKeepsAnUnrelatedWarning() async throws {
        let client = Recorder()
        defer { time.finish() }
        let director = try await record(client)
        await client.refuseText()
        await director.caption(speaker: "Fixture", line: "Line")
        let warning = OBSWarning.inputUpdateFailed(name: OBSProtocol.chatInput, cause: .client(.timedOut("SetInputSettings")))
        XCTAssertEqual(director.lastWarning, warning)
        director.showEnded()
        try await waitForStop(client, on: director)
        XCTAssertEqual(director.lastWarning, warning)
        await client.reportStopped()
        try await time.until("STOPPED after failed caption") { !director.showInProgress && self.time.pending.isEmpty }
    }

    func testLosingOBSWhileItStopsAsksAtOnce() async throws {
        let client = Recorder()
        defer { time.finish() }
        let director = try await record(client)
        director.showEnded()
        try await waitForStop(client, on: director)
        await client.lose()
        try await time.until("disconnect before the stop limit") { director.stopActions == .confirm }
        XCTAssertEqual(director.outputStatus, .disconnected)
        XCTAssertEqual(director.lastWarning, .verifyStopped([.record]))
        director.confirmOutputsStopped()
        XCTAssertFalse(director.showInProgress)
        try await time.until("confirmation cancelled the timer") { self.time.pending.isEmpty }
    }
}
