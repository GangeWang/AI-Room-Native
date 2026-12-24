import AIROOMCore
import AIROOMIdentity
import Foundation

/// Not built yet.
@MainActor
final class LivePage: HostPage {
    private let host: WorkstationHost

    init(host: WorkstationHost) { self.host = host }

    func add(to views: HostViews, _ commands: HostCommands) {
        views.add("live") { _ in ViewContent() }
    }
}
