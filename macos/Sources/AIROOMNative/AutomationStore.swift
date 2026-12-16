import Combine
import Foundation
import AIROOMCore

@MainActor
final class AutomationStore: ObservableObject {
    private let archiveStore: ArchiveStore
    private let engine: AutomationEngine
    private var sharedChanges: AnyCancellable?

    init(archiveStore: ArchiveStore, activity: AgentActivity, engine: AutomationEngine) {
        self.archiveStore = archiveStore
        self.engine = engine
        sharedChanges = Publishers.Merge(archiveStore.objectWillChange, activity.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private var archive: SavedState { archiveStore.archive }
    var storage: StorageStatus { archiveStore.storage }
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
    @discardableResult
    func saveSchedule(id: UUID? = nil, name: String, text: String, kind: ScheduleKind = .daily, hour: Int, minute: Int,
                      onceAt: Date? = nil, intervalMinutes: Int = 60, action: ScheduleAction, target: MemberID?) -> Bool {
        engine.saveSchedule(id: id, name: name, text: text, kind: kind, hour: hour, minute: minute,
                            onceAt: onceAt, intervalMinutes: intervalMinutes, action: action, target: target)
    }

    func setSchedulesPaused(_ paused: Bool) { engine.setSchedulesPaused(paused) }
    func setSchedule(id: UUID, enabled: Bool) { engine.setSchedule(id: id, enabled: enabled) }
    @discardableResult
    func deleteSchedule(id: UUID) -> Bool { engine.deleteSchedule(id: id) }
    func configureIdleChat(enabled: Bool, intervalMinutes: Int, dailyLimit: Int) {
        engine.configureIdleChat(enabled: enabled, intervalMinutes: intervalMinutes, dailyLimit: dailyLimit)
    }
    func tick(now: Date = .now, beforeSchedules: @MainActor (Date) -> Void = { _ in }) {
        engine.tick(now: now, beforeSchedules: beforeSchedules)
    }
}
