import Foundation

/// Everything members' memories and life details use from outside, passed in so tests can use stand-ins.
public struct MemberLifeServices {
    public var runner: any CLITaskRunning
    /// The working folder calls fall back to when the settings name none.
    public var workspace: URL
    /// What is running across the app; features that must not overlap check it here.
    public var activity: ActivityState
    /// A line for the status bar.
    public var report: @MainActor (String) -> Void
    /// Something the owner should see now: a title and a line.
    public var notify: @MainActor (String, String) -> Void

    public init(runner: any CLITaskRunning, workspace: URL, activity: ActivityState,
                report: @escaping @MainActor (String) -> Void = { _ in },
                notify: @escaping @MainActor (String, String) -> Void = { _, _ in }) {
        self.runner = runner
        self.workspace = workspace
        self.activity = activity
        self.report = report
        self.notify = notify
    }
}

/// Members' long-term memories (kept, imported, proposed by the member) and their
/// routine, quirks and relations, within the limits the prompts can carry.
@MainActor
public final class MemberLifeEngine: SavedStateBacked {
    let state: any SavedStateHolding
    private let services: MemberLifeServices

    /// Desk topics a member is reading for memory proposals.
    public private(set) var proposingMemory: Set<UUID> = [] { didSet { onProposingChange?(proposingMemory) } }
    public var onProposingChange: ((Set<UUID>) -> Void)?

    public init(state: any SavedStateHolding, services: MemberLifeServices) {
        self.state = state
        self.services = services
    }

    private func memberIndex(_ agent: MemberID) -> Int? { archive.members.firstIndex(where: { $0.agent == agent }) }

    /// Applies a change to a member's memory entries; refused (with a reason) when it breaks the limits.
    @discardableResult
    public func editMemories(_ agent: MemberID, _ change: (inout [MemoryEntry]) -> Void) -> Bool {
        guard state.canEdit, let index = memberIndex(agent) else { return false }
        var entries = archive.members[index].memories
        change(&entries)
        entries.removeAll { $0.text.isEmpty }
        do { try MemberLife.validate(entries) }
        catch { services.report(error.localizedDescription); return false }
        archive.members[index].memories = entries
        persist()
        return true
    }

    public func addMemory(_ agent: MemberID, text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        return editMemories(agent) { $0.append(MemoryEntry(text: text, source: .manual)) }
    }

    public func updateMemory(_ agent: MemberID, id: UUID, text: String) -> Bool {
        editMemories(agent) { entries in
            guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard entries[i].text != text else { return }
            entries[i].text = text
            entries[i].updatedAt = .now
        }
    }

    public func importMemories(_ agent: MemberID, _ candidates: [MemoryCandidate]) {
        guard state.canEdit, let index = memberIndex(agent) else { return }
        var entries = archive.members[index].memories
        do {
            let off = try MemberLife.add(candidates, source: .imported, to: &entries)
            archive.members[index].memories = entries
            persist()
            services.report(off > 0
                ? t("已匯入；其中 \(off) 條超過啟用上限，先關閉保存，精簡後可再打開。")
                : t("已匯入 \(candidates.count) 條記憶。"))
        } catch { services.report(error.localizedDescription) }
    }

    /// Asks the topic's member which facts are worth keeping; they wait on the card for the owner.
    public func proposeMemories(topicID: UUID) {
        guard state.canEdit, let topic = archive.conversations.first(where: { $0.id == topicID }),
              services.activity.isDeskIdle(topic.agent), !proposingMemory.contains(topicID),
              let member = archive.members.first(where: { $0.agent == topic.agent }),
              topic.messages.contains(where: { $0.role == .assistant && !$0.body.isEmpty }) else { return }
        proposingMemory.insert(topicID)
        let prompt = MemberLife.proposalPrompt(member: member, topic: topic, ownerName: archive.settings.ownerName)
        let settings = archive.settings
        Task {
            defer { proposingMemory.remove(topicID) }
            do {
                let text = try await services.runner.runDetailed(id: UUID(), agent: topic.agent, prompt: String(prompt.prefix(30_000)),
                                                                 settings: settings, fallbackWorkspace: services.workspace,
                                                                 access: .readOnly, options: CLIRunOptions(), onUpdate: { _ in }).text
                // The CLI takes a while; the owner may have suspended saving meanwhile. A proposal
                // written then would sit in memory and be written to disk by a later save.
                guard state.canEdit else {
                    services.report(t("記憶提議沒有寫入：存檔目前無法使用，請先恢復存檔再試一次。"))
                    return
                }
                guard let index = memberIndex(topic.agent) else { return }
                let known = Set((archive.members[index].memories + archive.members[index].memoryProposals).map(\.text))
                let fresh = MemberLife.parseProposals(text).filter { !known.contains($0) }
                guard !fresh.isEmpty else { services.report(t("\(member.name) 覺得這個話題沒有需要長期記住的事。")); return }
                let origin = "\(member.name) · 話題「\(topic.title)」"
                archive.members[index].memoryProposals += fresh.map { MemoryEntry(text: $0, source: .proposed, origin: origin) }
                persist()
                services.report(t("\(member.name) 提議了 \(fresh.count) 條記憶，到「成員」頁確認。"))
                services.notify(t("\(member.name) 提議了新的記憶"), fresh.joined(separator: "\n"))
            } catch {
                services.report(t("記憶提議沒有完成：\(error.localizedDescription)"))
            }
        }
    }

    /// Keeps or drops a proposal; both change the archive, so neither happens while it cannot be edited.
    public func resolveProposal(_ agent: MemberID, id: UUID, keep: Bool) {
        guard state.canEdit, let index = memberIndex(agent),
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
    public func updateLife(_ agent: MemberID, _ change: (inout MemberCard) -> Void) {
        guard state.canEdit, let index = memberIndex(agent) else { return }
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
