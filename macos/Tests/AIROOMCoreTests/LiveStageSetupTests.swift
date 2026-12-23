import Foundation
import XCTest
@testable import AIROOMCore

/// Live stage settings and rehearsals without VTube Studio, OBS or a voice.
@MainActor
final class LiveStageSetupTests: XCTestCase {
    private var state: InMemoryState!
    private var activity: ActivityState!
    private var director: LiveStageDirector!
    private var stagesMade = 0
    private var setup: LiveStageSetup!

    override func setUp() async throws {
        var saved = SavedState(members: MemberCard.defaults)
        saved.settings.language = .english
        state = InMemoryState(saved)
        activity = ActivityState()
        director = MediaTestHost.stage()
        stagesMade = 0
        setup = LiveStageSetup(state: state, activity: activity,
                               stage: { [unowned self] in stagesMade += 1; return director },
                               obs: OBSShowDirector(client: MediaTestHost.obs(), writeBackground: { _, _ in "" }))
    }

    func testPendingRestoreDoesNotTouchTheStageAndMemoryOnlyDoesNotRunIt() async throws {
        let obs = OBSShowDirector(client: MediaTestHost.obs(), writeBackground: { _, _ in "" })
        let local = LiveStageSetup(state: state, activity: activity,
                                   stage: { [unowned self] in stagesMade += 1; return director }, obs: obs)
        let original = state.archive
        state.storageAvailable = false
        local.updateStageCharacter(.claude) { $0.vtsPort = 8006 }
        XCTAssertEqual(local.autoMapStageEmotions(.claude), 0)
        local.setStageRig(.claude, true)
        local.chooseStageModel(.claude, VTSModel(loaded: true, name: "Model", id: "m1"))
        local.forgetVTubeStudioToken(.claude)
        XCTAssertTrue(state.archive == original)
        XCTAssertEqual(state.saves, 0)
        for memory in [false, true] {
            state.memoryOnly = memory
            local.rehearseStage(.claude)
            local.buildOBSScene(participants: [.claude])
            try await Task.sleep(for: .milliseconds(20))
            XCTAssertEqual(stagesMade, 0)
            XCTAssertNil(obs.sceneStatus)
        }
        local.updateStageCharacter(.claude) { $0.vtsPort = 8006 }
        XCTAssertEqual(state.archive.liveStage.character(.claude).vtsPort, 8006)
        state.storageAvailable = true
        local.buildOBSScene(participants: [.claude])
        for _ in 0..<100 where obs.sceneStatus == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(obs.sceneStatus, "The disconnected OBS director should receive the saved case")
    }

    /// Remembers the text the scene was built with.
    private actor SceneWire: OBSControlClient {
        private(set) var topic: String?
        func connect(port: Int, password: String, timeout: TimeInterval) async throws -> String { "fixture" }
        func disconnect() async {}
        func setOnConnectionLost(_ handler: (@Sendable () -> Void)?) async {}
        func setOnOutputEvent(_ handler: (@Sendable (OBSOutputEvent) -> Void)?) async {}
        func request(_ type: String, _ data: [String: JSONValue], timeout: TimeInterval) async throws -> JSONValue {
            if data["inputName"] == .string(OBSProtocol.topicInput), let text = data["inputSettings"]?["text"]?.string { topic = text }
            return .object([:])
        }
        func startOutput(_ output: OBSOutputEvent.Output, timeout: TimeInterval,
                         onReply: @escaping @Sendable (OBSStartReply) -> Void) async throws { XCTFail("No show") }
        func stopOutput(_ output: OBSOutputEvent.Output, lifecycle: UUID, timeout: TimeInterval) async throws { XCTFail("No show") }
    }

    func testTheSceneShowsATopicInTheInterfaceLanguageUntilOneIsSet() async throws {
        for (language, topic, onAir) in [(InterfaceLanguage.zhTW, "", "AI Room 直播"), (.english, "", "AI Room Live"), (.english, "茶", "茶")] {
            let wire = SceneWire()
            let obs = OBSShowDirector(client: wire, writeBackground: { _, _ in "" })
            await obs.connect(OBSSettings(enabled: true))
            state.archive.settings.language = language
            state.archive.liveShow.topic = topic
            LiveStageSetup(state: state, activity: activity, stage: { [unowned self] in director }, obs: obs).buildOBSScene(participants: [])
            var shown: String?
            for _ in 0..<200 where shown == nil { try await Task.sleep(for: .milliseconds(5)); shown = await wire.topic }
            XCTAssertEqual(shown, onAir)
        }
    }

    func testCharacterChangesAreSavedUnlessASliderIsStillMoving() {
        setup.updateStageCharacter(.claude, persist: false) { $0.vtsPort = 8005 }
        XCTAssertEqual(state.saves, 0)
        XCTAssertEqual(state.archive.liveStage.character(.claude).vtsPort, 8005)
        setup.updateStageCharacter(.claude) { $0.vtsPort = 8006 }
        setup.updateLiveStage { $0.speechEnabled = true }
        XCTAssertEqual(state.saves, 2)
        XCTAssertTrue(state.archive.liveStage.speechEnabled)
        XCTAssertEqual(stagesMade, 0, "settings alone never start the audio engine")
    }

    func testOnlyEnabledMembersWhoseAvatarIsDrivenAreAvatarMembers() {
        setup.updateStageCharacter(.claude) { $0.drivesAvatar = true }
        setup.updateStageCharacter(.codex) { $0.drivesAvatar = false }
        XCTAssertEqual(setup.avatarMembers, [.claude])
        let index = state.archive.members.firstIndex { $0.agent == .claude }!
        state.archive.members[index].enabled = false
        XCTAssertEqual(setup.avatarMembers, [])
    }

    func testChoosingAModelAndForgettingTheTokenAreSaved() {
        setup.updateStageCharacter(.claude) { $0.vtsToken = "fixture-token" }
        setup.chooseStageModel(.claude, VTSModel(loaded: true, name: "Model One", id: "m1"))
        setup.forgetVTubeStudioToken(.claude)
        let character = state.archive.liveStage.character(.claude)
        XCTAssertEqual(character.vtsModelID, "m1")
        XCTAssertEqual(character.vtsModelName, "Model One")
        XCTAssertEqual(character.vtsToken, "")
        XCTAssertEqual(director.connection(.claude), .off)
    }

    func testNothingConnectsOrLaunchesWhileTheStateCannotBeSaved() {
        // Launching must be possible otherwise, so only the storage state holds it back.
        state.archive.liveStage.vtsEnabled = true
        XCTAssertTrue(setup.avatarMembers.contains(.claude))
        state.storageAvailable = false
        for memory in [false, true] {
            state.memoryOnly = memory
            setup.connectVTubeStudio(.claude)
            setup.launchVTubeStudio()
        }
        XCTAssertEqual(stagesMade, 0)
        XCTAssertEqual(director.connection(.claude), .off)
    }

    func testARehearsalUsesTheMembersNameButNotDuringAShow() async throws {
        activity.liveActive = true
        setup.rehearseStage(.claude)
        XCTAssertEqual(stagesMade, 0, "no rehearsal while the show is on")
        activity.liveActive = false
        var shown: [String] = []
        director.onChange = { [unowned self] in shown.append(director.subtitle) }
        setup.rehearseStage(.claude)
        for _ in 0..<2_000 where !director.subtitle.contains("Thanks for watching") {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        let name = state.archive.memberName(.claude)
        XCTAssertTrue(shown.contains { $0.contains("I'm \(name)!") }, "\(shown)")
    }
}
