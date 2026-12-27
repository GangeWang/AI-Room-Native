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

    override func tearDown() async throws {
        // An unexpected connection fails on its own task. Left running, it would be blamed on the next test.
        for _ in 0..<1_000 where state.archive.members.contains(where: { director.connection($0.agent) == .connecting }) {
            try await Task.sleep(for: .milliseconds(1))
        }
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

    // MARK: What reaches the stage and the scene

    private final class RecordingStage: LiveStageRehearsing {
        var keys: [VTSHotkey] = []
        var connected: Set<MemberID> = []
        var busy: Set<MemberID> = []
        private(set) var calls: [String] = []
        private(set) var newToken: [MemberID: (String) -> Void] = [:]
        private(set) var launched: (() -> Void)?

        func hotkeys(_ agent: MemberID) -> [VTSHotkey] { keys }
        func isConnected(_ agent: MemberID) -> Bool { connected.contains(agent) }
        func isBusy(_ agent: MemberID) -> Bool { busy.contains(agent) }
        func connect(_ agent: MemberID, port: Int, token: String, modelID: String, aiRig: Bool,
                     mouthParameter: String, onNewToken: @escaping (String) -> Void) {
            calls.append("connect \(agent.handle) \(port) \(token) \(modelID) \(aiRig) \(mouthParameter)")
            newToken[agent] = onNewToken
        }
        func disconnect(_ agent: MemberID) { calls.append("disconnect \(agent.handle)") }
        func useModel(_ agent: MemberID, modelID: String) { calls.append("model \(agent.handle) \(modelID)") }
        func setRig(_ agent: MemberID, on: Bool, mouthParameter: String) { calls.append("rig \(agent.handle) \(on) \(mouthParameter)") }
        func launchVTubeStudio(ports: [Int], then: @escaping () -> Void) {
            calls.append("launch \(ports)")
            launched = then
        }
        func rehearse(_ agent: MemberID, name: String, stage: LiveStageSettings, language: InterfaceLanguage, script: String) {
            calls.append("rehearse \(name) \(language.rawValue) \(script)")
        }
    }

    private final class RecordingScene: LiveSceneBuilding {
        private(set) var built: [String] = []
        func buildScene(hosts: [(name: String, vtsPort: Int?)], topic: String) async {
            built.append(hosts.map { "\($0.name):\($0.vtsPort.map(String.init) ?? "voice")" }.joined(separator: ",") + "|" + topic)
        }
    }

    private func recorded() -> (setup: LiveStageSetup, stage: RecordingStage, scene: RecordingScene) {
        let stage = RecordingStage(), scene = RecordingScene()
        return (LiveStageSetup(state: state, activity: activity, stage: { stage }, obs: scene), stage, scene)
    }

    func testConnectingSendsTheSavedSettingsAndKeepsTheIssuedToken() {
        let (setup, stage, _) = recorded()
        setup.updateStageCharacter(.claude) {
            $0.vtsPort = 8011; $0.vtsToken = "old"; $0.vtsModelID = "m1"; $0.aiRig = true; $0.mouthParameter = "Mouth"
        }
        setup.connectVTubeStudio(.claude)
        XCTAssertEqual(stage.calls, ["connect claude 8011 old m1 true Mouth"])
        let saves = state.saves
        stage.newToken[.claude]?("fixture-issued")
        XCTAssertEqual(state.archive.liveStage.character(.claude).vtsToken, "fixture-issued")
        XCTAssertEqual(state.saves, saves + 1)
    }

    func testOpeningVTubeStudioThenConnectsOnlyTheMembersStillWaiting() {
        let (setup, stage, _) = recorded()
        state.archive.liveStage.vtsEnabled = true
        for (agent, port) in [(MemberID.claude, 8012), (.codex, 8011)] {
            setup.updateStageCharacter(agent) { $0.drivesAvatar = true; $0.vtsPort = port }
        }
        let members = setup.avatarMembers
        XCTAssertEqual(Set(members), [.claude, .codex])
        setup.launchVTubeStudio()
        XCTAssertEqual(stage.calls, ["launch \(members.map { state.archive.liveStage.character($0).vtsPort })"])
        stage.connected = [.claude]
        stage.launched?()
        XCTAssertEqual(stage.calls.count, 2)
        XCTAssertTrue(stage.calls[1].hasPrefix("connect codex 8011"))
        stage.busy = [.codex]
        stage.launched?()
        XCTAssertEqual(stage.calls.count, 2, "one already connecting is left alone")
    }

    #if os(Windows)
    func testOnlyTheCurrentLaunchCanUseItsRemainingConnectionsOnce() throws {
        let (setup, stage, _) = recorded()
        state.archive.liveStage.vtsEnabled = true
        for (agent, port) in [(MemberID.claude, 8012), (.codex, 8011)] {
            setup.updateStageCharacter(agent) { $0.drivesAvatar = true; $0.vtsPort = port }
        }
        setup.launchVTubeStudio()
        let old = try XCTUnwrap(stage.launched)
        setup.launchVTubeStudio()
        let current = try XCTUnwrap(stage.launched)
        setup.retainLaunchingAvatars(in: [.claude])
        setup.retainLaunchingAvatars(in: [.claude, .codex])
        old()
        XCTAssertEqual(stage.calls.count, 2, "The old callback must not consume the new launch.")
        current()
        XCTAssertEqual(stage.calls.count, 3)
        XCTAssertTrue(stage.calls.last?.hasPrefix("connect claude 8012") == true)
        current()
        XCTAssertEqual(stage.calls.count, 3, "One launch cannot open the same avatar twice.")
    }
    #endif

    func testHotkeyNamesFillTheEmotionsAndNothingIsSavedWithoutAMatch() {
        let (setup, stage, _) = recorded()
        stage.keys = [VTSHotkey(id: "k0", name: "zzz", type: "ToggleExpression")]
        let before = state.saves
        XCTAssertEqual(setup.autoMapStageEmotions(.claude), 0)
        XCTAssertEqual(state.saves, before)
        stage.keys = [VTSHotkey(id: "k1", name: "Happy", type: "ToggleExpression")]
        XCTAssertEqual(setup.autoMapStageEmotions(.claude), LiveHotkeyMatcher.match(stage.keys).count)
        XCTAssertTrue(state.archive.liveStage.character(.claude).emotionHotkeys.values.contains("k1"))
    }

    func testRigModelAndSignOutReachTheStageWithTheSavedValues() {
        let (setup, stage, _) = recorded()
        setup.updateStageCharacter(.claude) { $0.mouthParameter = "Mouth" }
        setup.setStageRig(.claude, true)
        setup.chooseStageModel(.claude, VTSModel(loaded: false, name: "One", id: "m1"))
        setup.chooseStageModel(.claude, nil)
        setup.forgetVTubeStudioToken(.claude)
        setup.rehearseStage(.claude, script: "line")
        XCTAssertEqual(stage.calls, ["rig claude true Mouth", "model claude m1", "model claude ", "disconnect claude",
                                     "rehearse \(state.archive.memberName(.claude)) en line"])
        XCTAssertTrue(state.archive.liveStage.character(.claude).aiRig)
    }

    func testTheSceneGetsEnabledHostsAndPortsOnlyForDrivenAvatars() async throws {
        let (setup, _, scene) = recorded()
        state.archive.liveStage.vtsEnabled = true
        state.archive.liveShow.topic = "Tea"
        setup.updateStageCharacter(.claude) { $0.drivesAvatar = true; $0.vtsPort = 8012 }
        setup.updateStageCharacter(.codex) { $0.drivesAvatar = false }
        let names = [MemberID.claude, .codex].map(state.archive.memberName)
        setup.buildOBSScene(participants: [.claude, .codex])
        for _ in 0..<200 where scene.built.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(scene.built, ["\(names[0]):8012,\(names[1]):voice|Tea"])

        let codex = try XCTUnwrap(state.archive.members.firstIndex { $0.agent == .codex })
        state.archive.members[codex].enabled = false
        setup.buildOBSScene(participants: [.claude, .codex])
        for _ in 0..<200 where scene.built.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(scene.built.last, "\(names[0]):8012|Tea", "a disabled member has no place in the scene")
    }
}
