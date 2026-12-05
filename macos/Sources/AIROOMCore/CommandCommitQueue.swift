import Foundation

/// Queued operations from before a stop must not begin in a later session.
@MainActor
final class CommandCommitQueue {
    private var tail: Task<Void, Never>?
    private var pending = 0
    private let changed: () -> Void
    private(set) var generation = 0
    var deciding: Set<UUID> = []
    var isPending: Bool { pending > 0 }

    init(changed: @escaping () -> Void) { self.changed = changed }

    func stop() { generation += 1 }
    func drain() async { await tail?.value }

    func submit(_ operation: @escaping @MainActor (Int) async -> CommandToolReply,
                cancelled: CommandToolReply) async -> CommandToolReply {
        let previous = tail
        let generation = generation
        pending += 1
        changed()
        defer { pending -= 1; changed() }
        let task = Task { @MainActor in
            await previous?.value
            guard generation == self.generation else { return cancelled }
            return await operation(generation)
        }
        tail = Task { _ = await task.value }
        return await task.value
    }
}
