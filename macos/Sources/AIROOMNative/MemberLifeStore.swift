import Combine
import Foundation
import AIROOMCore

@MainActor
final class MemberLifeStore: ObservableObject {
    private let archiveStore: ArchiveStore
    private let activity: AgentActivity
    private let status: WorkbenchStatus
    private let runner: any CLIRunning
    private let workspace: URL
    private let notify: @MainActor (String, String) -> Void
    private var archiveChanges: AnyCancellable?

    /// Desk topics a member is reading for memory proposals.
    @Published private(set) var proposingMemory: Set<UUID> = []

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
         runner: any CLIRunning, workspace: URL, notify: @escaping @MainActor (String, String) -> Void) {
        self.archiveStore = archiveStore
        self.activity = activity
        self.status = status
        self.runner = runner
        self.workspace = workspace
        self.notify = notify
        archiveChanges = archiveStore.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private var archive: SavedState {
        get { archiveStore.archive }
        set { archiveStore.archive = newValue }
    }
    private var storageAvailable: Bool { archiveStore.storageAvailable }
    private var statusMessage: String? {
        get { status.message }
        set { status.message = newValue }
    }
    var language: InterfaceLanguage { archive.settings.language }
    var members: [MemberCard] { archive.members }

    func card(_ agent: MemberID) -> MemberCard? { archiveStore.card(agent) }
    private func t(_ key: String) -> String { status.text(key, language: language) }
    private func persist() { archiveStore.persist() }

    private func memberIndex(_ agent: MemberID) -> Int? { archive.members.firstIndex(where: { $0.agent == agent }) }

    /// Applies a change to a member's memory entries; refused (with a reason) when it breaks the limits.
    @discardableResult
    func editMemories(_ agent: MemberID, _ change: (inout [MemoryEntry]) -> Void) -> Bool {
        guard storageAvailable, let index = memberIndex(agent) else { return false }
        var entries = archive.members[index].memories
        change(&entries)
        entries.removeAll { $0.text.isEmpty }
        do { try MemberLife.validate(entries) }
        catch { statusMessage = error.localizedDescription; return false }
        archive.members[index].memories = entries
        persist()
        return true
    }

    func addMemory(_ agent: MemberID, text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        return editMemories(agent) { $0.append(MemoryEntry(text: text, source: .manual)) }
    }

    func updateMemory(_ agent: MemberID, id: UUID, text: String) -> Bool {
        editMemories(agent) { entries in
            guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard entries[i].text != text else { return }
            entries[i].text = text
            entries[i].updatedAt = .now
        }
    }

    func importMemories(_ agent: MemberID, _ candidates: [MemoryCandidate]) {
        guard storageAvailable, let index = memberIndex(agent) else { return }
        var entries = archive.members[index].memories
        do {
            let off = try MemberLife.add(candidates, source: .imported, to: &entries)
            archive.members[index].memories = entries
            persist()
            statusMessage = off > 0
                ? t("已匯入；其中 \(off) 條超過啟用上限，先關閉保存，精簡後可再打開。")
                : t("已匯入 \(candidates.count) 條記憶。")
        } catch { statusMessage = error.localizedDescription }
    }

    /// Asks the topic's member which facts are worth keeping; they wait on the card for the owner.
    func proposeMemories(topicID: UUID) {
        guard storageAvailable, let topic = archive.conversations.first(where: { $0.id == topicID }),
              activity.isDeskIdle(topic.agent), !proposingMemory.contains(topicID),
              let member = archive.members.first(where: { $0.agent == topic.agent }),
              topic.messages.contains(where: { $0.role == .assistant && !$0.body.isEmpty }) else { return }
        proposingMemory.insert(topicID)
        let prompt = MemberLife.proposalPrompt(member: member, topic: topic, ownerName: archive.settings.ownerName)
        let settings = archive.settings
        Task {
            defer { proposingMemory.remove(topicID) }
            do {
                let text = try await runner.run(agent: topic.agent, prompt: String(prompt.prefix(30_000)), settings: settings,
                                                fallbackWorkspace: workspace, onUpdate: { _ in })
                guard let index = memberIndex(topic.agent) else { return }
                let known = Set((archive.members[index].memories + archive.members[index].memoryProposals).map(\.text))
                let fresh = MemberLife.parseProposals(text).filter { !known.contains($0) }
                guard !fresh.isEmpty else { statusMessage = t("\(member.name) 覺得這個話題沒有需要長期記住的事。"); return }
                let origin = "\(member.name) · 話題「\(topic.title)」"
                archive.members[index].memoryProposals += fresh.map { MemoryEntry(text: $0, source: .proposed, origin: origin) }
                persist()
                statusMessage = t("\(member.name) 提議了 \(fresh.count) 條記憶，到「成員」頁確認。")
                notify(t("\(member.name) 提議了新的記憶"), fresh.joined(separator: "\n"))
            } catch {
                statusMessage = t("記憶提議沒有完成：\(error.localizedDescription)")
            }
        }
    }

    func resolveProposal(_ agent: MemberID, id: UUID, keep: Bool) {
        guard let index = memberIndex(agent),
              let proposal = archive.members[index].memoryProposals.first(where: { $0.id == id }) else { return }
        if keep {
            var entry = proposal
            entry.createdAt = .now
            guard editMemories(agent, { $0.append(entry) }) else { return }
        }
        archive.members[index].memoryProposals.removeAll { $0.id == id }
        persist()
    }

    /// Routine, quirks, relations and talkativeness, trimmed to their limits.
    func updateLife(_ agent: MemberID, _ change: (inout MemberCard) -> Void) {
        guard storageAvailable, let index = memberIndex(agent) else { return }
        var card = archive.members[index]
        change(&card)
        // Bounded but not reflowed, so typing a space between words still works; prompts trim.
        card.routine = card.routine.reduce(into: [:]) { result, item in
            let value = String(item.value.replacingOccurrences(of: "\n", with: " ").prefix(MemberLife.routineLimit))
            if RoutinePeriod(rawValue: item.key) != nil, !value.trimmingCharacters(in: .whitespaces).isEmpty { result[item.key] = value }
        }
        var seen = Set<String>()
        card.quirks = card.quirks.map { MemberLife.clean($0, max: MemberLife.quirkLimit) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(MemberLife.quirksMax).map { $0 }
        var related = Set<MemberID>()
        card.relations = card.relations.map { MemberRelation(agent: $0.agent, text: String($0.text.replacingOccurrences(of: "\n", with: " ").prefix(MemberLife.relationLimit))) }
            .filter { $0.agent != agent && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty && related.insert($0.agent).inserted }
        archive.members[index] = card
        persist()
    }
}
