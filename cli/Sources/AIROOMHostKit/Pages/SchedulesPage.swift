import AIROOMCore
import AIROOMIdentity
import Foundation

/// Not built yet.
@MainActor
final class SchedulesPage: HostPage {
    private let host: WorkstationHost

    init(host: WorkstationHost) { self.host = host }

    func add(to views: HostViews, _ commands: HostCommands) {
        views.add("schedules") { _ in ViewContent() }
    }
}
