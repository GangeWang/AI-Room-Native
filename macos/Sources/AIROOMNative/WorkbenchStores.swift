import AIROOMCore
import Combine
import SwiftUI

/// A Core service has one change callback. Install it once at assembly and share
/// the same observable instance with every scene that reads this service.
@MainActor
final class ServiceStore<Service: AnyObject>: ObservableObject {
    let service: Service

    init(_ service: Service, changes: ReferenceWritableKeyPath<Service, (() -> Void)?>) {
        self.service = service
        service[keyPath: changes] = { [weak self] in self?.objectWillChange.send() }
    }
}

/// Launch and pending restore questions are local to the host. Restore eligibility
/// also changes while work starts/stops and while OBS is finishing its output.
@MainActor
final class WorkstationStore: ObservableObject {
    let host: WorkstationHost
    // Bringing a quit alert forward is not a regular workbench activation.
    var confirmingQuit = false
    private var local: WillChangeSubscription?
    private var availability: AnyCancellable?

    init(host: WorkstationHost, activity: AgentActivity, obs: OBSController) {
        self.host = host
        local = host.observeLocalChanges { [weak self] in self?.objectWillChange.send() }
        let recording = obs.$snapshot.map(\.showInProgress).removeDuplicates().dropFirst().map { _ in () }
        availability = activity.objectWillChange.merge(with: recording)
            .sink { [weak self] in self?.objectWillChange.send() }
    }
}

/// The same three inputs determine the badge, menu and list of actionable items.
@MainActor
struct AttentionSource: DynamicProperty {
    @EnvironmentObject private var archive: ArchiveStore
    @EnvironmentObject private var accounts: ServiceStore<OfficialCLIAccountChecks>
    @EnvironmentObject private var projects: ProjectFlowStore

    var snapshot: Workstation.Attention {
        Self.read(archive, accounts, projects)
    }

    static func read(_ archive: ArchiveStore, _ accounts: ServiceStore<OfficialCLIAccountChecks>,
                     _ projects: ProjectFlowStore) -> Workstation.Attention {
        Workstation.Attention(state: archive.archive, cli: accounts.service.statuses, ruling: projects.leadRulings, projectRunning: projects.flowRunning)
    }
}

extension View {
    /// Both the main window and MenuBarExtra are independent SwiftUI roots.
    @MainActor
    func workbenchEnvironment(_ model: WorkbenchModel) -> some View {
        environmentObject(model)
            .environmentObject(model.archiveStore)
            .environmentObject(model.activity)
            .environmentObject(model.status)
            .environmentObject(model.lifecycle)
            .environmentObject(model.quotas)
            .environmentObject(model.projectFlow)
            .environmentObject(model.updates)
            .environmentObject(model.cliAccounts)
            .environmentObject(model.modelCatalogs)
    }
}
