import AIROOMCore
import AIROOMIdentity
import Foundation

/// The first page: who is in the studio, whether their programs are ready, and
/// how far the projects are. The greeting and the picture are the interface's.
@MainActor
final class HomePage: HostPage {
    private let host: WorkstationHost
    /// Where a sign-in command is written for the owner to run.
    private let loginFolder: URL

    struct Card: Encodable, Equatable {
        let look: MemberLook, isBusy: Bool, isEnabled: Bool
        let motto: String?
    }
    struct Check: Encodable, Equatable {
        let look: MemberLook, isBusy: Bool, program: String
        /// ready, unreadable, signIn, unsupported, missing, checking or unconfirmed.
        let state: String
    }
    struct Project: Encodable, Equatable {
        let id: UUID, title: String, folder: String, status: String
        /// moss, violet, orange, warning or danger.
        let tone: String
        /// Older records have no page of their own to open.
        let canOpen: Bool
    }
    private struct Which: Decodable { let program: String }

    /// The page shows the newest four, whatever their total.
    private static let shownProjects = 4

    init(host: WorkstationHost) {
        self.host = host
        loginFolder = LoginScript.defaultFolder
    }

    init(host: WorkstationHost, loginFolder: URL) {
        self.host = host
        self.loginFolder = loginFolder
    }

    func add(to views: HostViews, _ commands: HostCommands) {
        views.add("home") { [host] _ in Self.content(host) }
        // The path of a command file; the interface opens it in a window the owner can see.
        commands.onAsk("home.signIn") { [self] (with: Which) in try signIn(with.program) }
        commands.on("home.check") { [host] (with: Which) in
            let program = try Self.program(with.program, of: host)
            guard host.cliAccounts.statuses[program] != .checking else { throw HostError("busy", HostWords(host).stillChecking(program)) }
            host.cliAccounts.check(program, settings: host.archive.settings)
        }
    }

    /// Only a program some member runs on.
    private static func program(_ name: String, of host: WorkstationHost) throws -> Executor {
        guard let program = Executor(rawValue: name), program != .unavailable,
              host.archive.members.contains(where: { $0.executor == program }) else { throw HostError("noSuchProgram") }
        return program
    }

    private func signIn(_ name: String) throws -> String {
        let program = try Self.program(name, of: host)
        let words = HostWords(host)
        if program.signsInInDesktopApp { throw HostError("desktopSignIn", words.signInElsewhere(program)) }
        do {
            let settings = host.archive.settings
            let binary = try CommandPlan.resolveExecutable(agent: program, settings: settings)
            let script = try LoginScript.write(agent: program, executable: binary, in: loginFolder, language: settings.language)
            return script.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } ?? script.path }
        } catch { throw HostError("signIn", words.error(error)) }
    }

    private static func content(_ host: WorkstationHost) -> ViewContent {
        let words = HostWords(host)
        let members = host.archive.members
        let shown = members.filter { !$0.cardHidden }
        let flows = host.archive.projectFlows, older = host.archive.projects
        let listedFlows = flows.prefix(shownProjects)
        let projects = listedFlows.map { flow in
            Project(id: flow.id, title: flow.title, folder: flow.folder, status: words.projectStep(flow),
                    tone: flow.step == .completed ? "moss" : "orange", canOpen: true)
        } + older.prefix(shownProjects - listedFlows.count).map { record in
            Project(id: record.id, title: record.title, folder: record.originalFolder, status: words.projectPhase(record.phase),
                    tone: tone(record.phase), canOpen: false)
        }
        return ViewContent(values: [
            "ownerName": host.archive.settings.userName.trimmingCharacters(in: .whitespacesAndNewlines),
            "memberCount": shown.count, "workingCount": host.busyAgents.count,
            "attentionCount": AttentionPage.current(host).visible.count, "projectCount": flows.count + older.count
        ], lists: [
            "cards": shown.map { card in
                ViewContent.Entry(card.agent.rawValue, Card(look: MemberLook(card), isBusy: host.busyAgents.contains(card.agent),
                                                             isEnabled: card.enabled,
                                                             motto: card.motto.isEmpty ? nil : words.motto(card.motto)))
            },
            "checks": members.map { card in
                ViewContent.Entry(card.agent.rawValue, Check(look: MemberLook(card), isBusy: host.busyAgents.contains(card.agent),
                                                              program: card.executor.rawValue,
                                                              state: state(host.cliAccounts.statuses[card.executor])))
            },
            "projects": projects.map { ViewContent.Entry($0.id.uuidString, $0) }
        ])
    }

    private static func state(_ status: OfficialCLIStatus?) -> String {
        switch status {
        case .authenticated: "ready"
        case .unreadableSignIn: "unreadable"
        case .notLoggedIn: "signIn"
        case .unsupportedPlatform: "unsupported"
        case .missingExecutable: "missing"
        case .checking, nil: "checking"
        case .notConfirmed, .timedOut: "unconfirmed"
        }
    }

    private static func tone(_ phase: ProjectPhase) -> String {
        switch phase {
        case .draft: "warning"
        case .executing: "violet"
        case .reviewing: "orange"
        case .accepted: "moss"
        case .rejected, .failed: "danger"
        }
    }
}

extension HostWords {
    private func pick(_ chinese: String, _ english: String) -> String { language == .english ? english : chinese }

    func motto(_ saved: String) -> String { pick("「\(saved)」", "“\(saved)”") }

    func projectStep(_ flow: ProjectFlow) -> String {
        if flow.step == .executing && flow.paused { return pick("已暫停", "Paused") }
        return pick(flow.step.title, flow.step.rawValue.capitalized)
    }

    func projectPhase(_ phase: ProjectPhase) -> String {
        switch phase {
        case .draft: pick("草稿", "Draft")
        case .executing: pick("執行中", "Running")
        case .reviewing: pick("待驗收", "Awaiting review")
        case .accepted: pick("已套用", "Applied")
        case .rejected: pick("已駁回", "Rejected")
        case .failed: pick("失敗", "Failed")
        }
    }

    func signInElsewhere(_ program: Executor) -> String {
        pick("\(program.rawValue) 要在它自己的桌面版裡登入。", "Sign in to \(program.rawValue) in its own desktop app.")
    }

    func stillChecking(_ program: Executor) -> String {
        pick("\(program.rawValue) 正在檢查中。", "\(program.rawValue) is already being checked.")
    }
}
