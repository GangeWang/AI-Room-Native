import Combine
import Foundation
import AIROOMCore
import AIROOMWording

@MainActor
final class ArchiveStore: ObservableObject {
    /// The saved state and its file; this store adds the composers' drafts.
    let state: ArchiveState
    let memberImages: MemberImageCache
    @Published var chatDrafts: [MemberID: String] = [:]
    @Published var chatAttachments: [MemberID: [ChatAttachment]] = [:]

    private var stateSubscription: WillChangeSubscription?

    init(persistence: LocalStateStore?, runner: any CLIRunning, status: WorkbenchStatus) {
        state = ArchiveState(persistence: persistence, runner: runner, report: { error, language in
            status.message = BackupPresentation(language: language).saveFailure(error)
        })
        memberImages = MemberImageCache(state: state)
        memberImages.onAvailable = { [weak self] in self?.objectWillChange.send() }
        stateSubscription = state.observeWillChange { [weak self] in self?.objectWillChange.send() }
        // Chosen colors and names reach every view.
        state.onMembersChange = { saved in
            MemberDirectory.cards = Dictionary(saved.members.map { ($0.agent, $0) }, uniquingKeysWith: { first, _ in first })
            MemberDirectory.formerNames = saved.formerMembers
        }
    }

    var archive: SavedState { state.archive }
    var storageAvailable: Bool { state.storageAvailable }
    var storage: StorageStatus { state.storage }
    var attachmentRepairNotice: String? {
        BackupPresentation(language: archive.settings.language).attachmentRepairNotice(state.pendingAttachmentRepair)
    }
    var canEdit: Bool { state.canEdit }
    var persistence: LocalStateStore? { state.persistence }

    func acceptLoadedState(_ loaded: SavedState) { state.acceptLoadedState(loaded) }
    func persist() { state.persist() }
    func saveArchive(_ saved: SavedState? = nil) throws { try state.saveArchive(saved) }

    /// AIROOM's own call count for everyone running on a program.
    func callUsage(_ executor: Executor, day: String? = nil) -> CallUsage {
        Workstation.usage(executor, day: day, in: archive)
    }

    /// Every member, in card order.
    var memberIDs: [MemberID] { archive.members.map(\.agent) }

    /// Members whose card shows on the home page and in the sidebar.
    var visibleAgents: [MemberID] { archive.members.filter { !$0.cardHidden }.map(\.agent) }

    func memberName(_ agent: MemberID) -> String { archive.memberName(agent) }

    func card(_ agent: MemberID) -> MemberCard? { state.card(agent) }
    var enabledMemberIDs: [MemberID] { state.enabledMemberIDs }
    func executor(of agent: MemberID) -> Executor { state.executor(of: agent) }
}

extension ArchiveStore: DeskComposer {}
