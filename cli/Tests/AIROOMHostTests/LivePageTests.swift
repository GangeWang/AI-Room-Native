import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

@MainActor
final class LivePageTests: XCTestCase {
    private var fixture: StudioFixture!
    private var bench: RoomBench!
    private let claude = MemberID.claude.rawValue
    private let codex = MemberID.codex.rawValue

    private func open(_ state: SavedState? = nil) async throws {
        fixture = StudioFixture()
        bench = try await RoomBench("live", state: state ?? StudioFixture.state(), studio: fixture.studio)
    }

    override func tearDown() async throws {
        if let bench {
            bench.host.live.stop()
            fixture.speech.stop()
            fixture.studio.stage.leaveStudio()
            bench.close()
        }
    }

    private var host: WorkstationHost { bench.host }
    private var show: [String: Any] { bench.object("show") }
    private var obs: [String: Any] { bench.object("obs") }
    private var run: String { show["run"] as? String ?? "" }

    private func request() -> [String: Any] {
        let values = show
        var result: [String: Any] = ["run": run, "topic": values["topic"] ?? "", "hosts": values["hosts"] ?? []]
        if obs["enabled"] as? Bool == true {
            result["port"] = obs["port"]
            result["output"] = obs["output"]
        } else { result["output"] = "none" }
        return result
    }

    private func start() async throws {
        try await bench.wait("ready") { self.show["canStart"] as? Bool == true }
        let previous = run
        try await bench.call("live.start", request())
        try await bench.wait("on air") { self.show["active"] as? Bool == true && previous != self.run }
        _ = try await bench.asked(1)
    }

    private func stop() async throws {
        try await bench.call("live.stop", ["run": run])
        try await bench.wait("off air") { self.show["active"] as? Bool == false }
    }

    func testOpeningAndEditingDoNotCallAServiceOrCreateAnUnrequestedRoom() async throws {
        try await open(StudioFixture.state(ready: false))
        XCTAssertFalse(try XCTUnwrap(show["canStart"] as? Bool))
        XCTAssertEqual(Set(show["hosts"] as? [String] ?? []), Set([claude, codex]))
        XCTAssertNil(host.live.liveRoom)
        XCTAssertEqual(bench.list("entries").count, 0)
        try await bench.call("stage.set", ["bodies": true])
        try await bench.sample("empty-live")
        try await bench.sample("live-stage-off")
        try await bench.call("live.topic", ["text": "　 \n"])
        try await bench.refused("live.start", request().merging(["topic": "　 \n"]) { _, rhs in rhs }, code: "busy")
        let text = String(repeating: "茶", count: 1999) + "🫖"
        try await bench.call("live.topic", ["text": text + "尾"])
        XCTAssertEqual(host.archive.liveShow.topic, text)
        try await bench.call("live.pace", ["delay": -1, "turns": 1, "minutes": 241])
        XCTAssertEqual(host.archive.liveShow.turnDelaySeconds, 0)
        XCTAssertEqual(host.archive.liveShow.maxTurns, 2)
        XCTAssertEqual(host.archive.liveShow.maxDurationMinutes, 240)
        try await bench.call("live.pace", ["delay": 7, "turns": 81, "minutes": 125])
        try await bench.call("live.topic", ["text": "今天聊聊深夜茶館的菜單"])
        XCTAssertNil(host.live.liveRoom)
        try await bench.wait("saved") { self.show["turns"] as? Int == 81 && self.show["canStart"] as? Bool == true && self.show["topic"] as? String == "今天聊聊深夜茶館的菜單" }
        try await bench.sample("live-before-show")
        try await bench.call("live.host", ["agent": claude, "included": false])
        try await bench.call("live.host", ["agent": codex, "included": false])
        try await bench.wait("empty") { self.show["canStart"] as? Bool == false }
        try await bench.refused("live.start", request(), code: "busy")
        try await bench.call("live.host", ["agent": codex, "included": true])
        try await bench.wait("one host") { self.show["canStart"] as? Bool == true }
        XCTAssertEqual(host.live.liveRoom?.participants, [.codex])
        host.activity.roomRunning = true
        try await bench.wait("lounge has floor") { self.show["canStart"] as? Bool == false }
        try await bench.refused("live.start", request(), code: "busy")
        host.activity.roomRunning = false
        let saved = try HostBench.store(bench.data).load()
        XCTAssertEqual(saved.liveShow.maxDurationMinutes, 125)
        XCTAssertEqual(saved.liveShow.turnDelaySeconds, 7)
        XCTAssertEqual(saved.liveShow.maxTurns, 81)
        XCTAssertEqual(saved.rooms.first(where: \.isLiveRoom)?.participants, [.codex])
        XCTAssertTrue(bench.runner.calls.isEmpty)
        XCTAssertTrue(fixture.speech.spoken.isEmpty)
        let attempts = await fixture.recorder.attempts
        XCTAssertEqual(attempts, 0)
    }

