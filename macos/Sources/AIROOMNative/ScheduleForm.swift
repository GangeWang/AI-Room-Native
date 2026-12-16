import Foundation
import AIROOMCore

/// The form lives with the page. An unsuccessful submission must keep the entire edit.
struct ScheduleForm: Equatable {
    var title = ""
    var text = ""
    var kind: ScheduleKind = .daily
    var hour = 12
    var minute = 0
    var onceAt = Date.now.addingTimeInterval(3_600)
    var interval = 60
    var action: ScheduleAction = .reminder
    var target: MemberID?
    private(set) var editing: UUID?

    mutating func edit(_ item: ScheduledActivity) {
        editing = item.id
        title = item.name
        text = item.text
        kind = item.kind
        hour = item.hour
        minute = item.minute
        onceAt = item.onceAt ?? Date.now.addingTimeInterval(3_600)
        interval = item.intervalMinutes
        action = item.action
        target = item.target
    }

    mutating func reset() {
        editing = nil
        title = ""
        text = ""
        kind = .daily
        onceAt = Date.now.addingTimeInterval(3_600)
    }

    @MainActor
    mutating func save(in store: AutomationStore) {
        guard store.saveSchedule(id: editing, name: title, text: text, kind: kind, hour: hour, minute: minute,
                                 onceAt: onceAt, intervalMinutes: interval, action: action, target: target) else { return }
        reset()
    }

    @MainActor
    mutating func delete(_ id: UUID, from store: AutomationStore) {
        guard store.deleteSchedule(id: id), editing == id else { return }
        reset()
    }
}
