import AIROOMCore
import AIROOMIdentity
import Foundation

/// What every page needs: whether the data is open, and who is there.
struct ShellPage: HostPage {
    let host: WorkstationHost

    struct Member: Encodable, Equatable {
        let id: MemberID, name: String, executor: String, isBusy: Bool
    }

    func add(to views: HostViews, _ commands: HostCommands) {
        views.add("shell") { _ in
            let storage = switch host.storage { case .saved: "saved"; case .memoryOnly: "memoryOnly"; case .unavailable: "unavailable" }
            return ViewContent(values: ["isLoaded": host.isLoaded, "storage": storage],
                               lists: ["members": host.enabledMemberIDs.map { id in
                ViewContent.Entry(id.rawValue, Member(id: id, name: host.member(id)?.name ?? id.rawValue,
                                                      executor: host.executor(of: id).rawValue, isBusy: host.isBusy(id)))
            }])
        }
        commands.on("stopAll") { (_: Nothing) in host.stopAll() }
    }
}
