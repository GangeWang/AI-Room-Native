import Foundation

/// Queued tasks whose files could not be claimed because the disk did not say
/// where a path leads. Nothing else in the room wakes them when it can again, so
/// this does, a limited number of times.
@MainActor
final class CommandClaimRetries {
    /// Half a minute in all. Then the commander is told instead of a task that waits for good.
    static let delays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15)]

    private struct Wait {
        var used: Int
        /// The running delay; nil once it is over and the next attempt counts.
        var timer: Task<Void, Never>?
    }

    private let sleep: @MainActor (Duration) async throws -> Void
    private let wake: () -> Void
    private var waits: [UUID: Wait] = [:]

    init(sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }, wake: @escaping () -> Void) {
        self.sleep = sleep
        self.wake = wake
    }

    /// Whether `task` stays queued for another attempt. The queue is also looked at for
    /// other reasons, and those do not use up an attempt.
    func wait(for task: UUID) -> Bool {
        if waits[task]?.timer != nil { return true }
        let used = waits[task]?.used ?? 0
        guard used < Self.delays.count else { waits[task] = nil; return false }
        waits[task] = Wait(used: used + 1, timer: Task { [weak self, sleep] in
            do { try await sleep(Self.delays[used]) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.waits[task]?.timer = nil
            self.wake()
        })
        return true
    }

    /// The disk answered, or the task no longer waits for it.
    func end(for task: UUID) {
        waits.removeValue(forKey: task)?.timer?.cancel()
    }
}
