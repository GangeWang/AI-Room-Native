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
        }
        func reportStopped() { report(.stopped) }
        func lose() { onLost?() }
        func refuseStop(_ refuse: Bool) { refusesStop = refuse }
        func refuseText() { refusesText = true }
        private func report(_ state: OBSOutputEvent.State) {
            onEvent?(OBSOutputEvent(output: .record, state: state, lifecycle: lifecycle))
        }
    }

    private func record(_ client: Recorder, limit: Duration) async throws -> OBSShowDirector {
        let director = OBSShowDirector(client: client, applicationAudioID: nil, stopLimit: limit, writeBackground: { _, _ in "" })
        try await startShow(on: director)
        return director
    }

    private func startShow(on director: OBSShowDirector) async throws {
        director.showStarted(OBSSettings(enabled: true, output: .record), topic: "fixture")
        try await wait { director.outputStatus == .active([.record]) }
    }

    private func wait(_ met: () async -> Bool) async throws {
        for _ in 0..<600 {
            if await met() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out")
    }

    func testAnOrdinaryStopNeverAsksTheOwnerToCheckOBS() async throws {
        let client = Recorder()
        let director = try await record(client, limit: .seconds(5))
        var asked = false, seen: [OBSOutputStatus] = []
        director.onChange = { [weak director] in
            guard let director else { return }
            if director.stopActions != nil || director.lastWarning != nil { asked = true }
            if let status = director.outputStatus, seen.last != status { seen.append(status) }
        }
        director.showEnded()
        try await wait { await client.stops == 1 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(director.outputStatus, .stopping)
        XCTAssertTrue(director.showInProgress, "The show is not over until OBS says so")
        await client.reportStopped()
        try await wait { !director.showInProgress }
        XCTAssertFalse(asked)
        XCTAssertFalse(seen.contains(.awaitingStop), "\(seen)")
        XCTAssertEqual(director.outputStatus, .stopped([.record]))
    }

    func testAStopOBSNeverConfirmsAsksTheOwner() async throws {
        let client = Recorder()
        let director = try await record(client, limit: .milliseconds(150))
        for show in 1...2 {
            director.showEnded()
            try await wait { await client.stops == show }
            XCTAssertNil(director.stopActions, "Show \(show) starts waiting afresh")
            try await wait { director.stopActions == .confirm }
            XCTAssertEqual(director.outputStatus, .awaitingStop)
            XCTAssertEqual(director.lastWarning, .verifyStopped([.record]))
            // A late report still settles it.
            await client.reportStopped()
            try await wait { !director.showInProgress }
            XCTAssertNil(director.stopActions)
            XCTAssertNil(director.lastWarning)
            if show == 1 { try await startShow(on: director) }
        }
    }

    func testARetryOBSAcceptsNoLongerAsksTheOwner() async throws {
        let client = Recorder()
        let director = try await record(client, limit: .milliseconds(300))
        await client.refuseStop(true)
        director.showEnded()
        try await wait { director.stopActions == .retryOrConfirm }
        XCTAssertEqual(director.lastWarning, .verifyStopped([.record]))
        await client.refuseStop(false)
        director.retryStop()
        try await wait { await client.stops == 2 && director.lastWarning == nil }
        XCTAssertEqual(director.outputStatus, .stopping)
        XCTAssertNil(director.stopActions)
        // OBS still has only so long to report it.
        try await wait { director.stopActions == .confirm }
        XCTAssertEqual(director.lastWarning, .verifyStopped([.record]))
        await client.reportStopped()
        try await wait { !director.showInProgress }
        XCTAssertNil(director.lastWarning)
    }

    func testWaitingForOBSKeepsAnUnrelatedWarning() async throws {
        let client = Recorder()
        let director = try await record(client, limit: .seconds(60))
        await client.refuseText()
        await director.caption(speaker: "Fixture", line: "Line")
        let warning = OBSWarning.inputUpdateFailed(name: OBSProtocol.chatInput, cause: .client(.timedOut("SetInputSettings")))
        XCTAssertEqual(director.lastWarning, warning)
        director.showEnded()
        try await wait { await client.stops == 1 }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(director.outputStatus, .stopping)
        XCTAssertEqual(director.lastWarning, warning)
        await client.reportStopped()
        try await wait { !director.showInProgress }
    }

    func testLosingOBSWhileItStopsAsksAtOnce() async throws {
        let client = Recorder()
        let director = try await record(client, limit: .seconds(60))
        director.showEnded()
        try await wait { await client.stops == 1 }
        await client.lose()
        try await wait { director.stopActions == .confirm }
        XCTAssertEqual(director.outputStatus, .disconnected)
        XCTAssertEqual(director.lastWarning, .verifyStopped([.record]))
        director.confirmOutputsStopped()
        XCTAssertFalse(director.showInProgress)
    }
}
