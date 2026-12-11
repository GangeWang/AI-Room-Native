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
    /// The stage's settings, VTube Studio links and rehearsals outside a show.
    private let setup: LiveStageSetup
    private var sharedChanges: AnyCancellable?

    @Published var liveAudienceDraft = ""
    @Published var liveAudienceName = "觀眾"
    /// The host's cut-in line, typed in the live room (the lounge composer stays the lounge's).
    @Published var liveHostDraft = ""
    /// Initialize the audio engine only when the stage is first used.
    private let stageBox = StageBox()
    var stage: LiveStageController { stageBox.stage }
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
        engine = LiveShowEngine(state: archiveStore, services: LiveShowServices(
            runner: runner, workspace: workspace, stage: { [stageBox] in stageBox.stage.director }, broadcast: obs,
            executor: { runner.executor(for: $0) },
            quotaExhausted: { agent in
                guard let quota = quotas.quota(of: agent) else { return false }
                return quota.status == .ready && quota.isFresh() && quota.windows.contains(where: \.exhausted)
            },
            activity: activity.state,
            bodyExecutable: bodyExecutable,
            makeHub: bodyServices.makeHub,
            makeSession: { agent, body, hub, cwd, settings in
                try bodyServices.session(for: agent, runner: runner, body: body, hub: hub, cwd: cwd, settings: settings)
            },
            report: { status.message = $0 }))
        setup = LiveStageSetup(state: archiveStore, activity: activity.state,
                               stage: { [stageBox] in stageBox.stage.director }, obs: obs.director)
        // The live views observe this store. Archive and activity mutations
        // also change its computed properties and must invalidate those views.
        sharedChanges = Publishers.Merge(archiveStore.objectWillChange, activity.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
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
    func buildOBSScene() { setup.buildOBSScene(participants: liveRoom?.participants ?? []) }

    // MARK: Live stage (TTS + VTube Studio)
    func updateLiveStage(_ change: (inout LiveStageSettings) -> Void) { setup.updateLiveStage(change) }

    /// Sliders pass `persist: false` while dragging and save once on release.
    func updateStageCharacter(_ agent: MemberID, persist save: Bool = true,
                              _ change: (inout LiveCharacterStage) -> Void) {
        setup.updateStageCharacter(agent, persist: save, change)
    }

    func saveLiveStage() { persist() }

    func connectVTubeStudio(_ agent: MemberID) { setup.connectVTubeStudio(agent) }

    /// Members whose own VTube Studio avatar the stage drives.
    var avatarMembers: [MemberID] { setup.avatarMembers }

    /// Opens one native VTube Studio per avatar member, then connects them.
    func launchVTubeStudio() { setup.launchVTubeStudio() }

    /// Fills emotion → hotkey from hotkey names; returns how many were mapped.
    @discardableResult
    func autoMapStageEmotions(_ agent: MemberID) -> Int { setup.autoMapStageEmotions(agent) }

    func setStageRig(_ agent: MemberID, _ on: Bool) { setup.setStageRig(agent, on) }

    func chooseStageModel(_ agent: MemberID, _ model: VTSModel?) { setup.chooseStageModel(agent, model) }

    func forgetVTubeStudioToken(_ agent: MemberID) { setup.forgetVTubeStudioToken(agent) }

    func rehearseStage(_ agent: MemberID, script: String = "") { setup.rehearseStage(agent, script: script) }
}

/// Holds the stage so the engine can reach it without holding the store.
@MainActor
private final class StageBox {
    lazy var stage = LiveStageController()
}

extension OBSController: LiveBroadcasting {}
