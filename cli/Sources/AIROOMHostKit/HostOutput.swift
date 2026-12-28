import Foundation

/// Writes lines in order on a thread of its own, so a client that reads slowly
/// never holds up the main actor.
package final class HostOutput: @unchecked Sendable {
    private struct Line { let data: Data, written: (@Sendable () -> Void)? }
    private let condition = NSCondition()
    private var lines: [Line] = []
    private var closed = false, finished = false

    /// `write` throws when the client is gone. Later lines are then dropped.
    package init(write: @escaping @Sendable (Data) throws -> Void) {
        let thread = Thread { [self] in
            var broken = false
            while let line = next() {
                if !broken { do { try write(line.data + [0x0A]) } catch { broken = true } }
                line.written?()
            }
            condition.withLock { finished = true; condition.broadcast() }
        }
        thread.name = "AIROOM host output"
        thread.start()
    }

    private func next() -> Line? {
        condition.withLock {
            while lines.isEmpty && !closed { condition.wait() }
            return lines.isEmpty ? nil : lines.removeFirst()
        }
    }

    /// `written` is called once the client's pipe has taken the line, or never will.
    package func send(_ line: some Encodable, written: (@Sendable () -> Void)? = nil) {
        guard let data = try? HostWire.encode(line) else { written?(); return }
        condition.withLock {
            guard !closed else { return }
            lines.append(Line(data: data, written: written))
            condition.signal()
        }
    }

    /// Waits for what was sent, but not for a client that has stopped reading.
    package func close(waitingUpTo limit: TimeInterval = 2) {
        let deadline = Date(timeIntervalSinceNow: limit)
        condition.withLock {
            closed = true
            condition.broadcast()
            while !finished && condition.wait(until: deadline) {}
        }
    }
}
