import Combine
import Foundation
import AIROOMCore

/// Publishes the command rooms to SwiftUI; `CommandRoomHub` in core runs them.
@MainActor
final class CommandRoomStore: ObservableObject {
    let hub: CommandRoomHub
    private var sharedChanges: AnyCancellable?

    init(archiveStore: ArchiveStore, activity: AgentActivity, quotas: AccountQuotaStore, runner: any CLITaskRunning, dataFolder: URL,
         socketFolder: URL = CommandRoomHub.defaultSocketFolder,
         worktree: CommandWorktree = CommandWorktree(),
         toolExecutable: @escaping () -> URL? = CommandRoomHub.bundledTool,
         makeCommander: @escaping (Executor, URL, AgentSessionPlan, String, String, NativeSettings) throws -> any CommanderSession
            = CommandRoomServices.agentSession,
         delivery: CommandRoomDelivery = CommandRoomDelivery(),
         moveAside: (@Sendable (URL) throws -> Void)? = nil,
         prepareProject: @escaping (String, String, [MemberID]) -> ProjectFlowDraft? = { _, _, _ in nil },
         selectProject: @escaping (UUID) -> Void = { _ in },
         notify: @escaping @MainActor (String, String) -> Void) {
        hub = CommandRoomHub(archiveStore: archiveStore.state, activity: activity.state, quotas: quotas.accounts,
                             runner: runner, dataFolder: dataFolder, socketFolder: socketFolder, worktree: worktree,
                             toolExecutable: toolExecutable, makeCommander: makeCommander, delivery: delivery,
                             moveAside: moveAside, prepareProject: prepareProject, selectProject: selectProject,
                             notify: { notice in
                                 let message = notice.message
                                 notify(message.title, message.body)
                             })
        hub.onChange = { [weak self] in self?.objectWillChange.send() }
        sharedChanges = archiveStore.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    /// The last thing that kept a room from starting, for the owner to read.
    var lastError: String? { hub.lastError?.displayText }
    /// A room whose folder is not a git repository yet, waiting for the owner to let AI Room initialise it.
    var pendingRepository: UUID? { hub.pendingRepository }
    var quotaWaits: CommandQuotaWaits { hub.quotaWaits }

    var language: InterfaceLanguage { hub.language }
    var rooms: [CommandRoom] { hub.rooms }
    func room(_ id: UUID) -> CommandRoom? { hub.room(id) }
    func isOpen(_ id: UUID) -> Bool { hub.isOpen(id) }
    var anyRunning: Bool { hub.anyRunning }
    func hasWorkToStop(_ id: UUID) -> Bool { hub.hasWorkToStop(id) }
    var pendingApprovalCount: Int { hub.pendingApprovalCount }

    // MARK: Members

    var enabledMemberIDs: [MemberID] { hub.enabledMemberIDs }
    var ownerName: String { hub.ownerName }
    var labels: CommandRoomLabels { CommandRoomLabels(language: language, name: { [unowned self] in self.memberName($0) }) }
    func memberName(_ member: MemberID) -> String { hub.memberName(member) }
    func executor(of member: MemberID) -> Executor { hub.executor(of: member) }
    func canCommand(_ member: MemberID) -> Bool { hub.canCommand(member) }
    func usesTools(_ member: MemberID) -> Bool { hub.usesTools(member) }
    func heldFiles(_ room: UUID, task: UUID) -> [String] { hub.heldFiles(room, task: task) }

    // MARK: Rooms

    @discardableResult
    func create(title: String, goal: String, folder: String, commander: MemberID, members: [MemberID], budgetLimit: Int) -> UUID? {
        hub.create(title: title, goal: goal, folder: folder, commander: commander, members: members, budgetLimit: budgetLimit)
    }
    func start(_ id: UUID) async { await hub.start(id) }
    @discardableResult
    func initializeRepository(_ id: UUID) -> Task<Void, Never>? { hub.initializeRepository(id) }
    func isInitializing(_ id: UUID) -> Bool { hub.isInitializing(id) }
    func cancelRepositoryInitialization() { hub.cancelRepositoryInitialization() }
    func clearError() { hub.clearError() }
    func send(_ id: UUID, _ text: String) { hub.send(id, text) }
    func pause(_ id: UUID) { hub.pause(id) }
    func setBudget(_ id: UUID, limit: Int) { hub.setBudget(id, limit: limit) }
    func decide(_ id: UUID, approval: UUID, approve: Bool, budgetLimit: Int? = nil) async {
        await hub.decide(id, approval: approval, approve: approve, budgetLimit: budgetLimit)
    }
    func stop(_ id: UUID) { hub.stop(id) }
    func end(_ id: UUID) { hub.end(id) }
    func stopAll() { hub.stopAll() }
    func recoverAfterLaunch(now: Date = .now) { hub.recoverAfterLaunch(now: now) }
    func reloadAfterRestore(now: Date = .now) { hub.reloadAfterRestore(now: now) }

    // MARK: The end

    func canDeliver(_ id: UUID) -> Bool { hub.canDeliver(id) }
    func deliveryPlan(_ id: UUID) async -> Result<CommandDeliveryPlan, Error> { await hub.deliveryPlan(id) }
    func pullRequestBody(_ id: UUID, plan: CommandDeliveryPlan) -> String { hub.pullRequestBody(id, plan: plan) }
    @discardableResult
    func deliver(_ id: UUID, approved: CommandDeliveryPlan, push: Bool, openPullRequest: Bool, title: String,
                 body: String) async -> CommandDeliverySubmission {
        await hub.deliver(id, approved: approved, push: push, openPullRequest: openPullRequest, title: title, body: body)
    }
    func projectMembers(_ id: UUID) -> [MemberID] { hub.projectMembers(id) }
    func canUpgrade(_ id: UUID) -> Bool { hub.canUpgrade(id) }
    func upgradeToProject(_ id: UUID) async { await hub.upgradeToProject(id) }
}
