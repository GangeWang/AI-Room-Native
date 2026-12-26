import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import XCTest

@MainActor
final class LiveControlsTests: XCTestCase {
    private var fixture: StudioFixture!
    private var bench: RoomBench!
    private let claude = MemberID.claude.rawValue
    private let codex = MemberID.codex.rawValue
    private var settings: LiveStageSettings { bench.host.archive.liveStage }

    override func setUp() async throws {
        fixture = StudioFixture()
        bench = try await RoomBench("live", state: StudioFixture.state(), studio: fixture.studio)
    }

    override func tearDown() async throws {
        fixture.speech.stop()
        fixture.studio.stage.leaveStudio()
        await fixture.studio.obs.disconnect()
        bench.close()
    }

    private func connect() async throws {
        try await bench.call("stage.set", ["vts": true, "speech": true])
        try await bench.call("stage.obs", ["enabled": true, "output": "record", "password": "SYNTHETIC-OBS-ONLY"])
        try await bench.call("stage.connectOBS")
        try await bench.call("stage.connect", ["agent": claude])
        try await bench.wait("connected") {
            self.fixture.studio.stage.isConnected(.claude) &&
            self.fixture.studio.stage.hotkeys(.claude).count == 2 &&
            self.bench.object("obs")["connection"] as? String == "connected"
        }
    }

    func testAStudioGrantReceivedAfterSavingStopsCannotChangeMemoryOnlySettings() async throws {
        try await bench.call("stage.set", ["vts": true])
        fixture.grants.paused = true
        defer { fixture.grants.paused = false }
        try await bench.call("stage.connect", ["agent": claude])
        try await bench.wait("awaiting approval") { self.fixture.grants.awaiting }
        bench.host.state.storageAvailable = false
        bench.host.state.memoryOnly = true
        fixture.grants.paused = false
        try await bench.wait("approval settled") { !self.fixture.studio.stage.isBusy(.claude) }
        XCTAssertTrue(settings.character(.claude).vtsToken.isEmpty)
        XCTAssertFalse(fixture.studio.stage.isConnected(.claude))
        XCTAssertTrue(fixture.studio.stage.models(.claude).isEmpty)
    }

    // Keep the store writable at preflight, then fail the actual file replacement.
    private func blockNextSave() throws -> () throws -> Void {
        let file = bench.data.appendingPathComponent("state.aesgcm")
        let saved = bench.root.appendingPathComponent("before-stage")
        let obstruction = bench.root.appendingPathComponent("obstruction")
        try FileManager.default.moveItem(at: file, to: saved)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        return {
            try FileManager.default.moveItem(at: file, to: obstruction)
            try FileManager.default.moveItem(at: saved, to: file)
        }
    }

    func testFailedModelSaveKeepsThePreviousModelOnStageAndOnRetry() async throws {
        fixture.grants.currentModel = "original"
        try await connect()
        let stage = fixture.studio.stage
        let before = settings.character(.claude)
        let request = ["agent": claude, "id": "sample-model"]
        let unblock = try blockNextSave()
        try await bench.refused("stage.model", request, code: "notSaving")
        try await bench.wait("model command settled") { !stage.isBusy(.claude) }
        XCTAssertTrue(bench.host.state.lastSaveFailed)
        XCTAssertTrue(stage.isConnected(.claude))
        XCTAssertEqual(fixture.grants.modelLoads, 0)
        XCTAssertEqual(fixture.grants.currentModel, "original")
        XCTAssertEqual(settings.character(.claude).vtsModelID, before.vtsModelID)
        XCTAssertEqual(settings.character(.claude).vtsModelName, before.vtsModelName)

        // The live connection caches its selection separately from the archive.
        try XCTUnwrap(fixture.grants.dropLastLink)()
        try await bench.wait("retry after failed model choice") { stage.isBusy(.claude) }
        try await bench.wait("original model reconnected") { stage.isConnected(.claude) && !stage.isBusy(.claude) }
        XCTAssertEqual(fixture.grants.modelLoads, 0)
        XCTAssertEqual(fixture.grants.currentModel, "original")

        try unblock()
        XCTAssertTrue(bench.host.state.persistConfirmed())
        let saved = try HostBench.store(bench.data).load()
        XCTAssertEqual(saved.liveStage.character(.claude).vtsModelID, before.vtsModelID)
        try await bench.call("stage.model", request)
        try await bench.wait("saved model loaded") { !stage.isBusy(.claude) }
        XCTAssertEqual(fixture.grants.modelLoads, 1)
        XCTAssertEqual(fixture.grants.currentModel, "sample-model")
        XCTAssertEqual(settings.character(.claude).vtsModelID, "sample-model")
    }

