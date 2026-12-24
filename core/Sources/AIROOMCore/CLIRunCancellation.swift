import Foundation

/// One cancellation state for preparation, launch, prompt delivery and resume fallback.
final class CLIRunCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var process: ChildProcess?

    var isCancelled: Bool { lock.withLock { cancelled } }

    func check() throws {
        if isCancelled { throw NativeCLIError.cancelled }
    }

    func launch(_ process: ChildProcess) throws {
        try lock.withLock {
            guard !cancelled else { throw NativeCLIError.cancelled }
            try process.run()
            self.process = process
        }
    }

    func detach() { lock.withLock { process = nil } }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let process, process.isRunning { process.terminate() }
        }
    }
}

final class CLIRunRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var runs: [UUID: CLIRunCancellation] = [:]

    func reserve(_ id: UUID) -> CLIRunCancellation {
        lock.withLock {
            if let run = runs[id] { return run }
            let run = CLIRunCancellation()
            runs[id] = run
            return run
        }
    }

    func finish(_ id: UUID) { lock.withLock { _ = runs.removeValue(forKey: id) } }

    func cancel(_ id: UUID) -> Bool {
        guard let run = lock.withLock({ runs[id] }) else { return false }
        run.cancel()
        return true
    }
}
