import AIROOMCore
import AIROOMIdentity
import AIROOMWording
import Foundation

/// The roundtable: the topics on one side, the chosen topic's stage on the other.
/// What a topic shows is in RoundtableRows, what can be done with it in RoundtableCommands.
@MainActor
final class RoundtablePage: HostPage {
    private let host: WorkstationHost
    private let reports: HostReports
    /// Which topic is on screen. The host keeps it so that a new topic is shown as soon as it opens.
    private var selected: UUID?

    init(host: WorkstationHost, reports: HostReports) {
        self.host = host
        self.reports = reports
    }

    func add(to views: HostViews, _ commands: HostCommands) {
        views.add("roundtable") { [self] key in content(key) }
        RoundtableCommands(host: host, reports: reports, select: { [self] id in
            selected = id
            views.changed()
        }).add(to: commands)
    }

    private func content(_ key: String) -> ViewContent {
        let rows = RoundtableRows(host: host)
        let topics = host.archive.roundtableTopics
        // The key may be "new" (the form) or end in "#compare"; the client reads those.
        let named = UUID(uuidString: String(key.prefix(36)))
        let topic = topics.first { $0.id == (selected ?? named) } ?? topics.first
        return ViewContent(
            values: ["topic": topic.map(rows.detail), "form": rows.form(), "isRunning": host.roundtable.isRunning],
            lists: [
                "topics": ViewContent.list(topics.map(rows.row)),
                "legacy": ViewContent.list(host.archive.roundtables.prefix(20).map(rows.old)),
                "versions": (topic.map(rows.versions) ?? []).map { ViewContent.Entry($0.agent.rawValue, $0) },
                "reviews": (topic.map(rows.reviews) ?? []).map { ViewContent.Entry($0.agent.rawValue, $0) },
                "entries": ViewContent.list(topic.map(rows.entries) ?? []),
                "members": rows.candidates().map { ViewContent.Entry($0.id.rawValue, $0) },
                "projects": ViewContent.list(rows.handoffProjects())
            ])
    }
}
