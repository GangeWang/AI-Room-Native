import AIROOMCore
import AIROOMIdentity
import Foundation

/// Model and effort of the open topic. An empty choice inherits the member card's default, then the program's.
@MainActor
final class DeskModels {
    private let door: DeskDoor
    private var host: WorkstationHost { door.host }
    /// ZCode's list is read from its files on every question, and a view is built many times a second.
    private var zcode: (model: String, at: ContinuousClock.Instant, options: Options)?

    init(door: DeskDoor) { self.door = door }

    private typealias Options = (choices: [ModelChoice], efforts: [String])
    struct Content: Encodable, Equatable {
        struct Choice: Encodable, Equatable { let id: String, title: String }
        let choices: [Choice], efforts: [String]
        /// The title of the program's own default, when it named one.
        let programDefault: String?
        /// The member card's defaults. Empty: it has none.
        let memberDefault: String, memberEffort: String
        let isLoading: Bool, canReload: Bool
    }
    private struct Model: Decodable { let agent: MemberID, model: String }
    private struct Effort: Decodable { let agent: MemberID, effort: String }

    func content(_ card: MemberCard, topic: Conversation?) -> Content {
        let executor = host.executor(of: card.agent), current = topic?.model ?? ""
        let (choices, efforts) = options(executor, model: current.isEmpty ? card.defaultModel : current)
        return Content(choices: choices.map { .init(id: $0.id, title: $0.title) }, efforts: efforts,
                       programDefault: choices.first(where: \.isDefault)?.title,
                       memberDefault: choices.first { $0.id == card.defaultModel }?.title ?? card.defaultModel,
                       memberEffort: current.isEmpty ? card.defaultEffort : "",
                       isLoading: host.modelCatalogs.loading.contains(executor), canReload: Self.canReload(executor))
    }

    private func options(_ executor: Executor, model: String) -> Options {
        guard executor == .zcode else { return host.modelCatalogs.options(for: executor, model: model) }
        if let zcode, zcode.model == model, zcode.at.duration(to: .now) < .seconds(10) { return zcode.options }
        let options = host.modelCatalogs.options(for: executor, model: model)
        zcode = (model, .now, options)
        return options
    }

    /// The loader asks only these programs; the lists of the others are fixed or read from files.
    private static func canReload(_ executor: Executor) -> Bool {
        switch executor {
        case .claude, .codex, .antigravity: true
        case .deepseek, .zcode, .unavailable: false
        }
    }

    func add(to commands: HostCommands) {
        commands.on("desk.setModel") { [self] (with: Model) in
            let topic = try door.openTopic(of: with.agent)
            try door.canEdit()
            let choices = host.modelCatalogs.choices(for: host.executor(of: with.agent))
            guard with.model.isEmpty || with.model == topic.model || choices.contains(where: { $0.id == with.model }) else { throw door.refusal(.noSuchModel) }
            host.desk.engine.setTopicModel(with.agent, model: with.model, choices: choices)
        }
        commands.on("desk.setEffort") { [self] (with: Effort) in
            let topic = try door.openTopic(of: with.agent), card = try door.member(with.agent)
            try door.canEdit()
            let offered = options(host.executor(of: with.agent), model: topic.model.isEmpty ? card.defaultModel : topic.model).efforts
            guard with.effort.isEmpty || offered.contains(with.effort) else { throw door.refusal(.noSuchEffort) }
            host.desk.engine.setTopicEffort(with.agent, effort: with.effort)
        }
        commands.on("desk.reloadModels") { [self] (with: DeskDoor.Agent) in
            try door.member(with.agent)
            let executor = host.executor(of: with.agent)
            guard Self.canReload(executor) else { throw door.refusal(.fixedModels) }
            host.modelCatalogs.refresh([executor], settings: host.archive.settings)
        }
    }
}
