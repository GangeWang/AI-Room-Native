#if os(Windows)
import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import XCTest

/// The host process exits as soon as finishAfterEOF returns. Inspect the fake
/// peer *at that moment*, never after allowing it to deliver a last event.
@MainActor
final class LiveExitTests: XCTestCase {
    private typealias Output = OBSOutputEvent.Output
    private var bench: RoomBench!
    private var obs: OBSShowDirector!
    private var peer: ClosingPeer!

    override func tearDown() async throws {
        if let peer { await peer.release() }
        if let bench { bench.host.live.stop() }
        if let obs { await obs.disconnect() }
        bench?.close()
    }

    private func start(_ mode: ClosingPeer.Mode, _ requested: OBSSettings.Output) async throws {
        peer = ClosingPeer(mode)
        obs = OBSShowDirector(client: peer, applicationAudioID: nil, stopLimit: .milliseconds(80),
                              writeBackground: { _, _ in XCTFail("No scene work"); return "" })
        let studio = HostStudio(stage: StudioFixture().studio.stage, obs: obs, hasBody: false, voices: { [] })
        bench = try await RoomBench("live", state: StudioFixture.state(output: requested), studio: studio)
        let show = bench.object("show")
        try await bench.call("live.start", ["run": show["run"] ?? "", "topic": show["topic"] ?? "",
                                             "hosts": show["hosts"] ?? [], "port": 4455, "output": requested.rawValue])
        // Until the page has the new show, it still gives the identifier of the one before.
        try await bench.wait("the new show") { bench.object("show")["run"] as? String != show["run"] as? String }
        if mode == .heldStart {
            for _ in 0..<500 {
                if await peer.waiting { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTFail("No pending stream start")
        } else {
            _ = try await bench.asked(1)
        }
    }

    private func checkLateStart(_ mode: ClosingPeer.Mode) async throws {
        try await start(mode, .record)
        let late = Task { [peer] in
            try await Task.sleep(for: .milliseconds(180))
            await peer?.completeStart()
        }
        defer { late.cancel() }
        await bench.simulateEOF()
        let stops = await peer.stops
        XCTAssertEqual(stops, [.record], "EOF must leave enough time to pair this start with a stop.")
        XCTAssertEqual(obs.outputStatus, .stopped([.record]))
        XCTAssertFalse(obs.showInProgress)
    }

    func testEOFAfterAcceptanceWaitsForLateStarted() async throws { try await checkLateStart(.lateStarted) }
    func testEOFAfterStartedWaitsForLateAcceptance() async throws { try await checkLateStart(.lateReply) }

    private func checkHeldStream(_ mode: ClosingPeer.Mode, expected: Set<Output>) async throws {
        try await start(mode, .streamAndRecord)
        let began = ContinuousClock.now
        await bench.simulateEOF()
        let elapsed = began.duration(to: .now)
        let stops = await peer.stops
        XCTAssertEqual(Set(stops), expected, "An unresponsive stream must not strand the recording.")
        XCTAssertEqual(stops.count, expected.count, "At most one stop per owned output.")
        XCTAssertTrue(obs.showInProgress, "An unacknowledged stream is never marked as stopped.")
        XCTAssertNotEqual(obs.outputStatus, .confirmed)
        XCTAssertLessThan(elapsed, .milliseconds(1700), "The bench uses a one-second grace period.")
    }

    func testBlockedStreamStopDoesNotHideTheRecording() async throws {
        try await checkHeldStream(.heldStop, expected: [.record, .stream])
    }

    func testBlockedStreamStatusDoesNotHideTheRecording() async throws {
        try await checkHeldStream(.heldStatus, expected: [.record])
    }

    func testOutstandingStreamStartDoesNotBlockStoppingTheOwnedRecording() async throws {
        try await checkHeldStream(.heldStart, expected: [.record])
    }

    func testLateRecordingStartsWhileStreamStopIsAlreadyBlocked() async throws {
        try await checkHeldStream(.lateRecording, expected: [.record, .stream])
    }

    func testLateRecordingDoesNotIssueAnotherStreamStatusQuery() async throws {
        try await checkHeldStream(.overlap, expected: [.record])
        let reads = await peer.streamChecks
        XCTAssertEqual(reads, 1, "The stream still has its first check in flight.")
    }

    func testMissingStartedDoesNotGrantPermissionToStopOrWaitForever() async throws {
        try await start(.lateStarted, .record)
        let began = ContinuousClock.now
        await bench.simulateEOF()
        let elapsed = began.duration(to: .now)
        let stops = await peer.stops
        XCTAssertTrue(stops.isEmpty)
        XCTAssertEqual(obs.stopActions, .confirm)
        XCTAssertTrue(obs.showInProgress)
        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(900))
        XCTAssertLessThan(elapsed, .milliseconds(1700))
    }

    func testStartedWithoutStartingIsNotOursToStop() async throws {
        try await start(.manualStart, .record)
        let began = ContinuousClock.now
        await bench.simulateEOF()
        let elapsed = began.duration(to: .now)
        let stops = await peer.stops
        XCTAssertTrue(stops.isEmpty)
        XCTAssertEqual(obs.stopActions, .confirm)
        XCTAssertTrue(obs.showInProgress)
        XCTAssertLessThan(elapsed, .milliseconds(750))
    }

    func testExistingStreamIsUntouchedAndConfirmedExitDoesNotSpendTheGracePeriod() async throws {
        try await start(.existingStream, .streamAndRecord)
        let began = ContinuousClock.now
        await bench.simulateEOF()
        let elapsed = began.duration(to: .now)
        let starts = await peer.starts, stops = await peer.stops
        XCTAssertEqual(starts, [.record])
        XCTAssertEqual(stops, [.record])
        XCTAssertFalse(obs.showInProgress)
        XCTAssertLessThan(elapsed, .milliseconds(750))
    }

    func testExplicitQuitCannotConfirmAFailedStopEvenWithForce() async throws {
        try await start(.failedStop, .record)
        let run = try XCTUnwrap(bench.object("show")["run"] as? String)
        let active = try await bench.call("quit", ["force": true])
        XCTAssertEqual(active["reason"] as? String, "liveActive")
        try await bench.call("live.stop", ["run": run])
        try await bench.wait("manual decision") { self.obs.canRetryStop && !self.bench.host.live.isRunning }
        for force in [false, true] {
            let answer = try await bench.call("quit", ["force": force])
            XCTAssertEqual(answer["reason"] as? String, "obsPending")
            XCTAssertTrue(obs.showInProgress)
            XCTAssertNotEqual(obs.outputStatus, .confirmed)
        }
        await bench.simulateEOF()
        let stops = await peer.stops
        XCTAssertEqual(stops, [.record], "No automatic retry or confirmation.")
        XCTAssertTrue(obs.showInProgress)
        XCTAssertTrue(obs.canRetryStop)
    }
}

/// No sockets, device calls or processes. Only the test decides when an
/// outstanding request, its result, and the matching lifecycle may settle.
private actor ClosingPeer: OBSControlClient {
    typealias Output = OBSOutputEvent.Output
    enum Mode {
        case lateStarted, lateReply, existingStream, manualStart, lateRecording
        case heldStart, heldStop, heldStatus, failedStop, overlap
    }
    let mode: Mode
    private var lifetimes: [Output: UUID] = [:]
    private var event: (@Sendable (OBSOutputEvent) -> Void)?
    private var answer: (@Sendable (OBSStartReply) -> Void)?
    private var released = false
    private(set) var waiting = false
    private(set) var streamChecks = 0
    private(set) var starts: [Output] = []
    private(set) var stops: [Output] = []

    init(_ mode: Mode) { self.mode = mode }

    func release() { released = true }
    private func hold() async {
        waiting = true
        let deadline = ContinuousClock.now + .seconds(3)
        while !released && !Task.isCancelled && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func connect(port: Int, password: String, timeout: TimeInterval) async throws -> String { "fixture" }
    func disconnect() async {}
    func setOnConnectionLost(_ handler: (@Sendable () -> Void)?) async {}
    func setOnOutputEvent(_ handler: (@Sendable (OBSOutputEvent) -> Void)?) async { event = handler }

    func request(_ type: String, _ data: [String: JSONValue], timeout: TimeInterval) async throws -> JSONValue {
        if type == "GetCurrentProgramScene" { return .object(["currentProgramSceneName": .string(OBSProtocol.sceneName)]) }
        if type == "GetStreamStatus" {
            if (mode == .heldStatus || mode == .overlap) && lifetimes[.stream] != nil {
                streamChecks += 1
                if mode == .overlap && streamChecks == 1 {
                    event?(.init(output: .record, state: .started, lifecycle: lifetimes[.record]))
                }
                await hold()
                throw OBSError.timedOut(type)
            }
            return .object(["outputActive": .bool(mode == .existingStream || lifetimes[.stream] != nil)])
        }
        if type == "GetRecordStatus" { return .object(["outputActive": .bool(lifetimes[.record] != nil)]) }
        return .object([:])
    }

    func startOutput(_ kind: Output, timeout: TimeInterval,
                     onReply: @escaping @Sendable (OBSStartReply) -> Void) async throws {
        starts.append(kind)
        let lifetime = UUID()
        lifetimes[kind] = lifetime
        if mode != .manualStart { event?(.init(output: kind, state: .starting, lifecycle: lifetime)) }
        if mode == .heldStart && kind == .stream {
            await hold()
            throw OBSError.timedOut("StartStream")
        }
        let late = kind == .record && [.lateStarted, .lateRecording, .overlap].contains(mode)
        if !late {
            event?(.init(output: kind, state: .started, lifecycle: lifetime))
        }
        if mode == .lateReply {
            answer = onReply
            throw OBSError.timedOut("StartRecord")
        }
        onReply(.accepted)
    }

    func completeStart() {
        if mode == .lateStarted { event?(.init(output: .record, state: .started, lifecycle: lifetimes[.record])) }
        if mode == .lateReply { answer?(.accepted) }
    }

    func stopOutput(_ kind: Output, lifecycle: UUID, timeout: TimeInterval) async throws {
        guard lifetimes[kind] == lifecycle else { XCTFail("Not an owned lifecycle"); throw OBSError.disconnected }
        stops.append(kind)
        if mode == .lateRecording && kind == .stream {
            event?(.init(output: .record, state: .started, lifecycle: lifetimes[.record]))
        }
        if (mode == .heldStop || mode == .lateRecording) && kind == .stream {
            await hold()
            throw OBSError.timedOut("StopStream")
        }
        if mode == .failedStop { throw OBSError.timedOut("StopRecord") }
        lifetimes[kind] = nil
        event?(.init(output: kind, state: .stopped, lifecycle: lifecycle))
    }
}
#endif
