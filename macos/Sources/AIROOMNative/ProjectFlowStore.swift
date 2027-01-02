import Combine
import Foundation
import AIROOMCore
import AIROOMWording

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
    private let confirmMissing: @MainActor (MissingRoundCopy, InterfaceLanguage) -> MissingRoundCopy.Choice?

    @Published var selectedFlowID: UUID?
    /// What the project room is doing right now, shown inline.
    @Published private var progress: ProjectProgress?
    var flowActivity: String? { progress.map(ProjectPresentation(language: language).progress) }
    /// Disputed tasks the lead is ruling on right now (task → lead); the owner's card waits.
    @Published private(set) var leadRulings: [UUID: MemberID] = [:]

    func showProgress(_ value: ProjectProgress?) { progress = value }

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
         session: ProjectSession, quotas: AccountQuotaStore, lounge: LoungeSession,
         confirmMissing: @escaping @MainActor (MissingRoundCopy, InterfaceLanguage) -> MissingRoundCopy.Choice? = MissingRoundConfirmation.ask) {
        self.archiveStore = archiveStore
        self.activity = activity
        self.status = status
        self.quotas = quotas
        self.lounge = lounge
        self.confirmMissing = confirmMissing
        self.session = session
        sharedChanges = Publishers.Merge3(archiveStore.objectWillChange, activity.objectWillChange, quotas.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
        coordinator.onLeadRulingsChange = { [weak self] in self?.leadRulings = $0 }
    }

    private var archive: SavedState { archiveStore.archive }
    var storage: StorageStatus { archiveStore.storage }
    var canRunProjects: Bool { storage.canPersist }
    var language: InterfaceLanguage { archive.settings.language }

    var flowRunning: Bool { activity.flowRunning }
    var canDeleteFlow: Bool { coordinator.canDelete }
    func canDeleteFlow(_ id: UUID) -> Bool { canDeleteFlow && !hasPendingWrite(id) }
    func deletionNotice(_ id: UUID) -> String {
        ProjectDeletionPresentation(language: language).notice(coordinator.retainedBackups(id))
    }
    func hasPendingWrite(_ id: UUID) -> Bool { coordinator.hasPendingWrite(id) }
    func writeCheck(_ id: UUID) -> ProjectWriteCheck? { coordinator.writeCheck(id) }
    func resolveWrite(_ notice: ProjectWriteNotice, manual: Bool) throws {
        defer { objectWillChange.send() }
        if manual { try coordinator.finishManualWrite(notice) }
        else { try coordinator.recoverWrite(notice) }
    }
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
    @discardableResult
    func requestPlanChange(_ id: UUID, note: String) -> Bool { coordinator.requestPlanChange(id, note: note) }
    func retryPlanChange(_ id: UUID) { coordinator.retryPlanChange(id) }
    /// Step 3 → 4: the user confirms the plan and starts work.
    @discardableResult
    func confirmPlan(_ id: UUID, reviewLevel: ReviewLevel, note: String = "") -> Bool {
        coordinator.confirmPlan(id, reviewLevel: reviewLevel, note: note)
    }
    /// 按原計劃開始 (with an optional 附言 for this round).
    @discardableResult
    func startRound(_ id: UUID, note: String) -> Bool { coordinator.startRound(id, note: note) }
    func pauseFlow(_ id: UUID) { coordinator.pause(id) }
    /// 繼續 / 接著做: failed tasks go again (a fix or review resumes on its copy); quota waits are cleared.
    func resumeFlow(_ id: UUID) {
        do {
            while let review = try coordinator.reviewRoundLimit(id) {
                guard let (choice, rows) = RoundLimitConfirmation.ask(review, language: language) else { return }
                try coordinator.resolveRoundLimit(review, action: choice, indices: rows)
            }
        } catch {
            status.message = ProjectPresentation(language: language).report(.applyFailed(error))
            return
        }
        _ = continuing(id, .finishTasks) { coordinator.resume(id, decision: $0) }
    }
    func stopFlow(_ id: UUID) { coordinator.stop(id) }
    var runningProject: ProjectFlow? {
        guard flowRunning, let id = coordinator.runningProjectID else { return nil }
        return flows.first { $0.id == id }
    }
    func showRunningProject(_ id: UUID) {
        if runningProject?.id == id { selectedFlowID = id }
    }
    func setFlowParallel(_ id: UUID, _ value: Int) { coordinator.setParallel(id, value) }

    /// The owner rules on an author's disputes (支持作者 / 維持複核), then the task goes on.
    func ruleDisputes(_ id: UUID, taskID: UUID, verdicts: [String: FlowVerdict]) {
        coordinator.ruleDisputes(id, taskID: taskID, verdicts: verdicts)
    }

    func writingHandoff(for flow: ProjectFlow, from agent: MemberID) -> ProjectWritingHandoff? {
        guard !flowRunning else { return nil }
        return ProjectWritingHandoff(flow: flow, from: agent, archive: archive) { QuotaSignal.blocks(quotas.quota(of: $0)) }
    }

    /// A menu can stay open across a state change. Never turn an old request
    /// to write a report into an assignment for a different task or round.
    func delegateWriting(_ shown: ProjectFlow, wait: FlowQuotaWait, to writer: MemberID) {
        guard let current = flows.first(where: { $0.id == shown.id }),
              current.step == shown.step, current.activeRound?.id == shown.activeRound?.id,
              current.quotaWaits.contains(where: { $0.id == wait.id && $0.agent == wait.agent }),
              writingHandoff(for: current, from: wait.agent)?.candidates.contains(writer) == true else { return }
        coordinator.handOverQuotaWork(current.id, from: wait.agent, to: writer)
    }

    func taskHandoff(for flow: ProjectFlow, from agent: MemberID) -> ProjectTaskHandoff? {
        coordinator.taskHandoff(for: flow, from: agent) { QuotaSignal.blocks(quotas.quota(of: $0)) }
    }

    /// Revalidate the specific wait and tasks, even if the next action would also use this writer.
    func handOverQuotaWork(_ shown: ProjectFlow, wait: FlowQuotaWait, to other: MemberID) {
        guard let current = flows.first(where: { $0.id == shown.id }),
              current.activeRound?.status == shown.activeRound?.status, current.paused == shown.paused,
              current.quotaWaits.contains(where: { $0.id == wait.id && $0.agent == wait.agent }),
              let handoff = taskHandoff(for: current, from: wait.agent),
              handoff == taskHandoff(for: shown, from: wait.agent), handoff.candidates.contains(other) else { return }
        coordinator.handOverQuotaWork(current.id, from: wait.agent, to: other)
    }

    func flowQuotaTick(now: Date = .now) { session.quotaWaits.tick(now: now) }
    func flowRoundChanges(_ id: UUID) -> ProjectRoundFiles {
        ProjectRoundFiles(words: ProjectPresentation(language: language)) { try coordinator.roundChanges(id) }
    }
    func flowPreview(_ id: UUID, path: String) -> (before: String, after: String)? { coordinator.preview(id, path: path) }
    /// Step 5: 通過 writes the round into the project folder (conflict-checked).
    func acceptRound(_ id: UUID) {
        _ = continuing(id, .finishTasks) { coordinator.acceptRound(id, decision: $0) }
        // An interrupted write can leave a new journal without changing the saved plan.
        objectWillChange.send()
    }
    /// 駁回: the round goes back with the user's opinion; each member gets a fix task on the same copy.
    func returnRound(_ id: UUID, opinion: String) -> Bool {
        continuing(id, .revise) { coordinator.returnRound(id, opinion: opinion, decision: $0) } ?? false
    }
    /// 開始新的一段工作: keeps the room and carries this segment's summary forward.
    func startNewSegment(_ id: UUID) { coordinator.startNewSegment(id) }
    /// @ a member at work: 安排新任務.
    func addFlowTask(_ id: UUID, member: MemberID, goal: String) -> Bool {
        continuing(id, .addTask) { coordinator.addTask(id, member: member, goal: goal, decision: $0) } ?? false
    }

    private func continuing<T>(_ id: UUID, _ action: MissingRoundCopy.Action,
                               run: (MissingRoundCopy.Decision?) -> T) -> T? {
        do {
            guard let question = try coordinator.missingCopy(id, for: action) else { return run(nil) }
            guard let choice = confirmMissing(question, language) else { return nil }
            return run(question.choosing(choice))
        } catch {
            status.message = ProjectPresentation(language: language).report(.applyFailed(error))
            return nil
        }
    }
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
