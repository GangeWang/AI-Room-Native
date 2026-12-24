import Foundation

/// Writes a run's stdin on its own thread, then closes it.
package final class StdinWriter: @unchecked Sendable {
    private let handle: FileHandle
    private let input: Data
    private let group = DispatchGroup()
    private let lock = NSLock()
    private let shouldWrite: @Sendable () -> Bool
    private let onWritten: @Sendable () -> Void
    private var succeeded = false
    package init(handle: FileHandle, input: Data, shouldWrite: @escaping @Sendable () -> Bool = { true },
         onWritten: @escaping @Sendable () -> Void) {
        self.handle = handle; self.input = input; self.shouldWrite = shouldWrite; self.onWritten = onWritten
    }

    package func start() {
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let ok = shouldWrite() && (try? handle.write(contentsOf: input)) != nil
            if ok { onWritten() }
            try? handle.close()
            lock.lock(); succeeded = ok; lock.unlock()
            group.leave()
        }
    }
    package func wait() { group.wait() }
    /// The whole prompt reached the CLI.
    package var wrote: Bool { lock.lock(); defer { lock.unlock() }; return succeeded }
}
