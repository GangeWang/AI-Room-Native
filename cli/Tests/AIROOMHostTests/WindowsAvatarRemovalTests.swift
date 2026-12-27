#if os(Windows)
import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// Only the in-memory avatar transport from StudioFixture. No external studio is opened.
@MainActor
final class WindowsAvatarRemovalTests: XCTestCase {
    @MainActor
    private final class Opening {
        var held = false
        var entered = false

        func isListening() async -> Bool {
            entered = true
            while held && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            return true
        }
    }

    private let opening = Opening()
    private var bench: RoomBench!
    private var fixture: StudioFixture!
    private var stage: LiveStageDirector { fixture.studio.stage }

    override func setUp() async throws {
        let opening = opening
        let launcher = VTubeStudioLauncher(
            locate: { URL(fileURLWithPath: "fixture-only") },
            isListening: { _ in await opening.isListening() },
            launch: { _ in XCTFail("No launcher should run in this fixture") })
        fixture = StudioFixture(launcher: launcher)
        var state = StudioFixture.state()
        state.liveStage.vtsEnabled = true
        bench = try await RoomBench("live", state: state, studio: fixture.studio)
    }

    override func tearDown() async throws {
        opening.held = false
        fixture.grants.paused = false
        stage.leaveStudio()
        bench.close()
    }

    private func connect(_ agent: MemberID) async throws {
        try await bench.call("stage.connect", ["agent": agent.rawValue])
        try await bench.wait("avatar ready") {
            self.stage.isConnected(agent) && !self.stage.hotkeys(agent).isEmpty
        }
    }

    private func setEnabled(_ agent: MemberID, _ enabled: Bool) async throws {
        try await bench.call("members.enable", ["agent": agent.rawValue, "on": enabled])
    }

    func testDisableDisconnectsOnlyTheAffectedAvatarAndRequiresManualConnect() async throws {
        try await connect(.claude)
        try await connect(.codex)
        let original = bench.host.archive.liveStage.character(.codex).vtsToken
        XCTAssertFalse(original.isEmpty)
        try await setEnabled(.codex, false)
        XCTAssertEqual(stage.connection(.codex), .off)
        XCTAssertTrue(stage.hotkeys(.codex).isEmpty && stage.models(.codex).isEmpty)
        XCTAssertTrue(stage.isConnected(.claude))
        try await setEnabled(.codex, true)
        XCTAssertEqual(stage.connection(.codex), .off)
        XCTAssertEqual(bench.host.archive.liveStage.character(.codex).vtsToken, original)
        if stage.connection(.codex) == .off { try await connect(.codex) }
        XCTAssertTrue(stage.isConnected(.codex) && stage.isConnected(.claude))
    }

    func testDisableCancelsPendingRetryEvenWhenImmediatelyReenabled() async throws {
        try await connect(.claude)
        try XCTUnwrap(fixture.grants.dropLastLink)()
        try await bench.wait("avatar retry queued") {
            if case .reconnecting = self.stage.connection(.claude) { return true }
            return false
        }
        try await setEnabled(.claude, false)
        XCTAssertFalse(fixture.studio.blocksRestore)
        try await setEnabled(.claude, true)
        XCTAssertEqual(stage.connection(.claude), .off)
        // Wait one complete retry cycle. A stale link that kept its grant must not reopen.
        let first = try XCTUnwrap(LiveStageDirector.reconnectDelays.first)
        try await Task.sleep(for: .seconds(first + 0.25))
        XCTAssertEqual(stage.connection(.claude), .off)
        XCTAssertFalse(stage.isBusy(.claude))
    }

