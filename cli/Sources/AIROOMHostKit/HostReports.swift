import AIROOMCore
import Foundation

/// What the core says on its own. The workstation takes its outlets before any page
/// exists, so the pages that want to hear something add themselves here afterwards.
@MainActor
final class HostReports {
    private var listeners: [(WorkstationReport) -> Void] = []
    /// Called right before the lounge's daily opening, once per launch.
    var beforeOpening: (Date) -> Void = { _ in }

    var outlets: WorkstationOutlets {
        var outlets = WorkstationOutlets(report: { [weak self] report in self?.listeners.forEach { $0(report) } })
        outlets.beforeOpening = { [weak self] now in self?.beforeOpening(now) }
        return outlets
    }

    func listen(_ body: @escaping (WorkstationReport) -> Void) { listeners.append(body) }
}
