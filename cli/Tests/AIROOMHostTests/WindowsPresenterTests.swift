#if os(Windows)
import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// Holds its turn and accepts messages even after stop, so an incorrect send is visible.
@MainActor
private final class HoldingPresenter: LiveAgentSession {
    var onExit: (@Sendable (String) -> Void)?
    var onNote: (@Sendable (String) -> Void)?
    var pauseOpening = false
    private(set) var opening = false
    private(set) var stopped = false
    private(set) var turns = 0
    private(set) var messages: [String] = []
    private var openingGate: CheckedContinuation<Void, Never>?
    private var turn: CheckedContinuation<AgentTurnOutcome, Never>?

    func start() async throws {
        opening = true
        if pauseOpening { await withCheckedContinuation { openingGate = $0 } }
        opening = false
    }
    func send(_ text: String) { messages.append(text) }
    func sendAndAwaitTurn(_ text: String, timeout: TimeInterval) async -> AgentTurnOutcome {
        turns += 1
        return await withCheckedContinuation { turn = $0 }
    }
    func endTurn() {
        let prior = turn
        turn = nil
        prior?.resume(returning: .completed)
    }
    func releaseOpening() {
        let prior = openingGate
        openingGate = nil
        prior?.resume()
    }
    func stop() {
        stopped = true
        releaseOpening()
        endTurn()
    }
}

@MainActor
private final class HoldingHub: LiveBodyLink {
    let path = "fixture-only", secret = "synthetic"
    var onSpeech: ((MemberID, String, Bool) -> Void)?
    var onToken: ((MemberID, String) -> Void)?
    var onStatus: ((MemberID, String) -> Void)?
    private(set) var floor: MemberID?
    private(set) var stopped = false
    func setFloor(_ member: MemberID?) { floor = member }
    func stop() { stopped = true; floor = nil }
}

@MainActor
final class WindowsPresenterTests: XCTestCase {
    private var bench: RoomBench!
    private var fixture: StudioFixture!
    private var hub: HoldingHub!
    private var first: HoldingPresenter!
    private var second: HoldingPresenter!
    private var run = ""

    private func launch(bodies: Bool = true, paused: Bool = false, extra: MemberID? = nil,
                        enabled: Bool = true, speech: Bool = false, prepareOnly: Bool = false, avatars: Bool = false) async throws {
        let stage = StudioFixture(), hub = HoldingHub()
        let first = HoldingPresenter(), second = HoldingPresenter()
        second.pauseOpening = paused
        self.fixture = stage
        self.hub = hub
        self.first = first
        self.second = second
        var state = StudioFixture.state()
        state.liveShow.turnDelaySeconds = 0
        state.liveShow.maxTurns = 2
        state.liveStage.agentBodies = bodies
        state.liveStage.speechEnabled = speech
        if avatars {
            state.liveStage.vtsEnabled = true
            state.liveStage.updateCharacter(.claude) { $0.drivesAvatar = true; $0.vtsPort = 8101; $0.vtsToken = "before" }
            state.liveStage.updateCharacter(.codex) { $0.drivesAvatar = true; $0.vtsPort = 8102; $0.vtsToken = "second" }
        }
        if let extra {
            state.addMember(MemberCard(id: UUID(), agent: extra, executor: .codex, template: "codex", name: "Fixture"))
        }
        let index = try XCTUnwrap(state.members.firstIndex { $0.agent == .codex })
        state.members[index].enabled = enabled
        let hosts = [MemberID.claude, extra ?? .codex]
        state.rooms.append(TeamRoom(title: "Fixture", participants: hosts, isLiveRoom: true))
        let fakes = LiveBodyServices(makeHub: { _ in hub }, makeSession: { _, _, launch, _, _, _ in
            launch.arguments[1] == MemberID.claude.rawValue ? first : second
        })
        bench = try await RoomBench("live", state: state, studio: stage.studio, bodies: fakes)
        stage.speech.waiting = speech
        if prepareOnly { return }
        let show = bench.object("show")
        let previous = try XCTUnwrap(show["run"] as? String)
        let displayed = try XCTUnwrap(show["hosts"] as? [String])
        try await bench.call("live.start", ["run": previous, "topic": state.liveShow.topic,
                                             "hosts": displayed, "output": "none"])
        try await bench.wait("new show") { self.bench.object("show")["run"] as? String != previous }
        run = try XCTUnwrap(bench.object("show")["run"] as? String)
        if bodies {
            try await bench.wait("opening or ready") { paused ? second.opening : first.turns == 1 }
        } else { _ = try await bench.asked(1) }
    }

