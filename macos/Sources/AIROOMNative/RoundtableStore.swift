import Combine
import Foundation
import AIROOMCore
import AIROOMWording

@MainActor
final class RoundtableStore: ObservableObject {
    private let archiveStore: ArchiveStore
    private let activity: AgentActivity
    private let status: WorkbenchStatus
    private let engine: RoundtableEngine
    var work: any StoppableWork { engine }
    private var sharedChanges: AnyCancellable?
    private let session: LoungeSession

    @Published var selectedRoundtableID: UUID?

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
         session: LoungeSession, engine: RoundtableEngine) {
        self.archiveStore = archiveStore
        self.activity = activity
        self.status = status
        self.session = session
        self.engine = engine
        sharedChanges = Publishers.Merge(archiveStore.objectWillChange, activity.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private var archive: SavedState { archiveStore.archive }
    private var persistence: LocalStateStore? { archiveStore.persistence }

    var roundtableRunning: Bool { activity.roundtableRunning }
    var storageAvailable: Bool { archiveStore.storageAvailable }
    var canOpenTopic: Bool { engine.canOpenStoredTopic }
    var statusMessage: String? { status.message }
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
    func resumeDeliberation(in roomID: UUID) { session.rooms.resume(roomID) }
    func pickHand(_ agent: MemberID?, in roomID: UUID) { session.rooms.pickHand(agent, in: roomID) }
    func stopDeliberation() { session.stop() }

    @discardableResult
    func openRoundtable(title: String, kind: RoundtableKind, material: String, attachments: [ChatAttachment],
                        folder: String = "", members: [MemberID], lead: MemberID, peerReview: Bool,
                        pickedFiles: [PickedMaterial] = []) -> Bool {
        guard canOpenTopic,
              let id = engine.open(title: title, kind: kind, material: material, attachments: attachments, folder: folder,
                                   members: members, lead: lead, peerReview: peerReview, pickedFiles: pickedFiles)
        else { return false }
        selectedRoundtableID = id
        return true
    }

    func prepareRoundtable(_ id: UUID) { engine.prepare(id) }
    func revealRoundtable(_ id: UUID, skipPendingReviews: Bool = false) { engine.reveal(id, skipPendingReviews: skipPendingReviews) }
    func recompileFindings(_ id: UUID) { engine.recompileFindings(id) }
    func sendToDeliberation(_ id: UUID, text: String) -> Bool { engine.sendToDeliberation(id, text: text) }
    func adoptCandidate(_ id: UUID, agent: MemberID?) { engine.adoptCandidate(id, agent: agent) }
    func concludeRoundtable(_ id: UUID, by agent: MemberID) { engine.conclude(id, by: agent) }
    func confirmConclusion(_ id: UUID) { engine.confirmConclusion(id) }
    func handoffTopicToFlow(_ id: UUID, flowID: UUID) { engine.handoff(id, toFlow: flowID) }

    func deleteRoundtable(_ id: UUID) {
        guard engine.delete(id) else { return }
        if selectedRoundtableID == id { selectedRoundtableID = archive.roundtableTopics.first?.id }
    }

    /// A picker may return after saving was suspended or another preparation started;
    /// the files are then dropped, and the sheet says so instead of showing nothing.
    func pickMaterial(_ urls: [URL], existingCount: Int = 0) -> (files: [PickedMaterial], problems: [String]) {
        guard canOpenTopic, let persistence else { return ([], urls.isEmpty ? [] : [Self.pickBlocked(language)]) }
        let result = AttachmentImporter(persistence: persistence).pickMaterial(urls, existingCount: existingCount)
        return (result.files, result.problems.map(RoomPresentation(language: language).failure))
    }

    static func pickBlocked(_ language: InterfaceLanguage) -> String {
        StudioI18n.t("現在不能附加檔案：存檔無法使用或圓桌正在進行，這次選的檔案沒有加入。",
                     "Files can't be attached right now: saving is unavailable or a roundtable is running. The files you picked were not added.",
                     language)
    }
}
