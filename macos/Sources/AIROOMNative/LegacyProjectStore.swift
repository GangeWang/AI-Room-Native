import Combine
import Foundation
import AIROOMCore

@MainActor
final class LegacyProjectStore: ObservableObject {
    private let archiveStore: ArchiveStore
    private let activity: AgentActivity
    private let engine: LegacyProjectEngine
    private var sharedChanges: AnyCancellable?

    @Published var workflowDiscussionDraft = ""
    @Published var projectTitleDraft = ""
    @Published var projectTaskDraft = ""
    @Published var projectFolderDraft = ""

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
         runner: any CLIRunning, notify: @escaping @MainActor (String, String) -> Void) {
        self.archiveStore = archiveStore
        self.activity = activity
        engine = LegacyProjectEngine(state: archiveStore, services: LegacyProjectServices(
            runner: runner,
            isBusy: { [unowned activity] in activity.projectBusy },
            setBusy: { [unowned activity] in activity.projectBusy = $0 },
            report: { [unowned status] in status.message = $0 },
            notify: notify))
        sharedChanges = Publishers.Merge(archiveStore.objectWillChange, activity.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    var language: InterfaceLanguage { archiveStore.archive.settings.language }
    var projectBusy: Bool { activity.projectBusy }
    var projects: [ProjectRecord] { archiveStore.archive.projects }

    static func recoverInterruptedRuns(in archive: inout SavedState, reason: String) {
        LegacyProjectEngine.recoverInterruptedRuns(in: &archive, reason: reason)
    }

    // MARK: Multi-agent six-phase project flow (sequential, human-gated)
    func workflow(for id: UUID) -> TeamProjectWorkflow? { engine.workflow(for: id) }

    func discussProject(id: UUID) {
        if engine.discussProject(id: id, request: workflowDiscussionDraft) { workflowDiscussionDraft = "" }
    }

    func chooseWorkflowLeader(id: UUID, agent: MemberID) { engine.chooseWorkflowLeader(id: id, agent: agent) }
    func generateWorkflowProposal(id: UUID) { engine.generateWorkflowProposal(id: id) }
    func approveWorkflowAndRun(id: UUID) { engine.approveWorkflowAndRun(id: id) }

    func addProject() {
        guard engine.addProject(title: projectTitleDraft, folder: projectFolderDraft, task: projectTaskDraft) else { return }
        projectTitleDraft = ""; projectTaskDraft = ""; projectFolderDraft = ""
    }

    func updateProjectTask(id: UUID, task: String) { engine.updateProjectTask(id: id, task: task) }
    func startProject(id: UUID) { engine.startProject(id: id) }
    /// Optional second-agent read-only review. Never approves or writes project files automatically.
    func reviewProjectWithClaude(id: UUID) { engine.reviewProjectWithClaude(id: id) }
    func stopProject() { engine.stopProject() }
    func projectChanges(id: UUID) throws -> [FileChange] { try engine.projectChanges(id: id) }
    func projectPreview(id: UUID, path: String) throws -> (before: String, after: String) {
        try engine.projectPreview(id: id, path: path)
    }
    func acceptProject(id: UUID) { engine.acceptProject(id: id) }
    func rejectProject(id: UUID) { engine.rejectProject(id: id) }
}
