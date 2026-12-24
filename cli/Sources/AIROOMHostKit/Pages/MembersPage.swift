import AIROOMCore
import AIROOMIdentity
import Foundation

/// Every member's card, ready to edit. The key names the member to show first and changes
/// nothing here: the client may pick another one at any time. `memberCard` is one card to look at.
@MainActor
final class MembersPage: HostPage {
    private let host: WorkstationHost
    private let texts: MemberTexts
    private let models: MemberModels
    /// Whose instruction and memory files an import reads. Nil: the owner's own.
    private let home: URL?

    init(host: WorkstationHost, home: URL? = nil) {
        self.host = host
        self.home = home
        texts = MemberTexts(host: host)
        models = MemberModels(host: host)
    }

    struct Option: Encodable, Equatable { let id: String, title: String }
    struct Template: Encodable, Equatable {
        let id: String, name: String, color: String, art: String?, face: PortraitFaceAnchor
        /// The program it starts on, and the one it is meant for when AI Room cannot run that yet.
        let program: String, planned: String?
    }
    struct Card: Encodable, Equatable {
        let look: MemberLook, isBuiltIn: Bool, isBusy: Bool, isEnabled: Bool, isHidden: Bool
        /// Why the saved program cannot run. Nil: it can.
        let notice: String?
        /// The one-line intro in quotation marks, for the tiles.
        let quote: String
        let name: TypedText, userTitle: TypedText, motto: TypedText, persona: TypedText
        /// Empty: the built-in color, which is in `look`.
        let color: String
        let planned: String?
        /// The program's own instruction file, by name, and the program in one word. Nil: nothing to import from.
        let personaFile: String?, importsFrom: String?
        let hasTemplatePersona: Bool
        let talkativeness: String
        let model: String, effort: String, models: [MemberModels.Choice], efforts: [String], isLoadingModels: Bool
        /// Where the avatar is cut when nothing was chosen, and whether the portrait was moved or scaled.
        let defaultFace: PortraitFaceAnchor, isFramed: Bool
        let period: String, status: String?
        let routine: [Routine], quirks: [String], relations: [Relation]
        let memoriesOn: Int, memoryCharacters: Int
    }
    struct Routine: Encodable, Equatable { let id: String, title: String, from: Int, to: Int, example: String, text: TypedText }
    struct Relation: Encodable, Equatable { let id: MemberID, name: String, text: TypedText }
    struct Memory: Encodable, Equatable { let id: UUID, member: MemberID, text: String, note: String, isOn: Bool }
    struct Profile: Encodable, Equatable { let look: MemberLook, persona: String }

    func add(to views: HostViews, _ commands: HostCommands) {
        views.add("members") { [self] _ in content() }
        views.add("memberCard") { [host] key in
            host.member(MemberID(rawValue: key)).map { ViewContent(values: ["card": Profile(look: MemberLook($0), persona: $0.persona)]) }
        }
        let gate = MemberGate(host: host)
        texts.add(to: commands)
        models.add(to: commands, gate)
        MemberCardCommands(host: host, gate: gate, home: home).add(to: commands)
        MemberLifeCommands(host: host, gate: gate, home: home).add(to: commands)
    }

    private func content() -> ViewContent {
        let words = HostWords(host), cards = host.archive.members
        let storage = switch host.storage { case .saved: "saved"; case .memoryOnly: "memoryOnly"; case .unavailable: "unavailable" }
        return ViewContent(values: [
            "canEdit": MemberGate(host: host).isOpen, "canStorePictures": host.storage.canPersist, "storage": storage,
            "ownerName": host.archive.settings.ownerName,
            "programs": Executor.allCases.map(\.rawValue),
            "talkativeness": Talkativeness.allCases.map { Option(id: $0.rawValue, title: words.talkativeness($0)) },
            "quirksMax": MemberLife.quirksMax, "memoryLimit": MemberLife.activeLimit, "personaLimit": MemberCard.personaLimit,
            "templates": MemberTemplate.all.map {
                Template(id: $0.id, name: $0.name, color: $0.color, art: $0.art, face: $0.face,
                         program: $0.suggestedExecutor.rawValue, planned: $0.plannedProgram)
            }
        ], lists: [
            "cards": cards.map { ViewContent.Entry($0.agent.rawValue, card($0, words)) },
            "memories": cards.flatMap { card in card.memories.map { entry($0, of: card, words, note: true) } },
            "proposals": cards.flatMap { card in card.memoryProposals.map { entry($0, of: card, words, note: false) } }
        ])
    }

