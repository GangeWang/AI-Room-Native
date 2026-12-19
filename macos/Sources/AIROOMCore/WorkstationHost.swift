import Foundation

/// The whole workstation as the core assembles it: the saved state, what is running, and
/// every room sharing them (desk, lounge, roundtable, projects, command rooms, live show,
/// schedules). A client without a window drives the rooms from here. The Mac app reads the
/// same rooms through package access once it adopts this entry; until then it assembles its
/// own. Loading starts once, off the main actor. Wait for isLoaded and inspect storage
/// before sending work. A failed load still leaves a usable restore entry point.
@MainActor
public final class WorkstationHost: Sendable {
    /// The desk's live input, for clients that keep no composer of their own.
    private final class Input: DeskComposer {
        private let changes: WillChangeObservers
        init(changes: WillChangeObservers) { self.changes = changes }
        var chatDrafts: [MemberID: String] = [:] { willSet { changes.send(legacy: nil) } }
        var chatAttachments: [MemberID: [ChatAttachment]] = [:] { willSet { changes.send(legacy: nil) } }
    }

    package let state: ArchiveState
    package let activity: ActivityState
    private let changes = WillChangeObservers()
    private let composer: any DeskComposer
    package let desk: DeskSession
    package let loungeSession: LoungeSession
    package let projectSession: ProjectSession
    public let roundtable: RoundtableEngine
    public let legacyProjects: LegacyProjectEngine
    public let memberLife: MemberLifeEngine
    public let live: LiveShowEngine
    public let commands: CommandRoomHub
    public let quotas: AccountQuotas
    package let members: MemberRoster
    public let modelCatalogs: ModelCatalogLoader
    public let cliAccounts: OfficialCLIAccountChecks
    public let outlets: WorkstationOutlets
    private let broadcast: any LiveBroadcasting
    private let services: WorkstationServices
    private let startsBackgroundWork: Bool
    /// New schedules and idle chat go to the lounge topic in front.
    private lazy var schedules = loungeSession.makeAutomation(
        activeRoomID: { [weak self] in self?.activeRoom?.id }, enqueueLive: live.enqueueScheduledMessage, quotas: quotas)

    /// The lounge topic in front. Nil falls back to the first lounge topic.
    public private(set) var selectedRoomID: UUID? { willSet { changes.send(legacy: nil) } }
    /// True when recovery finishes, including a failed read. Only .saved allows disk writes.
    public private(set) var isLoaded = false { willSet { changes.send(legacy: nil) } }
    public private(set) var initialLoadError: Error?
    public var storage: StorageStatus { state.storage }
    public var stateRoot: URL? { state.persistence?.root }
    public var archive: SavedState { state.archive }
    public var preferences: WorkstationSettings { WorkstationSettings(state: state) }
    public var automation: AutomationEngine { schedules }
    public var lounge: LoungeRoomEngine { loungeSession.rooms }
    public var projectFlow: ProjectFlowCoordinator { projectSession.coordinator }