    override func tearDown() async throws {
        if let bench {
            bench.runner.acceptsStop = true
            bench.host.live.stop()
            first.stop()
            second.stop()
            fixture.speech.stop()
            fixture.studio.stage.leaveStudio()
            try await bench.wait("show closed") { !bench.host.live.isRunning }
            bench.close()
        }
    }

    private func enable(_ member: MemberID, _ on: Bool) async throws {
        try await bench.call("members.enable", ["agent": member.rawValue, "on": on])
    }

    func testFailedBodyGrantDoesNotSurviveASeparateSaveOrReopen() async throws {
        try await launch(avatars: true)
        let bench = try XCTUnwrap(bench)
        let state = bench.host.state
        let fm = FileManager.default
        let file = bench.data.appendingPathComponent("state.aesgcm")
        let held = bench.root.appendingPathComponent("held-archive")
        // First confirm a normal renewal. A second failed one must not displace it.
        hub.onToken?(.claude, "granted")
        let accepted = try HostBench.store(bench.data).load().liveStage.characters
        XCTAssertEqual(state.archive.liveStage.character(.claude).vtsToken, "granted")
        XCTAssertEqual(state.archive.liveStage.characters, accepted)
        try fm.moveItem(at: file, to: held)
        try fm.createDirectory(at: file, withIntermediateDirectories: false)
        hub.onToken?(.claude, "not-confirmed")
        XCTAssertTrue(state.lastSaveFailed)
        XCTAssertTrue(hub.stopped)
        XCTAssertEqual(state.archive.liveStage.characters, accepted)
        hub.onToken?(.claude, "too-late")
        try await bench.wait("stopped after a failed grant") { !bench.host.live.isRunning }
        try fm.moveItem(at: file, to: bench.root.appendingPathComponent("removed-obstacle"))
        try fm.moveItem(at: held, to: file)
        state.archive.settings.userName = "unrelated"
        try state.saveArchive()
        let reopened = try HostBench.store(bench.data).load()
        XCTAssertEqual(reopened.settings.userName, "unrelated")
        XCTAssertEqual(reopened.liveStage.characters, accepted)
        XCTAssertEqual(reopened.liveStage.character(.codex).vtsToken, "second")
    }

    func testDisableClosesBodyAndRejectsViewerHostAndLateSpeechEvenAfterReenable() async throws {
        try await launch()
        let before = second.messages
        XCTAssertFalse(before.isEmpty)
        let prior = try XCTUnwrap(bench.host.member(.codex))
        var updated = prior
        updated.enabled = false
        // Same actor turn: no yield for the loop to observe the intermediate state.
        bench.host.updateMember(updated)
        bench.host.updateMember(prior)
        XCTAssertTrue(first.stopped && second.stopped && hub.stopped)
        XCTAssertNil(hub.floor)
        XCTAssertFalse(bench.host.live.interject("HOST-AFTER-REVOCATION"))
        XCTAssertFalse(bench.host.live.enqueueAudience("VIEWER-AFTER-REVOCATION", name: "Viewer"))
        // A retained callback can run after a peer loses its floor.
        hub.setFloor(.claude)
        hub.onSpeech?(.claude, "BODY-AFTER-REVOCATION", false)
        hub.onStatus?(.claude, "STATUS-AFTER-REVOCATION")
        XCTAssertNil(bench.host.live.bodyNotes[.claude])
        XCTAssertEqual(second.messages, before)
        XCTAssertFalse(bench.host.live.liveRoom?.entries.contains { $0.body.contains("AFTER-REVOCATION") } == true)
    }

    func testRemovingCustomPresenterDuringAnotherTurnRevokesBothSessions() async throws {
        let guest = MemberID(rawValue: "fixture-guest")
        try await launch(extra: guest)
        try await bench.call("members.remove", ["agent": guest.rawValue])
        XCTAssertNil(bench.host.member(guest))
        XCTAssertTrue(hub.stopped && second.stopped)
        try await bench.refused("live.viewer", ["text": "LATE-VIEWER", "name": "Test", "run": run], code: "showChanged")
        XCTAssertFalse(second.messages.contains { $0.contains("LATE-VIEWER") })
    }

