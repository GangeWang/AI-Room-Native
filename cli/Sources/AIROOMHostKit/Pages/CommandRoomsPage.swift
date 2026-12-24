import AIROOMCore
import AIROOMIdentity
import Foundation

/// Not built yet.
@MainActor
final class CommandRoomsPage: HostPage {
    private let host: WorkstationHost

    init(host: WorkstationHost) { self.host = host }

    func add(to views: HostViews, _ commands: HostCommands) {
        views.add("command-rooms") { _ in ViewContent() }
    }
}
