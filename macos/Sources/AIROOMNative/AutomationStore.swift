import Combine
import Foundation
import AIROOMCore

@MainActor
final class AutomationStore: ObservableObject {
    private let archiveStore: ArchiveStore
    private let engine: AutomationEngine
    private var sharedChanges: AnyCancellable?

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus, quotas: AccountQuotaStore,
         lounge: LoungeStore, live: LiveStore, notify: @escaping @MainActor (String, String) -> Void = { _, _ in }) {
        self.archiveStore = archiveStore
        engine = AutomationEngine(state: archiveStore, services: AutomationServices(
            activeRoomID: { [unowned lounge] in lounge.activeRoom?.id },
            roomRunning: { [unowned activity] in activity.roomRunning },
            liveActive: { [unowned activity] in activity.liveActive },
            post: { [unowned lounge] roomID, text, target, name in
                lounge.dispatchRoomMessage(roomID: roomID, question: text, target: target, displayName: name)
            },
            enqueueLive: { [unowned live] in live.enqueueScheduledMessage(roomID: $0, text: $1) },
            memberChat: { [unowned lounge] in await lounge.runMemberChat(roomID: $0) },
            quotaExhausted: { [unowned quotas] agent, now in
                guard let quota = quotas.quota(of: agent), quota.status == .ready, quota.isFresh(at: now) else { return false }
                return quota.windows.contains(where: \.exhausted)
            },
            report: { [unowned status] in status.message = $0 },
            notify: notify))
        sharedChanges = Publishers.Merge(archiveStore.objectWillChange, activity.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private var archive: SavedState { archiveStore.archive }
    var schedules: [ScheduledActivity] { archive.schedules }
    var schedulesPaused: Bool { archive.schedulesPaused }
    var scheduleRuns: [ScheduleRun] { archive.scheduleRuns }
    var dailyOpeningEnabled: Bool { archive.dailyOpening.enabled }
    var autoChat: AutoChatSettings { archive.autoChat }
    var language: InterfaceLanguage { archive.settings.language }
    var enabledMemberIDs: [MemberID] { archiveStore.enabledMemberIDs }

    func configureDailyOpening(enabled: Bool) { engine.configureDailyOpening(enabled: enabled) }
    func start(beforeSchedules: @escaping @MainActor (Date) -> Void) { engine.start(beforeSchedules: beforeSchedules) }

    /// Adds a schedule, or replaces the one with `id`. Daily fires at hour:minute, once at `onceAt`,
    /// interval every `intervalMinutes` starting that long from now.
    func saveSchedule(id: UUID? = nil, name: String, text: String, kind: ScheduleKind = .daily, hour: Int, minute: Int,
                      onceAt: Date? = nil, intervalMinutes: Int = 60, action: ScheduleAction, target: MemberID?) {
        engine.saveSchedule(id: id, name: name, text: text, kind: kind, hour: hour, minute: minute,
                            onceAt: onceAt, intervalMinutes: intervalMinutes, action: action, target: target)
    }

    func setSchedulesPaused(_ paused: Bool) { engine.setSchedulesPaused(paused) }
    func setSchedule(id: UUID, enabled: Bool) { engine.setSchedule(id: id, enabled: enabled) }
    func deleteSchedule(id: UUID) { engine.deleteSchedule(id: id) }
    func configureIdleChat(enabled: Bool, intervalMinutes: Int, dailyLimit: Int) {
        engine.configureIdleChat(enabled: enabled, intervalMinutes: intervalMinutes, dailyLimit: dailyLimit)
    }
    func tick(now: Date = .now, beforeSchedules: @MainActor (Date) -> Void = { _ in }) {
        engine.tick(now: now, beforeSchedules: beforeSchedules)
    }
}
