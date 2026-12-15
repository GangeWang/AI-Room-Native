/// App effects needed after the archive finishes loading. These calls are
/// synchronous even when they start background work.
@MainActor public protocol LaunchSteps {
    func reportLoadFailure(_ error: Error)
    func selectInitialRoom()
    func recoverCommands()
    func loadDesk()
    func startAutomationTimer()
    func windowOpened()
    func refreshModelCatalogs()
    func installCallObserver()
    func checkAccount(for executor: Executor)
    func didFinishLoading()
}

@MainActor public enum LaunchSequence {
    public static func run(_ result: Result<SavedState, Error>, state: ArchiveState,
                           startsBackgroundWork: Bool, steps: any LaunchSteps) {
        defer { steps.didFinishLoading() }
        switch result {
        case .success(let loaded):
            state.acceptLoadedState(loaded)
        case .failure(let error):
            // Recovery callbacks can save. Block writes before calling any of them.
            state.storageAvailable = false
            steps.reportLoadFailure(error)
        }

        if let room = StateRecovery.missingRoom(in: state.archive.rooms) { state.archive.rooms = [room] }
        steps.selectInitialRoom()
        StateRecovery.interruptUnfinishedWork(in: &state.archive, reason: "Interrupted by app restart")
        steps.recoverCommands()
        if state.storageAvailable { state.persistence?.prepareWorkspace() }
        steps.loadDesk()
        if state.storageAvailable { state.persist() }

        guard startsBackgroundWork else { return }
        if state.storageAvailable {
            steps.startAutomationTimer()
            steps.windowOpened()
        }
        // Account status and model discovery remain available when decryption failed.
        steps.refreshModelCatalogs()
        steps.installCallObserver()
        for executor in Executor.allCases { steps.checkAccount(for: executor) }
    }
}