    /// `composer` keeps the desk's drafts somewhere the host already publishes them
    /// (the Mac app's archive store); without one the workstation keeps them itself.
    public init(store: LocalStateStore?, services: WorkstationServices, composer: (any DeskComposer)? = nil,
                startsBackgroundWork: Bool = true, outlets: WorkstationOutlets = WorkstationOutlets()) {
        let outlets = outlets
        let state = ArchiveState(persistence: store, runner: services.runner,
                                 report: { error, language in outlets.report(.saveFailed(error, language)) })
        let activity = ActivityState()
        self.state = state
        self.activity = activity
        self.services = services
        self.startsBackgroundWork = startsBackgroundWork
        self.outlets = outlets
        let runner = services.runner
        let root = store?.root ?? FileManager.default.temporaryDirectory
        let workspace = LocalStateStore.workspace(in: root)
        let quotas = AccountQuotas(state: state, reader: services.quotaReader)
        self.quotas = quotas
        live = LiveSession.show(state: state, activity: activity, quotas: quotas, runner: runner, workspace: workspace,
                                stage: services.stage, broadcast: services.broadcast,
                                bodyExecutable: services.bodyExecutable, bodyServices: services.bodyServices,
                                quotaNow: services.now, report: { outlets.report(.live($0)) })
        broadcast = services.broadcast
        let lounge = LoungeSession(state: state, services: LoungeRoomServices(
            runner: runner, workspace: workspace, activity: activity,
            report: { outlets.report(.room($0)) },
            progress: { outlets.report(.roomProgress($0)) },
            notify: { outlets.notify(.room($0, $1)) }))
        loungeSession = lounge
        roundtable = lounge.makeRoundtable()
        let projects = ProjectSession(state: state, runner: runner, workspace: workspace, activity: activity,
                                      quotas: quotas, lounge: lounge,
                                      report: { outlets.report(.project($0)) },
                                      progress: { outlets.report(.projectProgress($0)) },
                                      notify: { outlets.notify(.project($0)) })
        projectSession = projects
        legacyProjects = LegacyProjectEngine(state: state, services: LegacyProjectServices(
            runner: runner, activity: activity,
            report: { outlets.report(.legacyProject($0)) },
            notify: { outlets.notify(.project($0)) }))
        memberLife = MemberLifeEngine(state: state, services: MemberLifeServices(
            runner: runner, workspace: workspace, activity: activity,
            report: { outlets.report(.member($0)) },
            notify: { outlets.notify(.memoryProposal($0)) }))
        commands = CommandRoomHub(archiveStore: state, activity: activity, quotas: quotas, runner: runner,
                                  dataFolder: root.appendingPathComponent("command-rooms", isDirectory: true),
                                  prepareProject: projects.prepareUpgrade,
                                  notify: { outlets.notify(.commandRoom($0)) })
        let input = composer ?? Input(changes: changes)
        self.composer = input
        desk = DeskSession(state: state, composer: input,
                           services: DeskServices(runner: runner, workspace: workspace, activity: activity,
                                                  report: { outlets.report(.desk($0)) },
                                                  notify: { outlets.notify(.desk($0)) }),
                           deskWorkspace: services.deskWorkspace, scheduler: services.draftScheduler,
                           fileAccess: services.fileAccess, reportBackup: { outlets.report(.backup($0)) })
        members = MemberRoster(state: state, activity: activity, report: { outlets.report(.member($0)) })
        modelCatalogs = ModelCatalogLoader(runner: runner)
        cliAccounts = OfficialCLIAccountChecks(probe: services.accountProbe)
        selectedRoomID = state.archive.rooms.first?.id
        desk.backups.onChange = { [weak self] in self?.changes.send(legacy: nil) }
        state.loadInBackground { [weak self] result in
            guard let self else { return }
            LaunchSequence.run(result, state: self.state, startsBackgroundWork: self.startsBackgroundWork,
                               steps: Launch(host: self))
        }
    }

    /// Retain the cancellation closure for as long as the client needs pre-change notifications.
    public func observeWillChange(_ body: @escaping () -> Void) -> @MainActor () -> Void {
        let archive = state.observeWillChange(body)
        let work = activity.observeWillChange(body)
        let fields = changes.observe(body)
        return {
            archive.cancel()
            work.cancel()
            fields.cancel()
        }
    }

    // MARK: What is running

    public var busyAgents: Set<MemberID> { activity.busyAgents }
    public var roomRunning: Bool { activity.roomRunning }
    public var anythingRunning: Bool { activity.anythingRunning }

    /// 全部中止: stops every member's current work in every room. Nothing is resent.
    public func stopAll() {
        Workstation.stopAll(desk: desk.engine, lounge: loungeSession, roundtable: roundtable,
                            legacy: legacyProjects, project: projectFlow, live: live,
                            finishCommands: commands.stopAll)
    }

    // MARK: Lounge topic in front

    public var activeRoom: TeamRoom? {
        let rooms = state.archive.rooms
        if let selectedRoomID, let index = rooms.firstIndex(where: { $0.id == selectedRoomID }) { return rooms[index] }
        return rooms.first(where: \.isLounge)
    }

    func selectInitialRoom() { selectedRoomID = state.archive.rooms.first(where: \.isLounge)?.id }

    /// Only lounge topics: the live show and roundtables have their own rooms.
    public func selectRoom(_ id: UUID) {
        guard !activity.roomRunning, state.archive.rooms.contains(where: { $0.id == id && $0.isLounge }) else { return }
        selectedRoomID = id
    }

    /// A new lounge topic, by default carrying the previous topic's summary over.
    @discardableResult
    public func createRoom(carryOver: Bool = true) -> UUID? {
        guard let id = lounge.createRoom(after: activeRoom?.id, carryOver: carryOver) else { return nil }
        selectedRoomID = id
        return id
    }

    // MARK: Members

    public func member(_ agent: MemberID) -> MemberCard? { state.card(agent) }
    public var enabledMemberIDs: [MemberID] { state.enabledMemberIDs }
    public func executor(of agent: MemberID) -> Executor { state.executor(of: agent) }

    public func updateMember(_ card: MemberCard) {
        guard ready else { return }
        members.updateMember(card)
    }

    /// Adds a member from a template (or blank) and returns their id.
    @discardableResult
    public func addMember(template: MemberTemplate?, executor: Executor, name: String) -> MemberID? {
        guard ready else { return nil }
        return members.addMember(template: template, executor: executor, name: name)
    }

    /// A removed member's draft goes with them.
    public func removeMember(_ agent: MemberID) {
        guard ready, members.removeMember(agent) else { return }
        desk.editing.forgetRemovedMember(agent)
    }