    func testFailedGrantSaveDropsOnlyTheNewLinkAndAsksAgainOnRetry() async throws {
        try await connect()
        let stage = fixture.studio.stage
        let first = settings.character(.claude)
        fixture.grants.paused = true
        defer { fixture.grants.paused = false }
        try await bench.call("stage.connect", ["agent": codex])
        try await bench.wait("second approval requested") { self.fixture.grants.awaiting }
        let unblock = try blockNextSave()
        XCTAssertFalse(bench.host.state.lastSaveFailed)
        fixture.grants.paused = false
        try await bench.wait("approval settled") { !stage.isBusy(.codex) }
        XCTAssertTrue(bench.host.state.lastSaveFailed)
        XCTAssertEqual(fixture.grants.requested, 2)
        XCTAssertFalse(stage.isConnected(.codex))
        XCTAssertTrue(stage.models(.codex).isEmpty)
        XCTAssertTrue(stage.hotkeys(.codex).isEmpty)
        XCTAssertTrue(settings.character(.codex).vtsToken.isEmpty)
        XCTAssertTrue(stage.isConnected(.claude))
        XCTAssertTrue(first == settings.character(.claude))
        XCTAssertTrue(fixture.studio.obs.isConnected)

        try unblock()
        XCTAssertTrue(bench.host.state.persistConfirmed())
        let saved = try HostBench.store(bench.data).load()
        XCTAssertTrue(saved.liveStage.character(.codex).vtsToken.isEmpty)
        try await bench.call("stage.connect", ["agent": codex])
        try await bench.wait("fresh approval") { stage.isConnected(.codex) }
        XCTAssertEqual(fixture.grants.requested, 3)
        XCTAssertFalse(settings.character(.codex).vtsToken.isEmpty)
        XCTAssertTrue(stage.isConnected(.claude))
    }

    func testStoppingWritesStillAllowsDisconnectWithoutForgettingSavedEndpoints() async throws {
        try await connect()
        let before = settings
        bench.host.state.storageAvailable = false
        bench.host.state.memoryOnly = true
        try await bench.refused("stage.forget", ["agent": claude], code: "notSaving")
        try await bench.refused("stage.obs", ["clearPassword": true], code: "notSaving")
        try await bench.call("stage.disconnect", ["agent": claude])
        try await bench.call("stage.disconnectOBS")
        XCTAssertFalse(fixture.studio.stage.isConnected(.claude))
        XCTAssertFalse(fixture.studio.obs.isConnected)
        XCTAssertTrue(settings == before)
        try await bench.refused("stage.connect", ["agent": claude], code: "notSaving")
        try await bench.refused("stage.connectOBS", code: "notSaving")
    }

    func testRehearsalStoppedBeforeItsFirstTickNeverSpeaks() async throws {
        var setup = settings
        setup.speechEnabled = true
        let stage = fixture.studio.stage
        stage.rehearse(.claude, name: "測試", stage: setup, language: .english, script: "should never speak")
        XCTAssertTrue(stage.isRehearsing)
        stage.stop()
        try await bench.wait("rehearsal cancelled") { !stage.isRehearsing }
        XCTAssertTrue(fixture.speech.spoken.isEmpty)
    }