    func testEnglishStageKeepsFiveHostsAndPaceLimits() async throws {
        var state = StudioFixture.state(output: .streamAndRecord)
        state.settings.language = .english
        state.liveShow.topic = "A test show with a long title and several hosts"
        state.liveShow.turnDelaySeconds = 180
        state.liveShow.maxDurationMinutes = 240
        state.liveShow.maxTurns = 300
        for (index, name) in ["Design and accessibility", "Research assistant", "Technical editor"].enumerated() {
            let id = MemberID(rawValue: "test-member-\(index)")
            state.addMember(MemberCard(id: UUID(), agent: id, executor: .codex, template: "codex", name: name))
        }
        try await open(state)
        XCTAssertEqual((show["hosts"] as? [String])?.count, 5)
        XCTAssertEqual(show["delay"] as? Int, 180)
        XCTAssertEqual(show["turns"] as? Int, 300)
        XCTAssertEqual(show["minutes"] as? Int, 240)
        try await bench.sample("live-before-english")
        try await bench.sample("live-stage-english")
    }

    func testConflictingAvatarPortsAreRefusedBeforeAnyTurn() async throws {
        var state = StudioFixture.state()
        state.liveStage.vtsEnabled = true
        state.liveStage.updateCharacter(.codex) { $0.vtsPort = 8123 }
        state.liveStage.updateCharacter(.claude) { $0.vtsPort = 8123 }
        try await open(state)
        XCTAssertEqual(show["duplicatePort"] as? Bool, true)
        XCTAssertEqual(show["canStart"] as? Bool, false)
        try await bench.sample("live-duplicate-port")
        // Deliberately call through the protocol as well as checking the button.
        try await bench.refused("live.start", request(), code: "busy")
        XCTAssertTrue(bench.runner.calls.isEmpty)
        try await bench.call("live.host", ["agent": claude, "included": false])
        try await bench.wait("one avatar") { self.show["canStart"] as? Bool == true }
        XCTAssertEqual(show["duplicatePort"] as? Bool, false)
    }

