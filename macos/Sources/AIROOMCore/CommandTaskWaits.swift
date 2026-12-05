import Foundation

/// The commander's `wait` and `task_status`: which settled tasks it has
/// already been told about, and the `wait` calls parked until a task changes.
@MainActor
final class CommandTaskWaits {
    enum Outcome: Equatable {
        /// Settled tasks the commander had not been told about (or the ones it named).
        case ready([CommandTask])
        /// Nothing is running or queued.
        case idle
        /// The time ran out (or the link closed) with these still going.
        case stillGoing([CommandTask])
        /// An ID that matches no task.
        case unknown(String)
    }

    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var reported: Set<UUID> = []

    /// Done, failed, cancelled, interrupted, or parked waiting for quota.
    static func settled(_ task: CommandTask) -> Bool { task.status.isFinished || task.status == .waitingQuota }

    /// A task by its full ID or a unique prefix of at least eight characters.
    static func index(of raw: String, in tasks: [CommandTask]) -> Int? {
        let key = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if let id = UUID(uuidString: key) { return tasks.firstIndex { $0.id == id } }
        guard key.count >= 8 else { return nil }
        let matches = tasks.indices.filter { tasks[$0].id.uuidString.lowercased().hasPrefix(key) }
        return matches.count == 1 ? matches[0] : nil
    }

    /// The commander saw this task's state; a settled one is not reported again by `wait`.
    func noteSeen(_ task: CommandTask) {
        if Self.settled(task) { reported.insert(task.id) }
    }

    /// Returns at once when a matching task has settled; otherwise waits for
    /// changes until `seconds` pass or `linkOpen` turns false.
    func wait(for raw: [String], seconds: Int, tasks: () -> [CommandTask], linkOpen: () -> Bool) async -> Outcome {
        var targets: Set<UUID> = []
        for id in raw {
            let all = tasks()
            guard let index = Self.index(of: id, in: all) else { return .unknown(id) }
            targets.insert(all[index].id)
        }
        let deadline = Date().addingTimeInterval(TimeInterval(seconds))
        while true {
            let all = tasks()
            let ready = all.filter { Self.settled($0) && (targets.isEmpty ? !reported.contains($0.id) : targets.contains($0.id)) }
            if !ready.isEmpty {
                ready.forEach { reported.insert($0.id) }
                return .ready(ready)
            }
            let open = all.filter { !Self.settled($0) && (targets.isEmpty || targets.contains($0.id)) }
            if open.isEmpty { return .idle }
            if Date() >= deadline || !linkOpen() { return .stillGoing(open) }
            await waitForChange(until: deadline)
        }
    }

    private func waitForChange(until deadline: Date) async {
        let id = UUID()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters[id] = continuation
            let nanoseconds = UInt64(max(0, deadline.timeIntervalSinceNow) * 1_000_000_000)
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: nanoseconds)
                self?.waiters.removeValue(forKey: id)?.resume()
            }
        }
    }

    /// A task changed (or everything stopped): every parked `wait` looks again.
    func wakeAll() {
        let all = waiters
        waiters = [:]
        all.values.forEach { $0.resume() }
    }
}
