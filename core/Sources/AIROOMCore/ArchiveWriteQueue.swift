import Foundation

/// Only contention before entering the material lock permits a retry.
package enum ArchiveWriteError: Error {
    case busy
    case timedOut
    case interrupted
}

/// One FIFO per open archive. An uncontended write still completes in the
/// caller's turn. On contention only the retry task sleeps, never the owner
/// of the editor. No material lock or staged file survives a suspension.
@MainActor
final class ArchiveWriteQueue {
    enum Kind { case edit, copy }

    private struct Request {
        let kind: Kind
        let deadline: ContinuousClock.Instant
        let attempt: () throws -> Void
        let failure: (Error) -> Void
    }

    private let timeout: Duration
    private var pending: [Request] = []
    private var worker: Task<Void, Never>?
    private var disconnectedWaiters = 0
    var isBusy: Bool { !pending.isEmpty }

    init(timeout: Duration = .seconds(6)) {
        self.timeout = timeout
    }

    /// Candidate writes and destructive operations may neither overtake a
    /// queued edit nor treat acceptance into this queue as a durable commit.
    func requireIdle() throws {
        if isBusy { throw ArchiveWriteError.busy }
    }

    func submit(kind: Kind = .edit, _ attempt: @escaping () throws -> Void, onFailure: @escaping (Error) -> Void) {
        pending.append(Request(kind: kind, deadline: .now + timeout, attempt: attempt, failure: onFailure))
        guard pending.count == 1, worker == nil else { return }
        let completed = finishFirst()
        guard !pending.isEmpty else { return }
        worker = Task {
            var shouldWait = !completed
            while !pending.isEmpty {
                if shouldWait { try? await Task.sleep(for: .milliseconds(40)) }
                else { await Task.yield() }
                shouldWait = !finishFirst(retrying: shouldWait)
            }
            worker = nil
        }
    }

    /// Callbacks can request another save synchronously. Keep the current
    /// request at the head until those callbacks have returned.
    private func finishFirst(retrying: Bool = false) -> Bool {
        guard let request = pending.first else { return true }
        let disconnected = disconnectedWaiters > 0
        // A disconnected client cannot approve abandoning an edit. Only
        // edits get extra time. Do not retry a manual copy on its behalf.
        if disconnected, request.kind == .copy, retrying || ContinuousClock.now >= request.deadline {
            request.failure(retrying ? ArchiveWriteError.busy : ArchiveWriteError.timedOut)
            pending.removeFirst()
            return true
        }
        do {
            try request.attempt()
        } catch ArchiveWriteError.busy {
            if disconnected, request.kind == .edit { return false }
            guard ContinuousClock.now >= request.deadline else { return false }
            request.failure(ArchiveWriteError.timedOut)
        } catch {
            request.failure(error)
        }
        pending.removeFirst()
        return true
    }

    func waitUntilIdle(afterDisconnect: Bool = false) async {
        if afterDisconnect { disconnectedWaiters += 1 }
        defer { if afterDisconnect { disconnectedWaiters -= 1 } }
        while let worker { await worker.value }
    }
}