    private func blockPublishingState() throws {
        let state = bench.data.appendingPathComponent("state.aesgcm")
        try FileManager.default.moveItem(at: state, to: bench.root.appendingPathComponent("before-live"))
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: false)
    }

    func testFirstRoomCannotBeOpenedWhenItsSaveFails() async throws {
        try await open(StudioFixture.state(output: .record))
        try blockPublishingState()
        try await bench.refused("live.start", request(), code: "notSaving")
        XCTAssertTrue(host.state.lastSaveFailed)
        XCTAssertFalse(host.live.isRunning)
        XCTAssertNil(host.live.liveRoom)
        XCTAssertTrue(bench.runner.calls.isEmpty)
        let attempts = await fixture.recorder.attempts
        XCTAssertEqual(attempts, 0)
    }

    func testFailedOpeningSaveKeepsLastShowAndDoesNotArmOBS() async throws {
        var state = StudioFixture.state(output: .record)
        state.liveShow.summary = "上次的摘要"
        try await open(state)
        XCTAssertNotNil(host.live.ensureLiveRoom())
        let before = host.archive.liveShow
        let entries = host.live.liveRoom?.entries
        try blockPublishingState()
        try await bench.refused("live.start", request(), code: "notSaving")
        XCTAssertFalse(host.live.isRunning)
        XCTAssertNil(host.live.startedAt)
        XCTAssertEqual(host.archive.liveShow, before)
        XCTAssertEqual(host.live.liveRoom?.entries, entries)
        XCTAssertTrue(bench.runner.calls.isEmpty)
        let attempts = await fixture.recorder.attempts
        XCTAssertEqual(attempts, 0)
    }

    func testFailedHostLineIsNotBroadcastOrAcknowledged() async throws {
        try await open()
        try await start()
        try blockPublishingState()
        let text = "尚未存下的主持人插話"
        try await bench.refused("live.interject", ["run": run, "text": text], code: "notSaving")
        XCTAssertFalse(host.live.liveRoom?.entries.contains { $0.body == text } == true)
        try await bench.wait("stop after rejected host line") { !self.host.live.isRunning }
        XCTAssertEqual(bench.runner.calls.count, 1)
    }

    func testReplyThatCannotBeSavedDoesNotSpeakOrAskNextMember() async throws {
        var state = StudioFixture.state()
        state.liveShow.turnDelaySeconds = 0
        state.liveStage.speechEnabled = true
        try await open(state)
        try await start()
        try blockPublishingState()
        bench.runner.answer(.success(CLIRunResult(text: "這段不應該念出來。")))
        try await bench.wait("no next turn") { !self.host.live.isRunning || self.bench.runner.calls.count > 1 }
        XCTAssertTrue(host.state.lastSaveFailed)
        XCTAssertFalse(host.live.isRunning)
        XCTAssertTrue(fixture.speech.spoken.isEmpty)
        XCTAssertEqual(bench.runner.calls.count, 1)
    }

    func testUnwrittenAudienceLineStaysOutOfTranscriptAndEndsShow() async throws {
        try await open()
        try await start()
        try blockPublishingState()
        let comment = "尚未存下的留言"
        try await bench.refused("live.viewer", ["run": run, "name": "測試", "text": comment], code: "notSaving")
        XCTAssertFalse(host.live.liveRoom?.entries.contains { $0.body == comment } == true)
        guard host.state.lastSaveFailed else { return XCTFail("The save should have failed") }
        try await bench.wait("stop on save failure") { !self.host.live.isRunning }
        XCTAssertEqual(bench.runner.calls.count, 1)
    }

    func testMemoryOnlyAndUnavailableRejectBothEditsAndSideEffects() async throws {
        var state = StudioFixture.state(output: .record)
        state.liveStage.vtsEnabled = true
        state.liveStage.speechEnabled = true
        try await open(state)
        let before = host.archive
        let params = request()
        for memoryOnly in [false, true] {
            host.state.storageAvailable = false
            host.state.memoryOnly = memoryOnly
            try await bench.wait("not saving") { self.show["canSave"] as? Bool == false }
            XCTAssertEqual(show["canEdit"] as? Bool, false)
            XCTAssertEqual(show["canStart"] as? Bool, false)
            let calls: [(String, [String: Any])] = [
                ("live.start", params), ("live.host", ["agent": claude, "included": false]),
                ("live.topic", ["text": "changed"]), ("live.pace", ["delay": 7, "turns": 10, "minutes": 120]),
                ("live.viewer", ["run": run, "name": "", "text": "no"]), ("live.interject", ["run": run, "text": "no"]),
                ("stage.set", ["speech": false]), ("stage.character", ["agent": claude, "pitch": 1.2]),
                ("stage.rehearse", ["agent": claude, "script": "never played"]),
                ("stage.launch", [:]), ("stage.connect", ["agent": claude]), ("stage.forget", ["agent": claude]),
                ("stage.obs", ["enabled": false]), ("stage.connectOBS", [:]), ("stage.scene", [:]),
                ("stage.hotkey", ["agent": claude, "emotion": "happy", "id": "test"]),
                ("stage.model", ["agent": claude, "id": "sample-model"]), ("stage.match", ["agent": claude])
            ]
            for (name, fields) in calls { try await bench.refused(name, fields, code: "notSaving") }
            XCTAssertNil(host.live.liveRoom)
            XCTAssertEqual(host.archive, before)
        }
        try await bench.sample("live-not-saving")
        let attempts = await fixture.recorder.attempts
        XCTAssertEqual(attempts, 0)
        XCTAssertTrue(fixture.speech.spoken.isEmpty)
        XCTAssertTrue(bench.runner.calls.isEmpty)
        XCTAssertTrue(fixture.studio.stage.connections.isEmpty)
        host.state.storageAvailable = true
        try await bench.wait("ready again") { self.show["canStart"] as? Bool == true }
    }

    func testSimulatedShowUsesOnlyLiveRoomAndKeepsEditorBoundaries() async throws {
        var state = StudioFixture.state()
        state.liveShow.turnDelaySeconds = 0
        state.rooms = [TeamRoom(title: "茶歇室", entries: [
            RoomEntry(speaker: .user, displayName: "柑橘", body: "LOUNGE-ONLY")
        ], participants: [.claude])]
        try await open(state)
        try await start()
        let token = run
        try await bench.refused("live.stop", ["run": UUID().uuidString], code: "showChanged")
        XCTAssertTrue(host.live.isRunning)
        let quit = try await bench.call("quit", ["force": false])
        XCTAssertEqual(quit["reason"] as? String, "liveActive")
        let forced = try await bench.call("quit", ["force": true])
        XCTAssertEqual(forced["reason"] as? String, "liveActive")
        try await bench.refused("live.topic", ["text": "late edit"], code: "busy")
        try await bench.refused("stage.set", ["vts": true], code: "busy")
        try await bench.refused("stage.character", ["agent": claude, "port": 8555], code: "busy")
        try await bench.refused("live.viewer", ["run": UUID().uuidString, "name": "", "text": "old"], code: "showChanged")
        let count = host.live.liveRoom?.entries.count
        for (name, text) in [(" ", "  "), ("", String(repeating: "🍵", count: 501)), (String(repeating: "茶", count: 33), "好")] {
            try await bench.refused("live.viewer", ["run": token, "name": name, "text": text], code: "failed")
        }
        try await bench.refused("live.interject", ["run": token, "text": String(repeating: "茶", count: 2001)], code: "failed")
        XCTAssertEqual(count, host.live.liveRoom?.entries.count)
        try await bench.call("live.viewer", ["run": token, "name": "主持人", "text": "  今天有熱奶茶嗎？  "])
        XCTAssertTrue(host.live.liveRoom?.entries.last?.displayName.hasPrefix("觀眾") == true)
        XCTAssertEqual(host.live.liveRoom?.entries.last?.body, "今天有熱奶茶嗎？")
        try await bench.call("live.interject", ["run": token, "text": "也聊聊無咖啡因的選擇。"])
        XCTAssertEqual(bench.runner.calls.count, 1)
        let lines = ["先把茶壺溫好，再放進茶葉。", "我想點一杯焙茶拿鐵。", "那我先泡一壺烏龍茶。",
                     "桂花茶也很適合深夜。", "把茶香留到最後一口吧。", "我們再替晚歸的人留一杯。"]
        for (offset, line) in lines.enumerated() {
            bench.runner.answer(.success(CLIRunResult(text: line)))
            _ = try await bench.asked(offset + 2)
        }
        try await bench.wait("six turns") { self.show["completed"] as? Int == 6 }
        XCTAssertEqual(show["subtitle"] as? String, lines.last)
        XCTAssertFalse(bench.list("entries").contains { $0["body"] as? String == "LOUNGE-ONLY" })
        try await bench.sample("live-on-air")
        host.state.archive.liveShow.summary = "開場介紹主題，聊了最多人點的茶。"
        try await bench.wait("summary") { self.show["summary"] as? String == "開場介紹主題，聊了最多人點的茶。" }
        try await bench.sample("live-on-air-summary")
        try await stop()
        XCTAssertFalse((show["summary"] as? String ?? "").isEmpty)
        XCTAssertEqual(show["subtitle"] as? String, "")
        try await bench.refused("live.viewer", ["run": token, "name": "", "text": "after"], code: "showChanged")
        XCTAssertEqual(host.archive.rooms.first?.entries.count, 1)
    }
}