    private func entry(_ memory: MemoryEntry, of card: MemberCard, _ words: HostWords, note: Bool) -> ViewContent.Entry {
        let from = [note ? words.memorySource(memory.source) : "", words.memoryOrigin(memory.origin)].filter { !$0.isEmpty }
        return ViewContent.Entry("\(card.agent.rawValue)/\(memory.id)", Memory(
            id: memory.id, member: card.agent, text: memory.text, note: from.joined(separator: " · "), isOn: !memory.off))
    }

    private func card(_ card: MemberCard, _ words: HostWords) -> Card {
        let runs = card.executor != .unavailable, offered = models.offered(to: card)
        func typed(_ field: MemberTexts.Field, _ text: String) -> TypedText { texts.typed(field, of: card.agent, text) }
        return Card(
            look: MemberLook(card), isBuiltIn: card.agent.isBuiltIn, isBusy: host.isBusy(card.agent), isEnabled: card.enabled, isHidden: card.cardHidden,
            notice: runs ? nil : card.unavailableNotice(in: words.language),
            quote: card.motto.isEmpty ? "" : words.quoted(motto: card.motto),
            name: typed(.name, card.name), userTitle: typed(.userTitle, card.userTitle),
            motto: typed(.motto, words.motto(card.motto)), persona: typed(.persona, card.persona),
            color: card.color, planned: card.look?.plannedProgram,
            personaFile: runs ? MemberFiles(home: home).personaName(card.executor) : nil, importsFrom: runs ? words.shortName(card.executor) : nil,
            hasTemplatePersona: card.look?.suggestedPersona != nil, talkativeness: card.talkativeness.rawValue,
            model: card.defaultModel, effort: card.defaultEffort, models: offered.models, efforts: offered.efforts,
            isLoadingModels: host.modelCatalogs.loading.contains(card.executor),
            defaultFace: card.portrait == nil ? card.look?.face ?? MemberTemplate.initialFace : MemberTemplate.initialFace,
            isFramed: card.portraitScale != nil || card.portraitOffset != nil,
            period: words.routine(RoutinePeriod.at(.now)).title, status: MemberLife.status(card),
            routine: RoutinePeriod.allCases.map { period in
                let label = words.routine(period)
                return Routine(id: period.rawValue, title: label.title, from: period.hours.from, to: period.hours.to, example: label.example,
                               text: typed(.routine(period), card.routine[period.rawValue] ?? ""))
            },
            quirks: card.quirks,
            relations: host.archive.members.filter { $0.agent != card.agent }.map { other in
                Relation(id: other.agent, name: other.name,
                         text: typed(.relation(other.agent), card.relations.first { $0.agent == other.agent }?.text ?? ""))
            },
            memoriesOn: card.memories.filter { !$0.off }.count, memoryCharacters: MemberLife.activeText(card.memories).count)
    }
}

/// The checks before a card changes. The core ignores what it cannot do; the client would take that for success.
@MainActor
struct MemberGate {
    let host: WorkstationHost

    var isOpen: Bool { host.isLoaded && host.storage.canEdit && host.unverifiedCopy == nil }

    @discardableResult
    func card(_ agent: MemberID) throws -> MemberCard {
        guard let card = host.member(agent) else { throw HostError("noSuchMember", agent.rawValue) }
        guard isOpen else { throw HostError("cannotEdit", HostWords(host).memberCardsAreLocked()) }
        return card
    }

    /// For what may not change while the member works.
    func idleCard(_ agent: MemberID) throws -> MemberCard {
        let card = try card(agent)
        guard !host.isBusy(agent) else { throw HostError("busy", HostWords(host).member(.busy(agent))) }
        return card
    }

    func update(_ agent: MemberID, _ change: (inout MemberCard) throws -> Void) throws {
        var card = try card(agent)
        try change(&card)
        host.updateMember(card)
        guard host.member(agent) == card.normalized() else { throw HostError("notChanged") }
    }
}

/// The models a member can be given.
@MainActor
final class MemberModels {
    struct Choice: Encodable, Equatable { let id: String, title: String, isDefault: Bool }
    typealias Offered = (models: [Choice], efforts: [String])
    private struct Pick: Decodable { let agent: MemberID, value: String }
    private struct Agent: Decodable { let agent: MemberID }

    private let host: WorkstationHost
    /// ZCode's list is searched for on the disk each time it is asked for, and a page asks at every change.
    private var remembered: [String: (at: ContinuousClock.Instant, offered: Offered)] = [:]

    init(host: WorkstationHost) { self.host = host }

    func offered(to card: MemberCard) -> Offered {
        guard card.executor == .zcode else { return ask(card) }
        if let known = remembered[card.defaultModel], known.at.duration(to: .now) < .seconds(10) { return known.offered }
        let offered = ask(card)
        remembered[card.defaultModel] = (.now, offered)
        return offered
    }

