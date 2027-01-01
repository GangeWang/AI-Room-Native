/// Scene confirmation, opening and stopping all use monotonic time. A test
/// may pause at an actual suspension point without extending a deadline.
package struct OBSClock: Sendable {
    package let now: @MainActor @Sendable () -> ContinuousClock.Instant
    package let sleep: @MainActor @Sendable (Duration) async throws -> Void

    package init(now: @escaping @MainActor @Sendable () -> ContinuousClock.Instant,
                 sleep: @escaping @MainActor @Sendable (Duration) async throws -> Void) {
        self.now = now
        self.sleep = sleep
    }

    package static let continuous = Self(now: { ContinuousClock.now }, sleep: { try await Task.sleep(for: $0) })
}
