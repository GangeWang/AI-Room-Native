import AIROOMCore
import AIROOMIdentity
import AIROOMWording
import Foundation

/// A member's memories, what they suggested, and their habits.
@MainActor
struct MemberLifeCommands {
    let host: WorkstationHost
    let gate: MemberGate
    let home: URL?
    let reports: HostReports

    private struct Agent: Decodable { let agent: MemberID }
    private struct NewText: Decodable { let agent: MemberID, text: String }
    private struct MemoryText: Decodable { let agent: MemberID, id: UUID, text: String }
    private struct MemorySwitch: Decodable { let agent: MemberID, id: UUID, on: Bool }
    private struct MemoryID: Decodable { let agent: MemberID, id: UUID }
    private struct SourceID: Decodable { let agent: MemberID, source: String }
    private struct Import: Decodable { let agent: MemberID, items: [Item] }
    private struct Item: Decodable { let text: String, origin: String }

    struct Sources: Encodable, Equatable {
        struct Source: Encodable, Equatable { let id: String, label: String, count: Int }
        let note: String, sources: [Source]
    }
    /// `origin` is what is saved; `label` is the same in the owner's language.
    struct Candidate: Encodable, Equatable { let text: String, origin: String, label: String }

    private var words: HostWords { HostWords(host) }

    func add(to commands: HostCommands) {
        addMemories(to: commands)
        addImport(to: commands)
        addHabits(to: commands)
    }

    private func addMemories(to commands: HostCommands) {
        commands.on("members.addMemory") { (with: NewText) in
            try check(with.agent, adding: with.text) { $0.append(MemoryEntry(text: with.text)) }
            guard host.memberLife.addMemory(with.agent, text: with.text) else { throw HostError("notChanged") }
        }
        commands.on("members.editMemory") { (with: MemoryText) in
            // The core takes an empty text for "remove it", which has a command of its own.
            try check(with.agent, adding: with.text) { $0[try Self.place(of: with.id, in: $0)].text = with.text }
            guard host.memberLife.updateMemory(with.agent, id: with.id, text: with.text) else { throw HostError("notChanged") }
        }
        commands.on("members.switchMemory") { (with: MemorySwitch) in
            try change(with.agent) { $0[try Self.place(of: with.id, in: $0)].off = !with.on }
        }
        commands.on("members.removeMemory") { (with: MemoryID) in
            try change(with.agent) { $0.remove(at: try Self.place(of: with.id, in: $0)) }
        }
        commands.on("members.keepProposal") { (with: MemoryID) in try answer(with, keep: true) }
        commands.on("members.dropProposal") { (with: MemoryID) in try answer(with, keep: false) }
    }

    private func answer(_ with: MemoryID, keep: Bool) throws {
        guard let proposal = try gate.card(with.agent).memoryProposals.first(where: { $0.id == with.id }) else { throw HostError("noSuchMemory") }
        if keep { try check(with.agent) { $0.append(proposal) } }
        host.memberLife.resolveProposal(with.agent, id: with.id, keep: keep)
    }

    private static func place(of id: UUID, in memories: [MemoryEntry]) throws -> Int {
        guard let index = memories.firstIndex(where: { $0.id == id }) else { throw HostError("noSuchMemory") }
        return index
    }

    private func change(_ agent: MemberID, _ body: (inout [MemoryEntry]) throws -> Void) throws {
        let memories = try check(agent, body)
        guard host.memberLife.editMemories(agent, { $0 = memories }) else { throw HostError("notChanged") }
    }

    /// What the change leads to. The core reports a broken limit to nobody here, so its own check is asked before.
    @discardableResult
    private func check(_ agent: MemberID, adding text: String? = nil, _ change: (inout [MemoryEntry]) throws -> Void) throws -> [MemoryEntry] {
        var memories = try gate.card(agent).memories
        if let text, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw HostError("emptyMemory", words.emptyMemory()) }
        try change(&memories)
        do { try MemberLife.validate(memories) } catch { throw HostError("memoryLimit", words.error(error)) }
        return memories
    }

    private func addImport(to commands: HostCommands) {
        let files = MemberFiles(home: home)
        commands.onAsk("members.memorySources") { (with: Agent) in
            let program = try gate.card(with.agent).executor
            return Sources(note: ExecutorPresentation(language: words.language).memoryImport(program), sources: files.memorySources(program).map {
                Sources.Source(id: $0.id, label: NamePresentation(language: words.language).memoryOrigin($0.label), count: $0.count)
            })
        }
        commands.onAsk("members.memoriesIn") { (with: SourceID) in
            let program = try gate.card(with.agent).executor
            do {
                return try files.memories(program, in: with.source).map { Candidate(text: $0.text, origin: $0.origin, label: NamePresentation(language: words.language).memoryOrigin($0.origin)) }
            } catch { throw HostError("noMemories", words.error(error)) }
        }
        commands.onAsk("members.importMemories") { (with: Import) in
            var memories = try gate.card(with.agent).memories
            let picked = with.items.map { MemoryCandidate(text: $0.text, origin: $0.origin) }
            let disabled: Int
            do { disabled = try MemberLife.add(picked, source: .imported, to: &memories) } catch { throw HostError("memoryLimit", words.error(error)) }
            // The answer below says it; the core's own report must not say it a second time.
            _ = reports.during({ host.memberLife.importMemories(with.agent, picked) }) { if case .member(let report) = $0 { report } else { nil } }
            return words.member(.imported(count: picked.count, disabled: disabled)).text
        }
    }

    private func addHabits(to commands: HostCommands) {
        commands.on("members.addQuirk") { (with: NewText) in
            let before = try gate.card(with.agent).quirks
            guard before.count < MemberLife.quirksMax else { throw HostError("tooManyQuirks", words.tooManyQuirks()) }
            host.memberLife.updateLife(with.agent) { $0.quirks.append(with.text) }
            guard host.member(with.agent)?.quirks != before else { throw HostError("sameQuirk", words.quirkNotAdded()) }
        }
        commands.on("members.removeQuirk") { (with: NewText) in
            guard try gate.card(with.agent).quirks.contains(with.text) else { throw HostError("noSuchQuirk") }
            host.memberLife.updateLife(with.agent) { $0.quirks.removeAll { $0 == with.text } }
        }
    }
}

extension HostWords {
    func emptyMemory() -> String { pick("請先寫內容。", "Write something first.") }
    func tooManyQuirks() -> String {
        language == .english ? "Up to \(MemberLife.quirksMax) habits. Remove one first." : "小習慣最多 \(MemberLife.quirksMax) 個，請先刪掉一個。"
    }
    func quirkNotAdded() -> String { language == .english ? "This habit is empty or already there." : "這個小習慣是空的，或已經有了。" }
}