    private func ask(_ card: MemberCard) -> Offered {
        let (choices, efforts) = host.modelCatalogs.options(for: card.executor, model: card.defaultModel)
        return (choices.map { Choice(id: $0.id, title: $0.title, isDefault: $0.isDefault) }, efforts)
    }

    func add(to commands: HostCommands, _ gate: MemberGate) {
        commands.on("members.model") { [host] (with: Pick) in
            let choices = host.modelCatalogs.choices(for: try gate.card(with.agent).executor)
            guard with.value.isEmpty || choices.contains(where: { $0.id == with.value }) else { throw HostError("noSuchModel", with.value) }
            try gate.update(with.agent) { card in
                card.defaultModel = with.value
                // An effort the new model does not know would be refused by the program.
                let allowed = (with.value.isEmpty ? choices.first(where: \.isDefault) : choices.first { $0.id == with.value })?.efforts ?? []
                if !card.defaultEffort.isEmpty, !allowed.isEmpty, !allowed.contains(card.defaultEffort) { card.defaultEffort = "" }
            }
        }
        commands.on("members.effort") { [self] (with: Pick) in
            let efforts = ask(try gate.card(with.agent)).efforts
            guard with.value.isEmpty || efforts.contains(with.value) else { throw HostError("noSuchEffort", with.value) }
            try gate.update(with.agent) { $0.defaultEffort = with.value }
        }
        commands.on("members.refreshModels") { [self] (with: Agent) in
            guard let card = host.member(with.agent) else { throw HostError("noSuchMember", with.agent.rawValue) }
            guard card.executor != .unavailable else { throw HostError("cannotRun", card.unavailableNotice(in: HostWords(host).language)) }
            remembered = [:]
            host.modelCatalogs.refresh([card.executor], settings: host.archive.settings)
            // Two programs have a list that is not asked for, so nothing would tell the page to look again.
            host.modelCatalogs.onChange?()
        }
    }
}

// MARK: Words that stand in for the Mac's *Presentation files until those are shared

extension HostWords {
    private func pick(_ chinese: String, _ english: String) -> String { language == .english ? english : chinese }

    // MemberPresentation
    func talkativeness(_ value: Talkativeness) -> String { value.title }
    func memorySource(_ value: MemorySource) -> String { value.title }
    func routine(_ period: RoutinePeriod) -> (title: String, example: String) { (period.title, period.example) }
    func member(_ report: MemberReport) -> String {
        switch report {
        case .busy: pick("這位成員正在工作，請先停止。", "This member is working. Stop them first.")
        case .imported(let count, let disabled):
            disabled > 0 ? pick("匯入了 \(count) 條，其中 \(disabled) 條因為超過上限先關著。", "Imported \(count); \(disabled) went over the limit and are off.")
                : pick("匯入了 \(count) 條記憶。", "Imported \(count) memories.")
        case .failure(let error), .proposalFailed(let error): self.error(error)
        case .proposalBlocked: memberCardsAreLocked()
        case .nothingToPropose(let member): pick("\(member) 沒有提議。", "\(member) suggested nothing.")
        case .proposed(let member, let count): pick("\(member) 提議了 \(count) 條記憶。", "\(member) suggested \(count) memories.")
        }
    }
    func imageFailure(_ problem: AttachmentImportFailure) -> String {
        switch problem {
        case .unreadableOrTooLarge(let limit): pick("圖片讀不到，或超過 \(limit / 1_048_576) MB。", "The picture cannot be read or is larger than \(limit / 1_048_576) MB.")
        case .unsupportedImage: pick("圖片要是 PNG、JPG 或 WebP。", "The picture has to be PNG, JPG or WebP.")
        case .storage(let error): self.error(error)
        }
    }

    // NamePresentation
    func motto(_ saved: String) -> String { MemberTemplate.introduced(by: saved)?.motto(in: language) ?? saved }
    func quoted(motto saved: String) -> String { pick("「\(motto(saved))」", "“\(motto(saved))”") }
    func memoryOrigin(_ saved: String) -> String { saved }

    // Executor.shortName in StudioDesign.swift
    func shortName(_ executor: Executor) -> String {
        switch executor {
        case .claude: "Claude"
        case .deepseek: "DeepSeek"
        case .codex, .antigravity, .zcode: executor.rawValue
        case .unavailable: "—"
        }
    }

    // ExecutorPresentation
    func memoryImport(_ executor: Executor) -> String {
        pick("只讀取 \(executor.rawValue) 自己的記憶檔，不讀登入資料或對話紀錄。", "Only \(executor.rawValue)'s own memory files are read, never credentials or transcripts.")
    }

    // This page's own refusals.
    func memberCardsAreLocked() -> String { pick("資料現在不能修改，這次的變更沒有存。", "The data cannot be changed right now, so this was not saved.") }
}
