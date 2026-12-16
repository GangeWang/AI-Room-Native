import Combine
import Foundation
import AIROOMCore

@MainActor
final class LegacyProjectStore: ObservableObject {
    private let archiveStore: ArchiveStore
    private let activity: AgentActivity
    private let engine: LegacyProjectEngine
    var work: any StoppableWork { engine }
    private var sharedChanges: AnyCancellable?

    // Unsent discussion text belongs to one project in the current archive, in memory only.
    struct DiscussionTarget: Hashable {
        let projectID: UUID
        fileprivate let generation: Int
    }

    private(set) var restoreGeneration = 0
    @Published private var discussionDrafts: [UUID: String] = [:]
    @Published var projectTitleDraft = ""
    @Published var projectTaskDraft = ""
    @Published var projectFolderDraft = ""

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
         runner: any CLIRunning, notify: @escaping @MainActor (String, String) -> Void) {
        self.archiveStore = archiveStore
        self.activity = activity
        engine = LegacyProjectEngine(state: archiveStore.state, services: LegacyProjectServices(
            runner: runner,
            activity: activity.state,
            report: { status.message = ProjectPresentation(language: archiveStore.archive.settings.language).legacy($0) },
            notify: { notice in
                let message = ProjectPresentation.notification(notice)
                notify(message.title, message.body)
            }))
        sharedChanges = Publishers.Merge(archiveStore.objectWillChange, activity.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    var storage: StorageStatus { archiveStore.storage }
    var canRunProjects: Bool { storage.canPersist }
    var canEdit: Bool { archiveStore.canEdit }
    var language: InterfaceLanguage { archiveStore.archive.settings.language }
    var projectBusy: Bool { activity.projectBusy }
    var projects: [ProjectRecord] { archiveStore.archive.projects }

    // MARK: Multi-agent six-phase project flow (sequential, human-gated)
    func workflow(for id: UUID) -> TeamProjectWorkflow? { engine.workflow(for: id) }

    func discussionTarget(for id: UUID) -> DiscussionTarget {
        DiscussionTarget(projectID: id, generation: restoreGeneration)
    }

    subscript(draft target: DiscussionTarget) -> String {
        get {
            guard target.generation == restoreGeneration else { return "" }
            return discussionDrafts[target.projectID] ?? ""
        }
        set {
            guard target.generation == restoreGeneration, archiveStore.canEdit else { return }
            discussionDrafts[target.projectID] = newValue.isEmpty ? nil : newValue
        }
    }

    func reloadAfterRestore() {
        // A delayed edit from the previous archive may carry the same project ID.
        restoreGeneration += 1
        discussionDrafts.removeAll()
    }

    func discussProject(_ target: DiscussionTarget) {
        let draft = self[draft: target]
        guard engine.discussProject(id: target.projectID, request: draft) else { return }
        discussionDrafts[target.projectID] = nil
    }

    func chooseWorkflowLeader(id: UUID, agent: MemberID) { engine.chooseWorkflowLeader(id: id, agent: agent) }
    func generateWorkflowProposal(id: UUID) { engine.generateWorkflowProposal(id: id) }
    func approveWorkflowAndRun(id: UUID) { engine.approveWorkflowAndRun(id: id) }

    func addProject() {
        guard engine.addProject(title: projectTitleDraft, folder: projectFolderDraft, task: projectTaskDraft) else { return }
        projectTitleDraft = ""; projectTaskDraft = ""; projectFolderDraft = ""
    }

    func updateProjectTask(id: UUID, task: String) {
        guard canEdit else { return }
        engine.updateProjectTask(id: id, task: task)
    }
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
