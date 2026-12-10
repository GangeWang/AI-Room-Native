import Combine
import Foundation
import AIROOMCore

@MainActor
final class RoundtableStore: ObservableObject {
    private let archiveStore: ArchiveStore
    private let activity: AgentActivity
    private let status: WorkbenchStatus
    private let engine: RoundtableEngine
    private var sharedChanges: AnyCancellable?
    let lounge: LoungeStore

    @Published var selectedRoundtableID: UUID?

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
         runner: any CLIRunning, workspace: URL, lounge: LoungeStore,
         notify: @escaping @MainActor (String, String) -> Void = { _, _ in }) {
        self.archiveStore = archiveStore
        self.activity = activity
        self.status = status
        self.lounge = lounge
        engine = RoundtableEngine(state: archiveStore, deliberation: lounge, services: RoundtableServices(
            runner: runner, workspace: workspace,
            isRunning: { [unowned activity] in activity.roundtableRunning },
            setRunning: { [unowned activity] in activity.roundtableRunning = $0 },
            roomRunning: { [unowned activity] in activity.roomRunning },
            report: { [unowned status] in status.message = $0 },
            notify: notify))
        sharedChanges = Publishers.Merge(archiveStore.objectWillChange, activity.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private var archive: SavedState {
        get { archiveStore.archive }
        set { archiveStore.archive = newValue }
    }
    private var persistence: LocalStateStore? { archiveStore.persistence }

    var roundtableRunning: Bool { activity.roundtableRunning }
    var roomRunning: Bool { activity.roomRunning }
    var language: InterfaceLanguage { archive.settings.language }
    var topics: [RoundtableTopic] { archive.roundtableTopics }
    var legacyTopics: [StoredRoundtable] { archive.roundtables }
    var handoffProjects: [ProjectFlow] { archive.projectFlows.filter { $0.step != .completed } }
    var enabledMemberIDs: [MemberID] { archiveStore.enabledMemberIDs }
    var memberIDs: [MemberID] { archive.members.map(\.agent) }

    func memberName(_ agent: MemberID) -> String { archive.memberName(agent) }

    func room(for topic: RoundtableTopic) -> TeamRoom? {
        topic.roomID.flatMap { id in archive.rooms.first { $0.id == id } }
    }

    func projectTitle(_ id: UUID) -> String {
        archive.projectFlows.first { $0.id == id }?.title
            ?? archive.projects.first { $0.id == id }?.title ?? ""
    }

    func stopRoundtable() { engine.stop() }

    func openRoundtable(title: String, kind: RoundtableKind, material: String, attachments: [ChatAttachment],
                        folder: String = "", members: [MemberID], lead: MemberID, peerReview: Bool) {
        if let id = engine.open(title: title, kind: kind, material: material, attachments: attachments, folder: folder,
                                members: members, lead: lead, peerReview: peerReview) {
            selectedRoundtableID = id
        }
    }

    func prepareRoundtable(_ id: UUID) { engine.prepare(id) }
    func revealRoundtable(_ id: UUID, skipPendingReviews: Bool = false) { engine.reveal(id, skipPendingReviews: skipPendingReviews) }
    func recompileFindings(_ id: UUID) { engine.recompileFindings(id) }
    func sendToDeliberation(_ id: UUID, text: String) { engine.sendToDeliberation(id, text: text) }
    func adoptCandidate(_ id: UUID, agent: MemberID?) { engine.adoptCandidate(id, agent: agent) }
    func concludeRoundtable(_ id: UUID, by agent: MemberID) { engine.conclude(id, by: agent) }
    func confirmConclusion(_ id: UUID) { engine.confirmConclusion(id) }
    func handoffTopicToFlow(_ id: UUID, flowID: UUID) { engine.handoff(id, toFlow: flowID) }

    func deleteRoundtable(_ id: UUID) {
        guard engine.delete(id) else { return }
        if selectedRoundtableID == id { selectedRoundtableID = archive.roundtableTopics.first?.id }
    }

    /// Stores files picked for a new roundtable topic (same sealed store as desk attachments).
    func storeRoundtableAttachments(_ urls: [URL]) -> [ChatAttachment] {
        guard let persistence else { return [] }
        return urls.prefix(AttachmentPolicy.maxPerMessage).compactMap { url in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let attachment = try AttachmentPolicy.classify(fileName: url.lastPathComponent, data: data)
                try persistence.storeAttachment(data, id: attachment.id)
                return attachment
            } catch { status.message = error.localizedDescription; return nil }
        }
    }
}