    func testDisableWhileSessionIsStillOpeningCancelsItBeforeBriefing() async throws {
        try await launch(paused: true)
        try await enable(.codex, false)
        XCTAssertTrue(first.stopped && second.stopped)
        second.releaseOpening()
        try await bench.wait("opening settled") { !self.bench.host.live.isRunning || self.first.turns > 0 }
        XCTAssertFalse(bench.host.live.isRunning)
        XCTAssertTrue(first.messages.isEmpty && second.messages.isEmpty)
    }

    func testChangingProgramOrHidingCardKeepsTheOriginalBodySession() async throws {
        try await launch()
        let codex = MemberID.codex.rawValue
        try await bench.call("members.program", ["agent": codex, "value": Executor.claude.rawValue])
        try await bench.call("members.hide", ["agent": codex, "on": true])
        XCTAssertEqual(bench.host.member(.codex)?.executor, .claude)
        XCTAssertFalse(hub.stopped)
        try await bench.call("live.interject", ["text": "UNCHANGED-SESSION", "run": run])
        XCTAssertTrue(second.messages.contains { $0.contains("UNCHANGED-SESSION") })
        first.endTurn()
        try await bench.wait("original second presenter speaks") { self.second.turns == 1 }
    }

    func testNewlyEnabledMemberCannotAcquireABodyDuringOpening() async throws {
        try await launch(enabled: false, prepareOnly: true)
        // Same actor turn, before the asynchronous OBS opening can complete.
        let host = try XCTUnwrap(bench.host)
        host.live.start(confirmedHosts: [.claude])
        var card = try XCTUnwrap(host.member(.codex))
        card.enabled = true
        host.updateMember(card)
        try await bench.wait("confirmed speaker ready") { self.first.turns == 1 }
        XCTAssertTrue(second.messages.isEmpty)
        XCTAssertTrue(host.live.interject("CONFIRMED-HOSTS-ONLY"))
        XCTAssertTrue(second.messages.isEmpty)
        XCTAssertTrue(first.messages.contains { $0.contains("CONFIRMED-HOSTS-ONLY") })
    }

    func testNewlyEnabledPresenterWaitsUntilTheNextShowInLineMode() async throws {
        try await launch(bodies: false, enabled: false)
        try await enable(.codex, true)
        try await bench.call("live.interject", ["text": "FOR-ORIGINAL-HOST", "run": run])
        bench.runner.answer(.success(CLIRunResult(text: "First")))
        let next = try await bench.asked(2)
        XCTAssertEqual(bench.object("show")["hosts"] as? [String], [MemberID.claude.rawValue])
        XCTAssertEqual(next.agent, .claude)
        XCTAssertTrue(next.prompt.contains("FOR-ORIGINAL-HOST"))
        bench.runner.answer(.success(CLIRunResult(text: "Second")))
    }

    func testReenableDoesNotAcceptAnAnswerWhoseCancellationWasRefused() async throws {
        try await launch(bodies: false)
        bench.runner.acceptsStop = false
        try await enable(.claude, false)
        try await enable(.claude, true)
        try await bench.refused("live.interject", ["text": "LATE-HOST", "run": run], code: "showChanged")
        bench.runner.answer(.success(CLIRunResult(text: "REVOKED-ANSWER")))
        try await bench.wait("late answer handled") {
            !self.bench.host.live.isRunning || self.bench.runner.calls.count > 1
        }
        XCTAssertTrue(bench.host.live.liveRoom?.entries.contains {
            $0.agent == .claude && $0.delivery == .interrupted
        } == true)
        XCTAssertFalse(bench.host.live.liveRoom?.entries.contains { $0.body.contains("REVOKED-ANSWER") } == true)
        XCTAssertEqual(bench.runner.calls.count, 1)
    }

    func testDisablingPrefetchedHostDiscardsCompletedButUnspokenLine() async throws {
        try await launch(bodies: false, speech: true)
        bench.runner.answer(.success(CLIRunResult(text: "Opening")))
        let next = try await bench.asked(2)
        XCTAssertEqual(next.agent, .codex)
        bench.runner.answer(.success(CLIRunResult(text: "PREFETCHED-ANSWER")))
        try await enable(.codex, false)
        fixture.speech.stop()
        try await bench.wait("narration stopped") { !self.bench.host.live.isRunning }
        XCTAssertEqual(fixture.speech.spoken, ["Opening"])
        XCTAssertFalse(bench.host.live.liveRoom?.entries.contains { $0.body.contains("PREFETCHED-ANSWER") } == true)
    }
}
#endif
