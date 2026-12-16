import Combine
import Foundation
import AIROOMCore

@MainActor
final class ProjectFlowStore: ObservableObject {
    private let archiveStore: ArchiveStore
    private let activity: AgentActivity
    private let status: WorkbenchStatus
    let session: ProjectSession
    private var coordinator: ProjectFlowCoordinator { session.coordinator }
    private var sharedChanges: AnyCancellable?
    let quotas: AccountQuotaStore
    private let lounge: LoungeSession

    @Published var selectedFlowID: UUID?
    /// What the project room is doing right now, shown inline.
    @Published private(set) var flowActivity: String?
    /// Disputed tasks the lead is ruling on right now (task → lead); the owner's card waits.
    @Published private(set) var leadRulings: [UUID: MemberID] = [:]

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
         runner: any CLIRunning, workspace: URL, quotas: AccountQuotaStore, lounge: LoungeSession,
         notify: @escaping @MainActor (String, String) -> Void) {
        self.archiveStore = archiveStore
        self.activity = activity
        self.status = status
        self.quotas = quotas
        self.lounge = lounge
        var showProgress: (String?) -> Void = { _ in }
        session = ProjectSession(state: archiveStore.state, runner: runner, workspace: workspace,
                                 activity: activity.state, quotas: quotas.accounts, lounge: lounge,
                                 report: { result in
                                     let presentation = ProjectPresentation(language: archiveStore.archive.settings.language)
                                     status.message = result.map(presentation.report)
                                 },
                                 progress: { showProgress($0.map(ProjectPresentation.progress)) },
                                 notify: { notice in
                                     let message = ProjectPresentation.notification(notice)
                                     notify(message.title, message.body)
                                 })
        sharedChanges = Publishers.Merge3(archiveStore.objectWillChange, activity.objectWillChange, quotas.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
        showProgress = { [weak self] in self?.flowActivity = $0 }
        coordinator.onLeadRulingsChange = { [weak self] in self?.leadRulings = $0 }
    }

    private var archive: SavedState { archiveStore.archive }
    var storage: StorageStatus { archiveStore.storage }
    var canRunProjects: Bool { storage.canPersist }
    var language: InterfaceLanguage { archive.settings.language }

    var flowRunning: Bool { activity.flowRunning }
    var canDeleteFlow: Bool { coordinator.canDelete }
    func interruptedProjects() throws -> [InterruptedProject] { try coordinator.interruptedProjects() }
    func dismissInterruptedProject(_ item: InterruptedProject) throws {
        try coordinator.dismissInterruptedProject(item)
    }
    func restoreInterruptedProject(_ id: UUID) throws {
        try coordinator.restoreInterruptedProject(id)
        selectedFlowID = id
    }
    var roomRunning: Bool { activity.roomRunning }
    var flows: [ProjectFlow] { archive.projectFlows }
    var members: [MemberCard] { archive.members }
    var enabledMemberIDs: [MemberID] { archiveStore.enabledMemberIDs }

    func room(for flow: ProjectFlow) -> TeamRoom? {
        flow.roomID.flatMap { id in archive.rooms.first { $0.id == id } }
    }

    func memberName(_ agent: MemberID) -> String { archive.memberName(agent) }
    func executor(of agent: MemberID) -> Executor { archiveStore.executor(of: agent) }

    func createFlow(title: String, folder: String, members: [MemberID], reviewLevel: ReviewLevel) {
        if let id = coordinator.create(title: title, folder: folder, members: members, reviewLevel: reviewLevel) {
            selectedFlowID = id
        }
    }

    func stopDiscussion() { lounge.stop() }

    func sayInProject(_ id: UUID, text: String) -> Bool { coordinator.say(id, text: text) }
    /// Step 2 → 3: the chosen lead drafts the plan.
    func chooseFlowLead(_ id: UUID, agent: MemberID) { coordinator.chooseLead(id, agent: agent) }
    func requestPlanChange(_ id: UUID, note: String) { coordinator.requestPlanChange(id, note: note) }
    /// Step 3 → 4: the user confirms the plan and starts work.
    func confirmPlan(_ id: UUID, reviewLevel: ReviewLevel, note: String = "") {
        coordinator.confirmPlan(id, reviewLevel: reviewLevel, note: note)
    }
    /// 按原計劃開始 (with an optional 附言 for this round).
    func startRound(_ id: UUID, note: String) { coordinator.startRound(id, note: note) }
    func pauseFlow(_ id: UUID) { coordinator.pause(id) }
    /// 繼續 / 接著做: failed tasks go again (a fix or review resumes on its copy); quota waits are cleared.
    func resumeFlow(_ id: UUID) { coordinator.resume(id) }
    func stopFlow() { coordinator.stop() }
    func setFlowParallel(_ id: UUID, _ value: Int) { coordinator.setParallel(id, value) }

    /// The owner rules on an author's disputes (支持作者 / 維持複核), then the task goes on.
    func ruleDisputes(_ id: UUID, taskID: UUID, verdicts: [String: FlowVerdict]) {
        coordinator.ruleDisputes(id, taskID: taskID, verdicts: verdicts)
    }

    /// 換人接手: the member out of quota hands their unfinished tasks in this round to another member.
    func handOverQuotaWork(_ id: UUID, from agent: MemberID, to other: MemberID) {
        coordinator.handOverQuotaWork(id, from: agent, to: other)
    }

    func flowQuotaTick(now: Date = .now) { session.quotaWaits.tick(now: now) }
    func flowRoundChanges(_ id: UUID) -> [FileChange] { coordinator.roundChanges(id) }
    func flowPreview(_ id: UUID, path: String) -> (before: String, after: String)? { coordinator.preview(id, path: path) }
    /// Step 5: 通過 writes the round into the project folder (conflict-checked).
    func acceptRound(_ id: UUID) { coordinator.acceptRound(id) }
    /// 駁回: the round goes back with the user's opinion; each member gets a fix task on the same copy.
    func returnRound(_ id: UUID, opinion: String) { coordinator.returnRound(id, opinion: opinion) }
    /// 開始新的一段工作: keeps the room and carries this segment's summary forward.
    func startNewSegment(_ id: UUID) { coordinator.startNewSegment(id) }
    /// @ a member at work: 安排新任務.
    func addFlowTask(_ id: UUID, member: MemberID, goal: String) -> Bool { coordinator.addTask(id, member: member, goal: goal) }
    /// @ a member at work: 補充到他目前的任務.
    func supplementFlowTask(_ id: UUID, member: MemberID, text: String) -> Bool { coordinator.supplementTask(id, member: member, text: text) }

    /// 成員匯報: ask a member about their work (read-only, no task changes).
    func askFlowMember(_ id: UUID, member: MemberID, question: String, answer: @escaping (String) -> Void) {
        coordinator.ask(id, member: member, question: question, answer: answer)
    }

    func deleteFlow(_ id: UUID) {
        guard coordinator.delete(id) else { return }
        if selectedFlowID == id { selectedFlowID = archive.projectFlows.first?.id }
    }
}
