import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import XCTest

@MainActor
final class StudioSessionTests: XCTestCase {
    private var fixture: StudioFixture!
    private var bench: RoomBench!
    private var show: [String: Any] { bench.object("show") }
    private var obs: [String: Any] { bench.object("obs") }
    private var recorder: StudioFixture.Recorder { fixture.recorder }
    private var run: String { show["run"] as? String ?? "" }

    override func setUp() async throws {
        fixture = StudioFixture()
        bench = try await RoomBench("live", state: StudioFixture.state(output: .record), studio: fixture.studio)
    }

    override func tearDown() async throws {
        bench.host.live.stop()
        await recorder.finish()
        await fixture.studio.obs.disconnect()
        bench.close()
    }

    private func startValues() -> [String: Any] {
        ["run": run, "topic": show["topic"] ?? "", "hosts": show["hosts"] ?? [], "output": "record", "port": 4455]
    }

    private func begin() async throws {
        let oldID = run
        try await bench.call("live.start", startValues())
        _ = try await bench.asked(1)
        try await bench.wait("output owned and visible") {
            self.fixture.studio.obs.outputStatus == .active([.record])
                && self.show["active"] as? Bool == true && self.run != oldID
        }
    }

    private func pending() async throws {
        try await bench.call("live.stop", ["run": run])
        try await bench.wait("needs confirmation") {
            self.obs["canConfirm"] as? Bool == true && self.show["active"] as? Bool == false
        }
    }

    func testStaleStartCannotChangeOutputPortTopicOrParticipants() async throws {
        let before = startValues()
        for (field, replacement) in [("output", "stream"), ("topic", "stale"), ("run", UUID().uuidString),
                                     ("port", 4888), ("hosts", [String]())] as [(String, Any)] {
            var stale = before
            stale[field] = replacement
            try await bench.refused("live.start", stale, code: "showChanged")
        }
        try await bench.call("stage.obs", ["output": "streamAndRecord"])
        try await bench.refused("live.start", before, code: "showChanged")
        let calls = await recorder.attempts
        XCTAssertEqual(calls, 0)
        XCTAssertTrue(bench.runner.calls.isEmpty)
    }

    func testUnconfirmedOutputBlocksNextShowRestoreAndQuitUntilOwnerChecks() async throws {
        let backup = try XCTUnwrap(bench.host.state.persistence?.backup())
        try await bench.call("settings.previewFile", ["path": backup.path])
        try await begin()
        try await pending()
        let oldID = run
        XCTAssertEqual(obs["canRetry"] as? Bool, true)
        XCTAssertEqual(show["canStart"] as? Bool, false)
        try await bench.sample("live-obs-needs-check")
        try await bench.refused("live.start", startValues(), code: "busy")
        try await bench.refused("stage.disconnectOBS", code: "busy")
        try await bench.refused("settings.restoreBackup", ["id": backup.path], code: "busy")
        for forced in [false, true] {
            let response = try await bench.call("quit", ["force": forced])
            XCTAssertEqual(response["reason"] as? String, "obsPending")
        }
        try await bench.refused("live.confirmStop", ["run": oldID], code: "showChanged")
        try await bench.refused("live.confirmStop", ["run": oldID, "confirmed": false], code: "showChanged")
        try await bench.refused("live.confirmStop", ["run": UUID().uuidString, "confirmed": true], code: "showChanged")
        XCTAssertTrue(fixture.studio.obs.showInProgress)
        try await bench.call("live.retryStop", ["run": oldID])
        try await bench.wait("retry answered") { self.fixture.studio.obs.canRetryStop }
        let attempts = await recorder.stops
        XCTAssertEqual(attempts, 2)
        try await bench.call("live.confirmStop", ["run": oldID, "confirmed": true])
        try await bench.wait("ready") { self.show["canStart"] as? Bool == true }
        XCTAssertFalse(fixture.studio.obs.showInProgress)
        try await bench.refused("live.confirmStop", ["run": oldID, "confirmed": true], code: "showChanged")
        let starts = await recorder.starts
        XCTAssertEqual(starts, 1)
    }

    func testStoppingAndManualCheckStillWorkWhenStorageFailsAndOBSDisconnects() async throws {
        try await begin()
        bench.host.state.storageAvailable = false
        await recorder.loseConnection()
        try await bench.wait("disconnected") { self.obs["connection"] as? String == "failed" }
        try await pending()
        XCTAssertEqual(obs["canRetry"] as? Bool, false)
        try await bench.refused("live.retryStop", ["run": run], code: "showChanged")
        try await bench.call("live.confirmStop", ["run": run, "confirmed": true])
        XCTAssertFalse(fixture.studio.obs.showInProgress)
        XCTAssertFalse(bench.host.live.isRunning)
        let attempts = await recorder.stops
        XCTAssertEqual(attempts, 0)
    }

    func testClosingInputRequestsAStopAndDoesNotPretendOBSConfirmedIt() async throws {
        try await begin()
        await bench.simulateEOF()
        let attempts = await recorder.stops
        XCTAssertEqual(attempts, 1)
        XCTAssertTrue(fixture.studio.obs.showInProgress)
        XCTAssertNotNil(fixture.studio.obs.stopActions)
        await recorder.finish()
        try await bench.wait("late STOPPED") { !self.fixture.studio.obs.showInProgress }
    }
}
