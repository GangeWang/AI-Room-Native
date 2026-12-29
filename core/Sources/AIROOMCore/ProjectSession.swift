import Foundation

/// The project flow and the scheduler must refer to the same pending quota waits.
/// An upgrade prepares values only. CommandRoomHub still owns approval and publication.
@MainActor
package final class ProjectSession {
    package let coordinator: ProjectFlowCoordinator
    package let quotaWaits: ProjectQuotaWaits

    package init(state: any SavedStateHolding, runner: any CLITaskRunning, workspace: URL,
                 activity: ActivityState, quotas: AccountQuotas, lounge: LoungeSession,
                 report: @escaping @MainActor (ProjectReport?) -> Void,
                 progress: @escaping @MainActor (ProjectProgress?) -> Void,
                 notify: @escaping @MainActor (ProjectNotice) -> Void) {
        quotaWaits = ProjectQuotaWaits(state: state, quotas: quotas, notify: notify)
        var services = ProjectFlowServices(
            runner: runner, workspace: workspace, quotaWaits: quotaWaits, activity: activity,
            post: lounge.post, report: report, progress: progress, notify: notify)
        #if os(Windows)
        if WorkspaceRecyclePolicy.current == .application {
            services.moveToTrash = { [state] item in
                guard state.storageAvailable, let root = state.persistence?.root else { throw WorkspaceError.invalidPhase }
                _ = try WorkspaceRecyclePolicy.move(item, to: WorkspaceRecycleBin(root: root))
            }
        }
        // The Windows editor clears the owner's input on acceptance.
        services.saveOwnerDecision = state.persistConfirmed
        services.post = { [rooms = lounge.rooms] id, question, name in
            rooms.dispatch(roomID: id, question: question, target: nil, displayName: name, requireSave: true)
        }
        #endif
        coordinator = ProjectFlowCoordinator(state: state, services: services)
    }

    package func prepareUpgrade(title: String, folder: String, members: [MemberID]) -> ProjectFlowDraft? {
        coordinator.prepare(title: title, folder: folder, members: members, reviewLevel: .standard)
    }
}