    func testVoiceCatalogueRehearsalAndParametersUseOnlyTheSelectedMember() async throws {
        XCTAssertTrue(bench.list("voices").isEmpty)
        try await bench.refused("stage.rehearse", ["agent": claude, "script": "no voice"], code: "badStageValue")
        try await bench.call("stage.set", ["speech": true, "bodies": true])
        try await bench.call("stage.voices")
        try await bench.wait("voice list") { self.bench.list("voices").count == 1 }
        let other = settings.character(.codex)
        try await bench.refused("stage.character", ["agent": claude, "voice": "unknown"], code: "badStageValue")
        try await bench.call("stage.character", ["agent": claude, "voice": "fixture", "rate": 0.12, "pitch": 2.9, "mouth": "A!?_1"])
        let chosen = settings.character(.claude)
        XCTAssertEqual(chosen.voiceIdentifier, "fixture")
        XCTAssertEqual(chosen.speechRate, 0.3)
        XCTAssertEqual(chosen.pitch, 2.0)
        XCTAssertEqual(chosen.mouthParameter, "A_1")
        XCTAssertEqual(other, settings.character(.codex))
        fixture.speech.waiting = true
        try await bench.call("stage.rehearse", ["agent": claude, "script": "茶泡好了。"])
        try await bench.wait("speaking") { !self.fixture.speech.spoken.isEmpty }
        try await bench.refused("stage.rehearse", ["agent": codex, "script": "等一下"], code: "busy")
        try await bench.refused("stage.obs", ["enabled": true], code: "busy")
        try await bench.wait("disabled") { self.bench.object("show")["canStart"] as? Bool == false }
        bench.host.state.storageAvailable = false
        try await bench.call("stage.stopRehearsal")
        try await bench.wait("stopped") { !self.fixture.studio.stage.isRehearsing }
        XCTAssertEqual(fixture.speech.spoken, ["茶泡好了。"])
    }

    func testUnexpectedDisconnectCanBeCancelledBeforeAnotherPortIsOpened() async throws {
        try await connect()
        let stage = fixture.studio.stage
        try await bench.call("stage.connect", ["agent": codex])
        try await bench.wait("second avatar ready") { stage.hotkeys(.codex).count == 2 && stage.isConnected(.codex) }
        try XCTUnwrap(fixture.grants.dropLastLink)()
        try await bench.wait("retrying") {
            self.bench.list("members").contains { $0["connection"] as? String == "reconnecting" }
        }
        XCTAssertTrue(stage.isConnected(.claude))
        XCTAssertTrue(stage.isBusy(.codex))
        XCTAssertEqual(bench.object("show")["canStart"] as? Bool, false)
        try await bench.refused("stage.connect", ["agent": codex], code: "busy")
        try await bench.sample("live-stage-reconnecting")
        try await bench.call("stage.disconnect", ["agent": codex])
        try await bench.call("stage.character", ["agent": codex, "port": 8250])
        try await bench.call("stage.connect", ["agent": codex])
        try await bench.wait("changed port ready") { stage.isConnected(.codex) && !stage.isBusy(.codex) }
        try await Task.sleep(for: .milliseconds(1100))
        XCTAssertTrue(stage.isConnected(.codex))
        XCTAssertEqual(settings.character(.codex).vtsPort, 8250)
        XCTAssertTrue(stage.isConnected(.claude))
    }

    func testDeviceEventsAndModelsAreVisibleWithoutLeakingCredentials() async throws {
        try await connect()
        let stage = fixture.studio.stage
        XCTAssertEqual(settings.character(.claude).vtsToken, "SYNTHETIC-VTS-ONLY")
        XCTAssertEqual(settings.obs.password, "SYNTHETIC-OBS-ONLY")
        try await bench.call("stage.obs", ["password": "", "notes": false])
        XCTAssertFalse(settings.obs.notes)
        XCTAssertEqual(settings.obs.password, "SYNTHETIC-OBS-ONLY")
        try await bench.call("stage.refresh", ["agent": claude])
        try await bench.refused("stage.model", ["agent": claude, "id": "unknown"], code: "badStageValue")
        try await bench.call("stage.model", ["agent": claude, "id": "sample-model"])
        try await bench.wait("model loaded") { !stage.isBusy(.claude) }
        XCTAssertEqual(settings.character(.claude).vtsModelName, "sample-model")
        try await bench.refused("stage.hotkey", ["agent": claude, "emotion": "neutral", "id": "key-happy"], code: "badStageValue")
        try await bench.refused("stage.hotkey", ["agent": claude, "emotion": "happy", "id": "unknown"], code: "badStageValue")
        try await bench.call("stage.match", ["agent": claude])
        try await bench.call("stage.hotkey", ["agent": claude, "emotion": "shy", "id": "key-shy"])
        XCTAssertEqual(settings.character(.claude).emotionHotkeys["shy"], "key-shy")
        XCTAssertTrue(settings.character(.codex).emotionHotkeys.isEmpty)
        try await bench.call("stage.voices")
        try await bench.call("stage.scene")
        try await bench.wait("scene result") { self.bench.object("obs")["scene"] is String }
        try await bench.wait("VTS display") { self.bench.list("members").contains { $0["hasToken"] as? Bool == true } }
        let wire = String(decoding: try JSONSerialization.data(withJSONObject: bench.client.lines), as: UTF8.self)
        for secret in ["SYNTHETIC-VTS-ONLY", "SYNTHETIC-OBS-ONLY", "vtsToken", #""password""#] {
            XCTAssertFalse(wire.contains(secret))
        }
        try await bench.call("stage.obs", ["notes": true])
        try await bench.call("stage.set", ["bodies": true])
        try await bench.sample("live-stage")
        try await bench.call("stage.forget", ["agent": claude])
        XCTAssertEqual(settings.character(.claude).vtsToken, "")
        XCTAssertFalse(stage.isConnected(.claude))
        try await bench.call("stage.obs", ["clearPassword": true])
        XCTAssertEqual(settings.obs.password, "")
        XCTAssertFalse(fixture.studio.obs.isConnected)
    }

