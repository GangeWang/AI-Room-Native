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
        coordinator = ProjectFlowCoordinator(state: state, services: ProjectFlowServices(
            runner: runner, workspace: workspace, quotaWaits: quotaWaits, activity: activity,
            post: lounge.post, report: report, progress: progress, notify: notify))
    }

    package func prepareUpgrade(title: String, folder: String, members: [MemberID]) -> ProjectFlowDraft? {
        coordinator.prepare(title: title, folder: folder, members: members, reviewLevel: .standard)
    }
}
