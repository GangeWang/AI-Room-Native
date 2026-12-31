/// The moment between OBS accepting a stop and reporting the output stopped, about half a second
/// for a recording. Asking the owner to check OBS right away would alarm them after every show.
@MainActor
final class OBSStopWait {
    private let limit: Duration
    private let clock: OBSClock
    private var timer: Task<Void, Never>?
    /// OBS had its time and still has not reported the stop.
    private(set) var isOver = false

    init(limit: Duration, clock: OBSClock) {
        self.limit = limit
        self.clock = clock
    }
    deinit { timer?.cancel() }

    /// Calls `then` once if the wait is not reset in time. Further calls keep the first deadline.
    func begin(then: @escaping @MainActor () -> Void) {
        guard timer == nil, !isOver else { return }
        timer = Task { [weak self, limit, clock] in
            do { try await clock.sleep(limit) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.timer = nil
            self.isOver = true
            then()
        }
    }

    func reset() {
        timer?.cancel()
        timer = nil
        isOver = false
    }
}