    public func setExecutor(_ executor: Executor, for agent: MemberID) {
        guard ready else { return }
        members.setExecutor(executor, for: agent)
    }

    // MARK: Desk

    public func isBusy(_ agent: MemberID) -> Bool { !activity.isDeskIdle(agent) }
    public func activeTopic(for agent: MemberID) -> Conversation? { desk.engine.activeTopic(for: agent) }
    public func draft(for agent: MemberID) -> String { composer.chatDrafts[agent] ?? "" }
    public func attachments(for agent: MemberID) -> [ChatAttachment] { composer.chatAttachments[agent] ?? [] }

    private var ready: Bool { isLoaded && !desk.backups.isRestoring && unverifiedCopy == nil }

    /// Keep the complete input for validation. Call draftChanged to schedule persistence.
    /// Unreadable archives still accept transient text, just like the Mac input field.
    public func setDraft(_ text: String, for agent: MemberID) {
        guard ready, member(agent) != nil else { return }
        composer.chatDrafts[agent] = text
    }

    public func draftChanged(_ agent: MemberID) {
        guard ready, state.storageAvailable, member(agent) != nil else { return }
        desk.editing.drafts.changed(agent)
    }

    public func addAttachments(_ files: [URL], to agent: MemberID) {
        guard ready, member(agent) != nil else { return }
        desk.editing.addAttachments(files, to: agent)
    }

    public func removeAttachment(_ id: UUID, from agent: MemberID) {
        guard ready, state.storageAvailable, member(agent) != nil else { return }
        desk.editing.removeDraftAttachment(id, from: agent)
    }

    public func newTopic(for agent: MemberID) {
        guard ready, state.canEdit, member(agent) != nil else { return }
        desk.editing.newTopic(for: agent)
    }

    public func openTopic(_ id: UUID) {
        guard ready, state.canEdit else { return }
        desk.editing.openTopic(id)
    }

    public func submit(to agent: MemberID) {
        guard ready, member(agent) != nil else { return }
        desk.editing.submit(to: agent)
    }

    public func stopDesk(_ agent: MemberID) { desk.engine.stop(agent: agent) }

    // MARK: Replacing the data

    public var canRestore: Bool {
        Workstation.canRestore(loaded: isLoaded, hasStore: state.persistence != nil,
                               running: activity.anythingRunning, obsShowInProgress: broadcast.showInProgress,
                               proposingMemory: !memberLife.proposingMemory.isEmpty)
    }

    /// The unverified safety copy the owner is asked about before a restore goes on.
    public var unverifiedCopy: URL? { desk.backups.unverifiedCopy }

    /// Why ending this session needs the owner's confirmation.
    public var quitReason: QuitConfirmation.Reason? {
        QuitConfirmation.reason(storage: storage, restoreQuestionPending: unverifiedCopy != nil)
    }

    public func backup() { desk.backups.backup() }

    public func restore(from source: StateRestorer.Source) {
        desk.backups.replace(from: source, using: Recovery(host: self))
    }

    public func confirmRestore() { desk.backups.confirm(using: Recovery(host: self)) }

    public func cancelRestore() { desk.backups.cancel() }

    fileprivate func startAutomationTimer() {
        schedules.start(beforeSchedules: projectSession.quotaWaits.tick)
    }

    /// The core's part of a launch. The Mac app adds its own steps on top.
    private struct Launch: LaunchSteps {
        let host: WorkstationHost

        func reportLoadFailure(_ error: Error) {
            host.initialLoadError = error
            host.outlets.report(.loadFailed(error))
        }

        func selectInitialRoom() { host.selectInitialRoom() }
        func recoverCommands() { host.commands.recoverAfterLaunch(now: host.services.now()) }
        func loadDesk() { host.desk.editing.loadAfterLaunch() }
        func startAutomationTimer() { host.startAutomationTimer() }
        func windowOpened() { host.lounge.windowOpened(now: host.services.now()) }
        func refreshModelCatalogs() {
            host.modelCatalogs.refresh(Executor.allCases, settings: host.state.archive.settings)
        }
        func installCallObserver() { host.state.installCallObserver(whileAlive: host) }
        func checkAccount(for executor: Executor) {
            host.cliAccounts.check(executor, settings: host.state.archive.settings)
        }
        func didFinishLoading() { host.isLoaded = true }
    }

    /// Exists only for a synchronous restore. Storage and confirmation rules stay in BackupCenter.
    private struct Recovery: RestoreHost {
        let host: WorkstationHost

        var canRestore: Bool { host.canRestore }

        func reloadCommands() { host.commands.reloadAfterRestore(now: host.services.now()) }

        func reloadAfterRestore() {
            host.selectInitialRoom()
            host.desk.editing.reloadAfterRestore()
        }

        func startBackgroundWorkIfAllowed() {
            if host.startsBackgroundWork { host.startAutomationTimer() }
        }
    }
}
