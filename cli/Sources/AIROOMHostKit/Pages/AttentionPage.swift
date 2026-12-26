import AIROOMCore
import AIROOMIdentity
import AIROOMWording
import Foundation

/// What waits for the owner. Opening an item never answers or accepts anything.
struct AttentionPage: HostPage {
    let host: WorkstationHost

    struct Item: Encodable, Equatable {
        let id: String, kind: String, title: String, detail: String
        /// Where it leads: room, roundtable, project, settings, member or memberCard, and which one.
        let target: String, targetID: String
    }
    private struct Which: Decodable { let id: String }

    static func current(_ host: WorkstationHost) -> Workstation.Attention {
        Workstation.Attention(state: host.archive, cli: host.cliAccounts.statuses, ruling: host.projectFlow.leadRulings,
                              projectRunning: host.activity.flowRunning)
    }

    func add(to views: HostViews, _ commands: HostCommands) {
        views.add("attention") { _ in
            let attention = Self.current(host)
            return ViewContent(values: ["ignored": attention.ignoredCount, "canIgnore": host.storage != .unavailable],
                               lists: ["items": attention.visible.map { ViewContent.Entry($0.id, Item($0, HostWords(host))) }])
        }
        commands.on("attention.ignore") { (with: Which) in
            guard let item = Self.current(host).visible.first(where: { $0.id == with.id }) else { throw HostError("noSuchItem") }
            Workstation.Attention.ignore(item, in: host.state, cli: host.cliAccounts.statuses, ruling: host.projectFlow.leadRulings)
        }
        commands.on("attention.showIgnored") { (_: Nothing) in Workstation.Attention.showIgnored(in: host.state)
        }
    }
}

extension AttentionPage.Item {
    init(_ item: AttentionItem, _ words: HostWords) {
        let said = AttentionPresentation(language: words.language).text(item.reason)
        let (target, id): (String, String) = switch item.target {
        case .room(let id): ("room", id.uuidString)
        case .roundtable(let id): ("roundtable", id.uuidString)
        case .project(let id): ("project", id.uuidString)
        case .settings: ("settings", "")
        case .member(let id): ("member", id.rawValue)
        case .memberCard(let id): ("memberCard", id.rawValue)
        }
        self.init(id: item.id, kind: item.kind.rawValue, title: said.title, detail: said.detail.trimmingCharacters(in: .whitespacesAndNewlines),
                  target: target, targetID: id)
    }
}
