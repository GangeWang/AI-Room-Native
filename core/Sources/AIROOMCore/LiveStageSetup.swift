import Foundation

/// What setting up needs from the stage outside a show; performing is `LiveStagePerforming`.
@MainActor
public protocol LiveStageRehearsing: AnyObject {
    func hotkeys(_ agent: MemberID) -> [VTSHotkey]
    func isConnected(_ agent: MemberID) -> Bool
    func isBusy(_ agent: MemberID) -> Bool
    func connect(_ agent: MemberID, port: Int, token: String, modelID: String, aiRig: Bool,
                 mouthParameter: String, onNewToken: @escaping (String) -> Void)
    func disconnect(_ agent: MemberID)
    func useModel(_ agent: MemberID, modelID: String)
    func setRig(_ agent: MemberID, on: Bool, mouthParameter: String)
    func launchVTubeStudio(ports: [Int], then: @escaping () -> Void)
    func rehearse(_ agent: MemberID, name: String, stage: LiveStageSettings, language: InterfaceLanguage, script: String)
}

extension LiveStageDirector: LiveStageRehearsing {}

/// Puts AI Room's scene into the broadcast program before a show.
@MainActor
public protocol LiveSceneBuilding: AnyObject {
    func buildScene(hosts: [(name: String, vtsPort: Int?)], topic: String) async
}

extension OBSShowDirector: LiveSceneBuilding {}

/// Setting up the live stage outside a show: the OBS scene's hosts, each member's
/// VTube Studio link (its token is saved when VTS issues one), the emotion hotkeys,
/// the AI rig, the model, and a rehearsal line. Settings are saved as they change.
@MainActor
public final class LiveStageSetup: SavedStateBacked {
    let state: any SavedStateHolding
    private let activity: ActivityState
    /// Made on first use: building it starts the audio engine.
    private let stage: () -> any LiveStageRehearsing
    private let obs: any LiveSceneBuilding
    package var requiresSavedChanges = false
    package var canAcceptGrant: ((LiveCharacterStage) -> Bool)?
    package var canConnectAvatar: ((MemberID) -> Bool)?

    public init(state: any SavedStateHolding, activity: ActivityState, stage: @escaping () -> any LiveStageRehearsing,
                obs: any LiveSceneBuilding) {
        self.state = state
        self.activity = activity
        self.stage = stage
        self.obs = obs
    }

    /// Builds the OBS scene for the live room's enabled hosts; only members whose
    /// avatar the stage drives get a VTube Studio source.
    public func buildOBSScene(participants: [MemberID]) {
        guard state.storageAvailable else { return }
        let request = sceneRequest(participants: participants)
        let obs = obs
        Task { await obs.buildScene(hosts: request.hosts, topic: request.topic) }
    }

    /// A host that must serialize setup commands can await the same request.
    package func sceneRequest(participants: [MemberID]) -> (hosts: [(name: String, vtsPort: Int?)], topic: String) {
        let hosts = participants.filter { agent in archive.members.contains { $0.agent == agent && $0.enabled } }
        let stageSettings = archive.liveStage
        let entries = hosts.map { agent -> (name: String, vtsPort: Int?) in
            let character = stageSettings.character(agent)
            return (memberName(agent), stageSettings.vtsEnabled && character.drivesAvatar ? character.vtsPort : nil)
        }
        // Shown on air until a show sets its topic.
        let fallback = archive.settings.language == .english ? "AI Room Live" : "AI Room 直播"
        return (entries, archive.liveShow.topic.isEmpty ? fallback : archive.liveShow.topic)
    }

    public func updateLiveStage(_ change: (inout LiveStageSettings) -> Void) {
        guard state.canEdit else { return }
        change(&archive.liveStage)
        let edited = archive.liveStage
        archive.liveStage = LiveStageSettings(speechEnabled: edited.speechEnabled, vtsEnabled: edited.vtsEnabled,
                                              characters: edited.characters, agentBodies: edited.agentBodies,
                                              obs: OBSSettings(enabled: edited.obs.enabled, port: edited.obs.port,
                                                               password: edited.obs.password, output: edited.obs.output,
                                                               notes: edited.obs.notes))
        persist()
    }

    /// Sliders pass `persist: false` while dragging and save once on release.
    public func updateStageCharacter(_ agent: MemberID, persist save: Bool = true,
                                     _ change: (inout LiveCharacterStage) -> Void) {
        guard state.canEdit else { return }
        archive.liveStage.updateCharacter(agent, change)
        if save { persist() }
    }

