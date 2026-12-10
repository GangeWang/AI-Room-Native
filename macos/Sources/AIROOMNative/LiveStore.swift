import Combine
import Foundation
import AIROOMCore

@MainActor
final class LiveStore: ObservableObject {
    private let archiveStore: ArchiveStore
    private let activity: AgentActivity
    private let quotas: AccountQuotaStore
    private let status: WorkbenchStatus
    private let engine: LiveShowEngine
    private var sharedChanges: AnyCancellable?

    @Published var liveAudienceDraft = ""
    @Published var liveAudienceName = "觀眾"
    /// The host's cut-in line, typed in the live room (the lounge composer stays the lounge's).
    @Published var liveHostDraft = ""
    /// Initialize the audio engine only when the stage is first used.
    private(set) lazy var stage = LiveStageController()
    let obs: OBSController

    init(archiveStore: ArchiveStore, activity: AgentActivity, quotas: AccountQuotaStore,
         status: WorkbenchStatus, runner: any CLIRunning, workspace: URL, obs: OBSController? = nil, bodyExecutable: @escaping () -> URL? = {
             Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("airoom-body")
         }, bodyServices: LiveBodyServices = LiveBodyServices()) {
        self.archiveStore = archiveStore
        self.activity = activity
        self.quotas = quotas
        self.status = status
        let obs = obs ?? OBSController()
        self.obs = obs
        var currentStage: @MainActor () -> any LiveStagePerforming = { LiveStageController() }
        engine = LiveShowEngine(state: archiveStore, services: LiveShowServices(
            runner: runner, workspace: workspace, stage: { currentStage() }, broadcast: obs,
            executor: { runner.executor(for: $0) },
            quotaExhausted: { agent in
                guard let quota = quotas.quota(of: agent) else { return false }
                return quota.status == .ready && quota.isFresh() && quota.windows.contains(where: \.exhausted)
            },
            isActive: { [unowned activity] in activity.liveActive },
            setActive: { [unowned activity] in activity.liveActive = $0 },
            roomRunning: { [unowned activity] in activity.roomRunning },
            bodyExecutable: bodyExecutable,
            makeHub: bodyServices.makeHub,
            makeSession: { agent, body, hub, cwd, settings in
                try bodyServices.session(for: agent, runner: runner, body: body, hub: hub, cwd: cwd, settings: settings)
            },
            report: { [unowned status] in status.message = $0 }))
        // The live views observe this store. Archive and activity mutations
        // also change its computed properties and must invalidate those views.
        sharedChanges = Publishers.Merge(archiveStore.objectWillChange, activity.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
        currentStage = { [unowned self] in stage }
        engine.onChange = { [weak self] in self?.objectWillChange.send() }
    }

    private var archive: SavedState {
        get { archiveStore.archive }
        set { archiveStore.archive = newValue }
    }
    private var storageAvailable: Bool { archiveStore.storageAvailable }

    var liveActive: Bool { activity.liveActive }
    var roomRunning: Bool { activity.roomRunning }
    var configuration: LiveShowSettings { archive.liveShow }
    var stageSettings: LiveStageSettings { archive.liveStage }
    var language: InterfaceLanguage { archive.settings.language }
    var enabledMemberIDs: [MemberID] { archiveStore.enabledMemberIDs }
    var liveTurns: Int { engine.turns }
    var liveSubtitle: String { engine.subtitle }
    var liveLastSpeaker: MemberID? { engine.lastSpeaker }
    var liveStartedAt: Date? { engine.startedAt }
    /// Per member: the latest note from its body or agent session (stage panel).
    var liveBodyNotes: [MemberID: String] { engine.bodyNotes }

    func card(_ agent: MemberID) -> MemberCard? { archiveStore.card(agent) }
    func memberName(_ agent: MemberID) -> String { archive.memberName(agent) }

    private func persist() { archiveStore.persist() }

    // MARK: Live room (直播間): the live show's own transcript, apart from the lounge topics.

    var liveRoom: TeamRoom? { engine.liveRoom }

    /// The live room, made on first use. It starts with the members who are switched on.
    @discardableResult
    func ensureLiveRoom() -> Int? { engine.ensureLiveRoom() }

    func setLiveParticipant(_ agent: MemberID, included: Bool) { engine.setParticipant(agent, included: included) }

    /// Scheduling retains ownership of recording the trigger and saving the archive.
    func enqueueScheduledMessage(roomID: UUID, text: String) -> Bool {
        engine.enqueueScheduledMessage(roomID: roomID, text: text)
    }

    func updateLiveConfig(_ change: (inout LiveShowSettings) -> Void) { engine.updateConfig(change) }

    func enqueueLiveAudienceMessage() {
        if engine.enqueueAudience(liveAudienceDraft, name: liveAudienceName) { liveAudienceDraft = "" }
    }

    /// The room composer during a show: a host line the next co-host follows.
    /// The turn in progress is not interrupted.
    func interjectLive() {
        if engine.interject(liveHostDraft) { liveHostDraft = "" }
    }

    func startLiveShow() { engine.start() }
    func stopLiveShow() { engine.stop() }

    // MARK: OBS
    /// Builds AI Room's scene for the live room's current hosts: those with a VTube Studio
    /// model get an NDI picture, matched by their VTS port.
    func buildOBSScene() {
        let hosts = (liveRoom?.participants ?? []).filter { agent in archive.members.contains { $0.agent == agent && $0.enabled } }
        let stageSettings = archive.liveStage
        let entries = hosts.map { agent -> (name: String, vtsPort: Int?) in
            let character = stageSettings.character(agent)
            return (memberName(agent), stageSettings.vtsEnabled && character.drivesAvatar ? character.vtsPort : nil)
        }
        let topic = archive.liveShow.topic
        Task { await obs.buildScene(hosts: entries, topic: topic) }
    }

    // MARK: Live stage (TTS + VTube Studio)
    func updateLiveStage(_ change: (inout LiveStageSettings) -> Void) {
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
    func updateStageCharacter(_ agent: MemberID, persist save: Bool = true,
                              _ change: (inout LiveCharacterStage) -> Void) {
        archive.liveStage.updateCharacter(agent, change)
        if save { persist() }
    }

    func saveLiveStage() { persist() }

    func connectVTubeStudio(_ agent: MemberID) {
        guard storageAvailable else { return }
        let character = archive.liveStage.character(agent)
        stage.connect(agent, port: character.vtsPort, token: character.vtsToken,
                      modelID: character.vtsModelID, aiRig: character.aiRig,
                      mouthParameter: character.mouthParameter) { [weak self] token in
            self?.updateStageCharacter(agent) { $0.vtsToken = token }
        }
    }

    /// Members whose own VTube Studio avatar the stage drives.
    var avatarMembers: [MemberID] {
        enabledMemberIDs.filter { archive.liveStage.character($0).drivesAvatar }
    }

    /// Opens one native VTube Studio per avatar member, lowest port first so
    /// ports and NDI names come out the same every time, then connects them.
    func launchVTubeStudio() {
        guard storageAvailable, archive.liveStage.vtsEnabled else { return }
        let members = avatarMembers
        stage.launchVTubeStudio(ports: members.map { archive.liveStage.character($0).vtsPort }) { [weak self] in
            guard let self else { return }
            for agent in members where !self.stage.isConnected(agent) && !self.stage.isBusy(agent) {
                self.connectVTubeStudio(agent)
            }
        }
    }

    /// Fills emotion → hotkey from hotkey names; returns how many were mapped.
    @discardableResult
    func autoMapStageEmotions(_ agent: MemberID) -> Int {
        let found = LiveHotkeyMatcher.match(stage.hotkeys(agent))
        guard !found.isEmpty else { return 0 }
        updateStageCharacter(agent) { character in
            for (emotion, id) in found { character.emotionHotkeys[emotion] = id }
        }
        return found.count
    }

    func setStageRig(_ agent: MemberID, _ on: Bool) {
        updateStageCharacter(agent) { $0.aiRig = on }
        let character = archive.liveStage.character(agent)
        stage.setRig(agent, on: on, mouthParameter: character.mouthParameter)
    }

    func chooseStageModel(_ agent: MemberID, _ model: VTSModel?) {
        updateStageCharacter(agent) {
            $0.vtsModelID = model?.id ?? ""
            $0.vtsModelName = model?.name ?? ""
        }
        stage.useModel(agent, modelID: model?.id ?? "")
    }

    func forgetVTubeStudioToken(_ agent: MemberID) {
        stage.disconnect(agent)
        updateStageCharacter(agent) { $0.vtsToken = "" }
    }

    func rehearseStage(_ agent: MemberID, script: String = "") {
        guard !liveActive else { return }
        let name = archive.members.first(where: { $0.agent == agent })?.name ?? agent.shortName
        stage.rehearse(agent, name: name, stage: archive.liveStage, language: archive.settings.language, script: script)
    }
}

extension LiveStageController: LiveStagePerforming {}
extension OBSController: LiveBroadcasting {}
