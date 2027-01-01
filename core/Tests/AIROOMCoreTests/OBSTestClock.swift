import Foundation
@testable import AIROOMCore

/// OBS time moves only when the test advances it. A single step can wake
/// several sleepers, e.g. a scene recheck and the opening limit.
@MainActor
final class OBSTestClock {
    private struct Sleeper {
        let deadline: ContinuousClock.Instant
        let continuation: CheckedContinuation<Void, Error>
    }

    private var now = ContinuousClock.now
    private var lastID = 0
    private var sleepers: [Int: Sleeper] = [:]
    private var finished = false

    var clock: OBSClock {
        OBSClock(now: { self.now }, sleep: { try await self.sleep(for: $0) })
    }

    var pending: [Duration] {
        sleepers.values.map { now.duration(to: $0.deadline) }.sorted()
    }

    private func sleep(for duration: Duration) async throws {
        lastID += 1
        let id = lastID
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard !finished else { throw CancellationError() }
            guard duration > .zero else { return }
            try await withCheckedThrowingContinuation { continuation in
                sleepers[id] = Sleeper(deadline: now.advanced(by: duration), continuation: continuation)
            }
            try Task.checkCancellation()
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
    }

    private func cancel(_ id: Int) {
        sleepers.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
    }

    /// Return the one-based sleep call numbers in the order we issue resume().
    /// The executor may run the resumed tasks in a different order.
    @discardableResult
    func advance(by duration: Duration) -> [Int] {
        precondition(duration >= .zero)
        now = now.advanced(by: duration)
        let due = sleepers.filter { $0.value.deadline <= now }.sorted {
            ($0.value.deadline, $0.key) < ($1.value.deadline, $1.key)
        }
        return due.map { id, sleeper in
            sleepers.removeValue(forKey: id)
            sleeper.continuation.resume()
            return id
        }
    }

    /// Release suspended and late arrivals even if an assertion ended the test early.
    func finish() {
        finished = true
        for id in sleepers.keys.sorted() { cancel(id) }
    }

    /// Real time bounds a missing event. It never decides when OBS times out.
    func until(_ event: String, _ observed: @MainActor () async -> Bool) async throws {
        struct MissingEvent: Error {
            let event: String
            let pending: [Duration]
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !(await observed()) {
            guard ContinuousClock.now < deadline else { throw MissingEvent(event: event, pending: pending) }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
}