    func testChangingEitherEndpointForgetsItsGrantAndDisallowsAmbiguousAvatarPorts() async throws {
        try await connect()
        try await bench.refused("stage.obs", ["port": 80], code: "badStageValue")
        try await bench.refused("stage.character", ["agent": claude, "port": 66_000], code: "badStageValue")
        try await bench.refused("stage.obs", ["password": String(repeating: "a", count: 257)], code: "badStageValue")
        try await bench.call("stage.obs", ["port": 4555])
        XCTAssertTrue(settings.obs.password.isEmpty)
        XCTAssertFalse(fixture.studio.obs.isConnected)
        XCTAssertFalse(settings.character(.claude).vtsToken.isEmpty)
        try await bench.call("stage.character", ["agent": claude, "port": settings.character(.codex).vtsPort])
        XCTAssertTrue(settings.character(.claude).vtsToken.isEmpty)
        XCTAssertFalse(fixture.studio.stage.isConnected(.claude))
        try await bench.refused("stage.launch", code: "duplicatePort")
        try await bench.refused("stage.connect", ["agent": claude], code: "duplicatePort")
        try await bench.call("stage.character", ["agent": claude, "avatar": false])
        try await bench.refused("stage.connect", ["agent": claude], code: "badStageValue")
        try await bench.call("stage.launch")
        XCTAssertNotNil(fixture.studio.stage.lastWarning)
    }

    func testRestoreDiscardsThePreviousConnectionAndAllOfItsModelChoices() async throws {
        let backup = try XCTUnwrap(bench.host.state.persistence?.backup())
        try await connect()
        XCTAssertTrue(fixture.studio.obs.isConnected)
        XCTAssertFalse(fixture.studio.stage.models(.claude).isEmpty)
        try await bench.call("settings.previewFile", ["path": backup.path])
        try await bench.call("settings.restoreBackup", ["id": backup.path])
        try await bench.wait("connections released") {
            !self.fixture.studio.settingUp && self.fixture.studio.obs.connection == .off
        }
        XCTAssertFalse(settings.vtsEnabled)
        XCTAssertTrue(fixture.studio.stage.models(.claude).isEmpty)
        XCTAssertTrue(fixture.studio.stage.hotkeys(.claude).isEmpty)
        XCTAssertFalse(fixture.studio.stage.isConnected(.claude))
        XCTAssertFalse(settings.obs.enabled)
        XCTAssertTrue(settings.obs.password.isEmpty)
    }

    func testConnectionFailureAndUnexpectedLossAreVisibleWithoutAnotherCommand() async throws {
        try await bench.call("stage.obs", ["enabled": true])
        try await bench.call("stage.connectOBS")
        try await bench.wait("connected") { self.bench.object("obs")["connection"] as? String == "connected" }
        await fixture.recorder.loseConnection()
        try await bench.wait("unexpected loss") { self.bench.object("obs")["connection"] as? String == "failed" }
        await fixture.recorder.refuseConnection()
        try await bench.call("stage.connectOBS")
        try await bench.wait("refused") {
            (self.bench.object("obs")["detail"] as? String ?? "").contains("密碼")
        }
        XCTAssertFalse(bench.host.live.isRunning)
    }
}
