import XCTest
@testable import AIROOMCore

/// What the stage does without VTube Studio or a voice: the order of lines and what it shows.
/// Talking to VTube Studio itself needs a running VTS and is checked in the app.
final class LiveStageDirectorTests: XCTestCase {
    private func event(_ sequence: Int, _ speaker: MemberID, _ text: String) -> LiveEvent {
        LiveEvent(turnID: UUID(), sequence: sequence, speaker: speaker, utterance: text, emotion: .neutral)
    }

    @MainActor
    func testLinesPlayInOrderAndTheStageClearsTheSpeakerAfterwards() async {
        let director = MediaTestHost.stage()
        var shown: [String] = []
        director.onChange = { shown.append(director.subtitle) }
        let silent = LiveStageSettings(speechEnabled: false, vtsEnabled: false)
        await director.perform([event(2, .claude, "third"), event(0, .claude, "first"), event(1, .codex, "second")],
                               stage: silent, language: .zhTW)
        XCTAssertEqual(director.subtitle, "third")
        XCTAssertNil(director.speaking, "nobody is speaking once the lines are done")
        // willSet: each change is announced while the previous subtitle is still showing.
        XCTAssertTrue(shown.contains("first") && shown.contains("second"))
        XCTAssertLessThan(shown.firstIndex(of: "first")!, shown.firstIndex(of: "second")!)
    }

    @MainActor
    func testANewPerformanceClearsAnEarlierStop() async {
        let director = MediaTestHost.stage()
        director.stop()
        let silent = LiveStageSettings(speechEnabled: false, vtsEnabled: false)
        await director.perform([event(0, .claude, "again")], stage: silent, language: .zhTW)
        XCTAssertEqual(director.subtitle, "again", "a new performance clears an earlier stop")
    }

    @MainActor
    func testAMemberWithoutALinkIsOffAndNotDrivenByTheStage() {
        let director = MediaTestHost.stage()
        XCTAssertEqual(director.connection(.claude), .off)
        XCTAssertFalse(director.isConnected(.claude))
        XCTAssertFalse(director.isBusy(.claude))
        XCTAssertTrue(director.hotkeys(.claude).isEmpty)
        director.handOver(.claude)
        director.takeBack(.claude)
        XCTAssertFalse(director.drivesRig(.claude), "no VTube Studio link, so no rig to drive")
    }

    @MainActor
    func testReconnectingKeepsTryingForAboutFiveMinutes() {
        let delays = LiveStageDirector.reconnectDelays
        XCTAssertEqual(Array(delays.prefix(3)), [1, 2, 5], "quickly at first")
        XCTAssertEqual(delays.reduce(0, +), 278)
    }
}
