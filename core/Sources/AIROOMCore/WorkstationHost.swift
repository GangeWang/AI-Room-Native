import Foundation

/// The whole workstation as the core assembles it: the saved state, what is running, and
/// every room sharing them (desk, lounge, roundtable, projects, command rooms, live show,
/// schedules). Both the Mac app and a client without a window use this entry.
/// Loading starts once, off the main actor. Wait for isLoaded and inspect storage
/// before sending work. A failed load still leaves a usable restore entry point.
@MainActor
public final class WorkstationHost: Sendable {
    /// The desk's live input, for clients that keep no composer of their own.
    private final class Input: DeskComposer {
        private let changes: WillChangeObservers
        init(changes: WillChangeObservers) { self.changes = changes }
        var chatDrafts: [MemberID: String] = [:] { willSet { changes.send() } }
        var chatAttachments: [MemberID: [ChatAttachment]] = [:] { willSet { changes.send() } }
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
    public var selectedRoomID: UUID? { selection.id }
    package let selection: LoungeSelection
    /// True when recovery finishes, including a failed read. Only .saved allows disk writes.
    public private(set) var isLoaded = false { willSet { changes.send() } }
    public private(set) var initialLoadError: Error?
    public var storage: StorageStatus { state.storage }
    /// The clock the workstation goes by.
    package func now() -> Date { services.now() }
    public var stateRoot: URL? { state.persistence?.root }
    public var archive: SavedState { state.archive }
    public var preferences: WorkstationSettings { WorkstationSettings(state: state) }
    public var automation: AutomationEngine { schedules }
    public var lounge: LoungeRoomEngine { loungeSession.rooms }
    public var projectFlow: ProjectFlowCoordinator { projectSession.coordinator }

    /// `composer` keeps the desk's drafts somewhere the host already publishes them
    /// (the Mac app's archive store); without one the workstation keeps them itself.
    public convenience init(store: LocalStateStore?, runner: any CLIRunning, services: WorkstationServices, composer: (any DeskComposer)? = nil,
                            startsBackgroundWork: Bool = true, outlets: WorkstationOutlets = WorkstationOutlets()) {
        let state = ArchiveState(persistence: store, runner: runner,
                                 report: { error, language in outlets.report(.saveFailed(error, language)) })
        self.init(state: state, activity: ActivityState(), services: services, composer: composer,
                  startsBackgroundWork: startsBackgroundWork, outlets: outlets)
    }

    /// A host with observable wrappers supplies their exact state and composer before loading.
    /// Every room runs members through that state's runner.
    package init(state: ArchiveState, activity: ActivityState, services: WorkstationServices,
                 composer: (any DeskComposer)?, startsBackgroundWork: Bool, outlets: WorkstationOutlets) {
        self.state = state
        self.activity = activity
        self.services = services
        self.startsBackgroundWork = startsBackgroundWork
        self.outlets = outlets
        let runner = state.runner
        let root = state.persistence?.root ?? FileManager.default.temporaryDirectory
        let workspace = LocalStateStore.workspace(in: root)
        let quotas = AccountQuotas(state: state, reader: services.quotaReader)
        self.quotas = quotas
        live = LiveSession.show(state: state, activity: activity, quotas: quotas, runner: runner, workspace: workspace,
                                stage: services.stage, broadcast: services.broadcast,
                                bodyExecutable: services.bodyExecutable, bodyServices: services.bodyServices,
                                quotaNow: services.now, report: { outlets.report(.live($0)) })
        broadcast = services.broadcast
        var roomServices = LoungeRoomServices(
            runner: runner, workspace: workspace, activity: activity,
            report: { outlets.report(.room($0)) },
            progress: { outlets.report(.roomProgress($0)) },
            notify: { outlets.notify(.room($0, $1)) })
        #if os(Windows)
        roomServices.confirmManualSends = true
        #endif
        let lounge = LoungeSession(state: state, services: roomServices)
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
        var life = MemberLifeServices(
            runner: runner, workspace: workspace, activity: activity,
            report: { outlets.report(.member($0)) },
            notify: { outlets.notify(.memoryProposal($0)) })
        life.willChangeProposals = { [changes] in changes.send() }
        memberLife = MemberLifeEngine(state: state, services: life)
        let outside = services.commandRooms
        commands = CommandRoomHub(archiveStore: state, activity: activity, quotas: quotas, runner: runner,
                                  dataFolder: root.appendingPathComponent("command-rooms", isDirectory: true),
                                  socketFolder: outside.socketFolder, toolExecutable: outside.toolExecutable,
                                  makeCommander: outside.makeCommander, delivery: outside.delivery, moveAside: outside.moveAside,
                                  prepareProject: projects.prepareUpgrade, selectProject: outlets.selectProject,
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
        selection = LoungeSelection(state.archive.rooms.first?.id)
        desk.backups.flushPendingCommands = { [weak commands] in commands?.flushPendingSave() }
        desk.backups.onChange = { [weak self] in self?.changes.send() }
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
        let room = selection.observeWillChange(body)
        return {
            archive.cancel()
            work.cancel()
            fields.cancel()
            room.cancel()
        }
    }

    /// App stores already subscribe to archive, activity and selection separately.
    package func observeLocalChanges(_ body: @escaping () -> Void) -> WillChangeSubscription {
        changes.observe(body)
    }

    package func installCallObserver() { state.installCallObserver(whileAlive: self) }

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

    func selectInitialRoom() { selection.id = state.archive.rooms.first(where: \.isLounge)?.id }

    /// Only lounge topics: the live show and roundtables have their own rooms.
    public func selectRoom(_ id: UUID) {
        guard !activity.roomRunning, state.archive.rooms.contains(where: { $0.id == id && $0.isLounge }) else { return }
        selection.id = id
    }

    /// A new lounge topic, by default carrying the previous topic's summary over.
    @discardableResult
    public func createRoom(carryOver: Bool = true) -> UUID? {
        guard let id = lounge.createRoom(after: activeRoom?.id, carryOver: carryOver) else { return nil }
        selection.id = id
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
        state.quitReason(restoreQuestionPending: unverifiedCopy != nil)
    }

    /// Use for an actual quit request. Querying quitReason alone never writes.
    public func prepareToQuit() -> QuitConfirmation.Reason? {
        if ready {
            state.saveBeforeQuit(desk.editing.drafts, commandsPending: commands.takePendingSaveForQuit())
        }
        return quitReason
    }

    package var writesPending: Bool { state.writesPending }

    /// A last edit may arrive while the material lock belongs to another
    /// process. Fold it in too, but never loop on a failed write.
    package func finishPendingWrites(afterDisconnect: Bool = false) async {
        while writesPending {
            await state.persistence?.writes.waitUntilIdle(afterDisconnect: afterDisconnect)
            if ready {
                state.saveBeforeQuit(desk.editing.drafts, commandsPending: commands.takePendingSaveForQuit(),
                                     retryFailure: false)
            }
        }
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

    /// The Mac app supplies its update check immediately before the daily opening.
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
        func windowOpened() {
            let now = host.services.now()
            host.outlets.beforeOpening(now)
            host.lounge.windowOpened(now: now)
        }
        func refreshModelCatalogs() {
            host.modelCatalogs.refresh(Executor.allCases, settings: host.state.archive.settings)
        }
        func installCallObserver() { host.installCallObserver() }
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
            host.outlets.resetEditors()
            host.desk.editing.reloadAfterRestore()
        }

        func startBackgroundWorkIfAllowed() {
            if host.startsBackgroundWork { host.startAutomationTimer() }
        }
    }
}