    func testAStaleGrantCannotReconnectAfterDisableAndReenable() async throws {
        fixture.grants.paused = true
        try await bench.call("stage.connect", ["agent": MemberID.claude.rawValue])
        try await bench.wait("avatar grant suspended") { self.fixture.grants.awaiting }
        try await setEnabled(.claude, false)
        try await setEnabled(.claude, true)
        fixture.grants.paused = false
        try await bench.wait("avatar grant settled") {
            !self.fixture.grants.awaiting && !self.stage.isBusy(.claude)
        }
        XCTAssertEqual(stage.connection(.claude), .off)
        XCTAssertTrue(bench.host.archive.liveStage.character(.claude).vtsToken.isEmpty)
        XCTAssertTrue(stage.hotkeys(.claude).isEmpty && stage.models(.claude).isEmpty)
    }

    func testPendingLaunchCannotReconnectARevokedMemberEvenIfReenabled() async throws {
        opening.held = true
        try await bench.call("stage.launch")
        try await bench.wait("studio opening") { self.opening.entered }
        try await setEnabled(.claude, false)
        try await setEnabled(.claude, true)
        opening.held = false
        try await bench.wait("other avatar ready") {
            self.stage.launchStatus == nil && self.stage.isConnected(.codex) && !self.stage.isBusy(.claude)
        }
        XCTAssertEqual(stage.connection(.claude), .off)
        XCTAssertTrue(bench.host.archive.liveStage.character(.claude).vtsToken.isEmpty)
        guard stage.connection(.claude) == .off else { return }
        // A fresh explicit connection and a fresh launch are both permitted.
        try await connect(.claude)
        try await bench.call("stage.disconnect", ["agent": MemberID.claude.rawValue])
        try await bench.call("stage.launch")
        try await bench.wait("new launch") { self.stage.isConnected(.claude) && self.stage.isConnected(.codex) }
    }

    func testRevokingAnAvatarBeforeItsQueuedRequestRunsNeverHandsOffAPrompt() async throws {
        try await connect(.codex)
        let host = try XCTUnwrap(bench.host)
        var revoked = try XCTUnwrap(host.member(.codex))
        revoked.enabled = false
        let previous = stage.onChange
        var changed = false
        // A second task has been prepared, but cannot run on this actor until
        // the opening speaker yields. Revoke the next avatar in that window.
        stage.onChange = { [weak self] in
            previous?()
            guard !changed, self?.stage.speaking == .claude else { return }
            changed = true
            host.updateMember(revoked)
        }
        defer {
            stage.onChange = previous
            host.live.stop()
            bench.runner.answer(.failure(NativeCLIError.cancelled))
        }
        try await bench.call("live.pace", ["delay": 0, "turns": 2, "minutes": 10])
        host.live.setParticipant(.codex, included: true)
        host.live.start(confirmedHosts: [.claude, .codex])
        let first = try await bench.asked(1)
        XCTAssertEqual(first.agent, .claude)
        bench.runner.answer(.success(CLIRunResult(text: "First speaker")))
        try await bench.wait("revoked turn settled") { !host.live.isRunning || self.bench.runner.calls.count > 1 }
        XCTAssertTrue(changed)
        XCTAssertEqual(stage.connection(.codex), .off)
        XCTAssertTrue(host.live.liveRoom?.entries.contains {
            $0.agent == .codex && $0.delivery == .interrupted
        } == true)
        // The previous turn is the only one allowed to reserve a CLI request.
        // Counting calls alone can miss preparation when cancellation wins the race.
        XCTAssertEqual(bench.runner.reservations, 1)
        XCTAssertEqual(bench.runner.calls.map(\.agent), [.claude])
    }

    func testRemovingACustomMemberDisconnectsEvenAfterItsSettingsAreGone() async throws {
        let guest = try XCTUnwrap(bench.host.addMember(template: nil, executor: .claude, name: "Fixture"))
        try await bench.call("stage.character", ["agent": guest.rawValue, "avatar": true, "port": 8456])
        try await connect(guest)
        try await bench.call("members.remove", ["agent": guest.rawValue])
        XCTAssertNil(bench.host.member(guest))
        XCTAssertEqual(stage.connection(guest), .off)
        XCTAssertFalse(stage.drivesRig(guest))
        XCTAssertTrue(stage.hotkeys(guest).isEmpty && stage.models(guest).isEmpty)
    }
}
#endif
