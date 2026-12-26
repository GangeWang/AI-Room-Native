#if os(Windows)
import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// Check the 13th request made by the real host, not just who appears in the view.
@MainActor
final class WindowsLiveSummaryTests: XCTestCase {
    private func exercise(codexEnabled: Bool, codexInvited: Bool) async throws {
        let fixture = StudioFixture()
        var state = StudioFixture.state()
        state.liveShow.turnDelaySeconds = 0
        state.liveShow.maxTurns = 12
        let codex = try XCTUnwrap(state.members.firstIndex { $0.agent == .codex })
        state.members[codex].enabled = codexEnabled
        let hosts: [MemberID] = codexInvited ? [.claude, .codex] : [.claude]
        state.rooms.append(TeamRoom(title: "Fixture", participants: hosts, isLiveRoom: true))
        let bench = try await RoomBench("live", state: state, studio: fixture.studio)
        defer {
            bench.host.live.stop()
            fixture.studio.stage.leaveStudio()
            bench.close()
        }
        let permitted = codexInvited && codexEnabled ? hosts : [.claude]
        let run = try XCTUnwrap(bench.object("show")["run"] as? String)
        try await bench.call("live.start", ["run": run, "topic": state.liveShow.topic,
                                             "hosts": permitted.map(\.rawValue), "output": "none"])
        for turn in 1...12 {
            let call = try await bench.asked(turn)
            XCTAssertTrue(permitted.contains(call.agent))
            bench.runner.answer(.success(CLIRunResult(text: "Fixture turn \(turn)")))
        }
        let summary = try await bench.asked(13)
        XCTAssertTrue(summary.prompt.contains("Fixture turn 12"))
        XCTAssertEqual(summary.agent, permitted.contains(.codex) ? .codex : .claude)
        bench.runner.answer(.success(CLIRunResult(text: "Fixture digest")))
        try await bench.wait("saved digest") { !bench.host.live.isRunning }
        XCTAssertEqual(bench.host.archive.liveShow.summary, "Fixture digest")
        XCTAssertEqual(bench.runner.calls.count, 13)
    }

    func testSummaryExcludesEnabledNonHost() async throws {
        try await exercise(codexEnabled: true, codexInvited: false)
    }

    func testSummaryExcludesDisabledMemberStillInRoom() async throws {
        try await exercise(codexEnabled: false, codexInvited: true)
    }

    func testSummaryCanStillUseCodexWhileHosting() async throws {
        try await exercise(codexEnabled: true, codexInvited: true)
    }
}
#endif
