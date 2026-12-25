import AIROOMCore
import Foundation

/// Leads what the core reports to whoever asked for the work, so that a call which did
/// not succeed can say so. What nobody waits for, such as the end of a long run, goes to
/// `other`. The workstation takes its outlets before any page exists; pages add themselves later.
@MainActor
final class HostReports {
    private var takers: [(WorkstationReport) -> Bool] = []
    private var listeners: [(WorkstationReport) -> Void] = []
    var other: (WorkstationReport) -> Void = { _ in }
    /// What the owner should hear of even when the window is not in front.
    var notify: (WorkstationNotice) -> Void = { _ in }
    /// Called right before the lounge's daily opening, once per launch.
    var beforeOpening: (Date) -> Void = { _ in }

    var outlets: WorkstationOutlets {
        var outlets = WorkstationOutlets(report: { [weak self] in self?.take($0) }, notify: { [weak self] in self?.notify($0) })
        outlets.beforeOpening = { [weak self] in self?.beforeOpening($0) }
        return outlets
    }

    /// Hears everything and keeps nothing from anyone else.
    func listen(_ body: @escaping (WorkstationReport) -> Void) { listeners.append(body) }

    func take(_ report: WorkstationReport) {
        for listener in listeners { listener(report) }
        if !takers.contains(where: { $0(report) }) { other(report) }
    }

    /// Everything of one kind that is reported while `body` runs.
    func during<Kind>(_ body: () -> Void, _ kind: @escaping (WorkstationReport) -> Kind?) -> [Kind] {
        var taken: [Kind] = []
        takers.append { report in
            guard let one = kind(report) else { return false }
            taken.append(one)
            return true
        }
        defer { takers.removeLast() }
        body()
        return taken
    }
}

/// Words for the owner that belong to no page. The client shows them wherever the owner is.
struct HostNotice: Encodable, Equatable { let text: String, isProblem: Bool }

/// A notification outside the window.
struct HostToast: Encodable, Equatable { let title: String, body: String }
