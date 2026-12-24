import AIROOMCore
import AIROOMIdentity
import Foundation

/// The subscription limits each program's account reports, and the app's own
/// count of requests. A missing or old sample is never shown as zero.
@MainActor
final class QuotasPage: HostPage {
    private let host: WorkstationHost

    init(host: WorkstationHost) { self.host = host }

    struct Window: Encodable, Equatable {
        let id: String, label: String
        let remaining: Double, used: Double
        /// Seconds since 1970; nil when the vendor gave no time.
        let resetsAt: Double?
    }
    struct Program: Encodable, Equatable {
        let id: String, members: [String], source: String
        let today: String, recent: String
        let canRefresh: Bool, isRefreshing: Bool
        /// never, stale, noData or ready.
        let state: String
        let checkedAt: Double?
        let windows: [Window]
    }
    private struct Which: Decodable { let program: String }

    func add(to views: HostViews, _ commands: HostCommands) {
        views.add("quotas") { [host] _ in
            let programs = Executor.allCases.map { Self.program($0, of: host) }
            return ViewContent(values: ["canRefreshAll": programs.contains { $0.canRefresh }],
                               lists: ["programs": programs.map { ViewContent.Entry($0.id, $0) }])
        }
        commands.on("quotas.refresh") { [host] (with: Which) in
            guard let program = Executor(rawValue: with.program), program != .unavailable else { throw HostError("noSuchProgram") }
            let words = HostWords(host)
            guard AccountQuotaReader.reports(program) else { throw HostError("noQuotaReport", words.quotaSource(program)) }
            guard !host.quotas.refreshing.contains(program) else { throw HostError("busy", words.stillChecking(program)) }
            host.quotas.refresh(for: program)
        }
        commands.on("quotas.refreshAll") { [host] (_: Nothing) in
            let idle = Executor.allCases.filter { AccountQuotaReader.reports($0) && !host.quotas.refreshing.contains($0) }
            guard !idle.isEmpty else { throw HostError("busy", HostWords(host).allStillChecking()) }
            for program in idle { host.quotas.refresh(for: program) }
        }
        // A sample grows old without anything changing; the page asks to look again.
        commands.on("quotas.recheck") { (_: Nothing) in views.changed() }
    }

    private static func program(_ program: Executor, of host: WorkstationHost) -> Program {
        let words = HostWords(host), language = host.archive.settings.language
        let sample = host.quotas.samples[program]
        let isRefreshing = host.quotas.refreshing.contains(program)
        let state = sample.map { !$0.isFresh() ? "stale" : $0.status == .ready ? "ready" : "noData" } ?? "never"
        let windows = state == "ready" ? sample?.windows ?? [] : []
        return Program(
            id: program.rawValue,
            members: host.archive.members.filter { $0.executor == program }.map(\.name),
            source: words.quotaSource(program),
            today: Workstation.usage(program, day: LocalAutomation.dayKey(.now), in: host.archive).label(language),
            recent: Workstation.usage(program, day: nil, in: host.archive).label(language),
            canRefresh: AccountQuotaReader.reports(program) && !isRefreshing, isRefreshing: isRefreshing,
            state: state, checkedAt: sample?.checkedAt.timeIntervalSince1970,
            windows: windows.map {
                Window(id: $0.id, label: words.quotaWindow($0), remaining: $0.remainingPercent, used: $0.usedPercent,
                       resetsAt: $0.resetsAt?.timeIntervalSince1970)
            })
    }
}

extension HostWords {
    /// Where a program's numbers come from, or why there are none.
    func quotaSource(_ program: Executor) -> String {
        let english = language == .english
        return switch program {
        case .claude, .unavailable: "Claude Code · /usage"
        case .codex: "Codex App Server · account/rateLimits/read"
        case .deepseek: english ? "DeepSeek's API is pay-as-you-go: no 5-hour or weekly windows" : "DeepSeek API 按用量計費，沒有 5 小時或每週額度"
        case .antigravity: english ? "agy has no quota report; check the Antigravity app" : "agy 不提供額度查詢；請到 Antigravity App 查看"
        case .zcode: english ? "Check ZCode's quota in the ZCode app" : "ZCode 的額度請到 ZCode 桌面版查看"
        }
    }

    func quotaWindow(_ window: QuotaWindow) -> String { window.label }

    func allStillChecking() -> String { language == .english ? "Every program is already being checked." : "能查的程式都正在查詢中。" }
}