    /// A rejected model or grant must not become the default on a later save or reconnect.
    private func saveBeforeControl(_ agent: MemberID, _ change: (inout LiveCharacterStage) -> Void) -> Bool {
        guard requiresSavedChanges else {
            updateStageCharacter(agent, change)
            return true
        }
        guard state.storageAvailable, state.canEdit else { return false }
        let previous = archive.liveStage.characters
        updateStageCharacter(agent, persist: false, change)
        guard state.persistConfirmed() else {
            archive.liveStage.characters = previous
            return false
        }
        return true
    }

    public func connectVTubeStudio(_ agent: MemberID) {
        guard state.storageAvailable, canConnectAvatar?(agent) != false else { return }
        let character = archive.liveStage.character(agent)
        stage().connect(agent, port: character.vtsPort, token: character.vtsToken,
                        modelID: character.vtsModelID, aiRig: character.aiRig,
                        mouthParameter: character.mouthParameter) { [weak self] token in
            guard let self else { return }
            if let canAcceptGrant, !canAcceptGrant(character) || token.isEmpty || token.count > 512 {
                self.stage().disconnect(agent)
                return
            }
            if !self.saveBeforeControl(agent, { $0.vtsToken = token }) {
                // Remove this link before the director can load its avatar or retry.
                self.stage().disconnect(agent)
            }
        }
    }

    /// Members whose own VTube Studio avatar the stage drives.
    public var avatarMembers: [MemberID] {
        archive.members.filter(\.enabled).map(\.agent).filter { archive.liveStage.character($0).drivesAvatar }
    }

    #if os(Windows)
    // Launching can wait for several studio processes. Re-enabling a card
    // must not restore the right to connect under an earlier launch.
    private var opening: (id: UUID, members: Set<MemberID>)?

    package func retainLaunchingAvatars(in enabled: Set<MemberID>) {
        opening?.members.formIntersection(enabled)
    }
    #endif

    /// Opens one native VTube Studio per avatar member, lowest port first so
    /// ports and NDI names come out the same every time, then connects them.
    public func launchVTubeStudio() {
        guard state.storageAvailable, archive.liveStage.vtsEnabled else { return }
        let members = avatarMembers
        let stage = stage()
        #if os(Windows)
        let launch = UUID()
        opening = (launch, Set(members))
        #endif
        stage.launchVTubeStudio(ports: members.map { archive.liveStage.character($0).vtsPort }) { [weak self] in
            guard let self else { return }
            #if os(Windows)
            guard let opening = self.opening, opening.id == launch else { return }
            self.opening = nil
            let requested = members.filter(opening.members.contains)
            #else
            let requested = members
            #endif
            for agent in requested where !stage.isConnected(agent) && !stage.isBusy(agent) {
                self.connectVTubeStudio(agent)
            }
        }
    }

    /// Fills emotion → hotkey from hotkey names; returns how many were mapped.
    @discardableResult
    public func autoMapStageEmotions(_ agent: MemberID) -> Int {
        guard state.canEdit else { return 0 }
        let found = LiveHotkeyMatcher.match(stage().hotkeys(agent))
        guard !found.isEmpty else { return 0 }
        updateStageCharacter(agent) { character in
            for (emotion, id) in found { character.emotionHotkeys[emotion] = id }
        }
        return found.count
    }

    public func setStageRig(_ agent: MemberID, _ on: Bool) {
        guard state.canEdit else { return }
        updateStageCharacter(agent) { $0.aiRig = on }
        let character = archive.liveStage.character(agent)
        stage().setRig(agent, on: on, mouthParameter: character.mouthParameter)
    }

    public func chooseStageModel(_ agent: MemberID, _ model: VTSModel?) {
        guard state.canEdit else { return }
        guard saveBeforeControl(agent, {
            $0.vtsModelID = model?.id ?? ""
            $0.vtsModelName = model?.name ?? ""
        }) else { return }
        stage().useModel(agent, modelID: model?.id ?? "")
    }

    public func forgetVTubeStudioToken(_ agent: MemberID) {
        guard state.canEdit else { return }
        stage().disconnect(agent)
        updateStageCharacter(agent) { $0.vtsToken = "" }
    }

    /// A practice line on the stage; not while a show is on.
    public func rehearseStage(_ agent: MemberID, script: String = "") {
        guard state.storageAvailable, !activity.liveActive else { return }
        stage().rehearse(agent, name: memberName(agent), stage: archive.liveStage, language: archive.settings.language, script: script)
    }
}
