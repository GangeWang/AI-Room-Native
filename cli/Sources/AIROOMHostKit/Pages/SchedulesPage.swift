import AIROOMCore
import AIROOMIdentity
import Foundation

/// Reminders and timed messages, what became of them, and the members' own lines in the lounge.
@MainActor
final class SchedulesPage: HostPage {
    private let host: WorkstationHost
    private let door: LoungeDoor

    init(host: WorkstationHost, reports: HostReports) {
        self.host = host
        door = LoungeDoor(host: host, reports: reports)
    }

    struct Item: Encodable, Equatable, Identifiable {
        let id: UUID, name: String, text: String, action: ScheduleAction, kind: ScheduleKind
        let hour: Int, minute: Int, onceAt: Date?, intervalMinutes: Int, target: MemberID?, isEnabled: Bool, nextAt: Date?
    }
    struct Run: Encodable, Equatable, Identifiable { let id: UUID, name: String, at: Date, outcome: ScheduleRun.Outcome, reason: String }
    struct IdleChat: Encodable, Equatable { let isOn: Bool, intervalMinutes: Int, dailyLimit: Int }
    struct Interval: Encodable, Equatable { let least: Int, most: Int }
    struct Member: Encodable, Equatable { let id: MemberID, name: String }

    private struct Form: Decodable {
        let id: UUID?, name: String, text: String, action: ScheduleAction, kind: ScheduleKind
        let hour: Int, minute: Int, onceAt: Date?, intervalMinutes: Int, target: MemberID?
    }
    private struct Which: Decodable { let id: UUID }
    private struct Switch: Decodable { let id: UUID, isOn: Bool }
    private struct IsOn: Decodable { let isOn: Bool }
    private struct Chat: Decodable { let isOn: Bool, intervalMinutes: Int, dailyLimit: Int }

    func add(to views: HostViews, _ commands: HostCommands) {
        views.add("schedules") { [self] _ in content() }
        commands.on("schedules.save") { [self] (with: Form) in
            var isSaved = false
            try door.carryOut {
                isSaved = host.automation.saveSchedule(id: with.id, name: with.name, text: with.text, kind: with.kind, hour: with.hour, minute: with.minute,
                                                       onceAt: with.onceAt, intervalMinutes: with.intervalMinutes, action: with.action, target: with.target)
            }
            guard isSaved else { throw door.refusal(.closed) }
        }
        commands.on("schedules.delete") { [self] (with: Which) in
            try item(with.id)
            var isGone = false
            try door.carryOut { isGone = host.automation.deleteSchedule(id: with.id) }
            guard isGone else { throw door.refusal(.closed) }
        }
        commands.on("schedules.setOn") { [self] (with: Switch) in
            try item(with.id)
            host.automation.setSchedule(id: with.id, enabled: with.isOn)
        }
        commands.on("schedules.pauseAll") { [self] (with: IsOn) in
            try door.canEdit()
            host.automation.setSchedulesPaused(with.isOn)
        }
        commands.on("schedules.setDailyOpening") { [self] (with: IsOn) in
            try door.canEdit()
            host.automation.configureDailyOpening(enabled: with.isOn)
        }
        commands.on("schedules.setIdleChat") { [self] (with: Chat) in
            try door.canEdit()
            // The core leaves these settings alone while a show is on.
            guard !host.activity.liveActive else { throw door.refusal(.live) }
            host.automation.configureIdleChat(enabled: with.isOn, intervalMinutes: with.intervalMinutes, dailyLimit: with.dailyLimit)
        }
    }

    private func item(_ id: UUID) throws {
        try door.canEdit()
        guard host.archive.schedules.contains(where: { $0.id == id }) else {
            throw HostError("noSuchSchedule", door.words.roomNotice(.rejected(.missingSchedule)).text)
        }
    }

    private func content() -> ViewContent {
        let words = door.words, archive = host.archive, now = host.now()
        let storage = switch host.storage { case .saved: "saved"; case .memoryOnly: "memoryOnly"; case .unavailable: "unavailable" }
        return ViewContent(values: [
            "storage": storage, "isPaused": archive.schedulesPaused, "isLive": host.activity.liveActive,
            "dailyOpening": archive.dailyOpening.enabled,
            "idleChat": IdleChat(isOn: archive.autoChat.enabled, intervalMinutes: archive.autoChat.intervalMinutes, dailyLimit: archive.autoChat.dailyLimit),
            "interval": Interval(least: ScheduledActivity.intervalRange.lowerBound, most: ScheduledActivity.intervalRange.upperBound)
        ], lists: [
            "schedules": ViewContent.list(archive.schedules.map {
                Item(id: $0.id, name: $0.name, text: $0.text, action: $0.action, kind: $0.kind, hour: $0.hour, minute: $0.minute, onceAt: $0.onceAt,
                     intervalMinutes: $0.intervalMinutes, target: $0.target, isEnabled: $0.enabled, nextAt: LocalAutomation.next($0, now: now))
            }),
            "runs": ViewContent.list(archive.scheduleRuns.reversed().prefix(20).map {
                Run(id: $0.id, name: $0.name, at: $0.at, outcome: $0.outcome, reason: words.scheduleOutcome($0.reason))
            }),
            "members": archive.members.filter(\.enabled).map { ViewContent.Entry($0.agent.rawValue, Member(id: $0.agent, name: $0.name)) }
        ])
    }
}
