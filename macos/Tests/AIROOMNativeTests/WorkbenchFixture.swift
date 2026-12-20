import AIROOMCore
@testable import AIROOMNative

/// Keep the Core inputs to arrange states that the UI must only observe.
@MainActor
struct WorkbenchFixture {
    let model: WorkbenchModel
    let state: ArchiveState
    let activity: ActivityState

    init(store: LocalStateStore, runner: any CLIRunning,
         quotaReader: any AccountQuotaReading = AccountQuotaReader()) {
        let status = WorkbenchStatus()
        let archive = ArchiveStore(persistence: store, runner: runner, status: status)
        let activity = AgentActivity()
        state = archive.state
        self.activity = activity.state
        model = WorkbenchModel(archiveStore: archive, activity: activity, status: status,
                               obs: OBSController(client: TestOBS()), startsBackgroundWork: false,
                               runner: runner, quotaReader: quotaReader)
    }
}
