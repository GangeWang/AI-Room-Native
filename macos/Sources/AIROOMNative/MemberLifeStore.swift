import Combine
import Foundation
import AIROOMCore

@MainActor
final class MemberLifeStore: ObservableObject {
    private let archiveStore: ArchiveStore
    private let engine: MemberLifeEngine
    private var archiveChanges: AnyCancellable?

    /// Desk topics a member is reading for memory proposals.
    @Published private(set) var proposingMemory: Set<UUID> = []

    // Import, reset and restore may replace a persona with the same text and ID.
    private var personaGenerations: [UUID: Int] = [:]

    func personaGeneration(for id: UUID) -> Int { personaGenerations[id, default: 0] }
    func willReplacePersona(_ id: UUID) { personaGenerations[id, default: 0] += 1 }

    func reloadAfterRestore() {
        for member in members { willReplacePersona(member.id) }
    }

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
         runner: any CLIRunning, workspace: URL, notify: @escaping @MainActor (String, String) -> Void) {
        self.archiveStore = archiveStore
        engine = MemberLifeEngine(state: archiveStore.state, services: MemberLifeServices(
            runner: runner, workspace: workspace,
            activity: activity.state,
            report: { status.message = MemberPresentation(language: archiveStore.archive.settings.language).text($0) },
            notify: { notice in
                let message = MemberPresentation.notification(notice)
                notify(message.title, message.body)
            }))
        archiveChanges = archiveStore.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        engine.onProposingChange = { [weak self] in self?.proposingMemory = $0 }
    }

    var language: InterfaceLanguage { archiveStore.archive.settings.language }
    var members: [MemberCard] { archiveStore.archive.members }

    func card(_ agent: MemberID) -> MemberCard? { archiveStore.card(agent) }

    /// Applies a change to a member's memory entries; refused (with a reason) when it breaks the limits.
    @discardableResult
    func editMemories(_ agent: MemberID, _ change: (inout [MemoryEntry]) -> Void) -> Bool { engine.editMemories(agent, change) }
    func addMemory(_ agent: MemberID, text: String) -> Bool { engine.addMemory(agent, text: text) }
    func updateMemory(_ agent: MemberID, id: UUID, text: String) -> Bool { engine.updateMemory(agent, id: id, text: text) }
    func importMemories(_ agent: MemberID, _ candidates: [MemoryCandidate]) { engine.importMemories(agent, candidates) }
    /// Asks the topic's member which facts are worth keeping; they wait on the card for the owner.
    func proposeMemories(topicID: UUID) { engine.proposeMemories(topicID: topicID) }
    func resolveProposal(_ agent: MemberID, id: UUID, keep: Bool) { engine.resolveProposal(agent, id: id, keep: keep) }
    /// Routine, quirks, relations and talkativeness, trimmed to their limits.
    func updateLife(_ agent: MemberID, _ change: (inout MemberCard) -> Void) { engine.updateLife(agent, change) }
}
