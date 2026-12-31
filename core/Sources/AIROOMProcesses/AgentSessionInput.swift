import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

/// Serializes complete JSON lines. Non-blocking writes let close discard
/// queued messages and release stdin even when the child stops reading.
package final class AgentSessionInput: @unchecked Sendable {
    package struct SendFailure: Error {
        package let underlying: Error
        package let bytesWritten: Int
    }

    package enum WriteError: LocalizedError {
        case timedOut
        case pipe(Int32)

        package var errorDescription: String? {
            switch self {
            case .timedOut: return "Agent stdin did not accept the message before the write deadline."
            case .pipe(let code):
                #if os(Windows)
                // The CRT's shared error buffer can be reused by the next call.
                let message = withUnsafeTemporaryAllocation(of: CChar.self, capacity: 256) { buffer in
                    guard let bytes = buffer.baseAddress, strerror_s(bytes, buffer.count, code) == 0 else { return String(code) }
                    return String(cString: bytes)
                }
                return "Agent stdin: \(message)."
                #else
                return "Agent stdin: \(String(cString: strerror(code)))."
                #endif
            }
        }
    }

    private let handle: FileHandle
    #if !os(Windows)
    private let fd: Int32
    #endif
    private let timeout: TimeInterval
    private let queue = DispatchQueue(label: "AIROOM agent session input")
    private let lock = NSLock()
    private var closed = false

    package init(_ handle: FileHandle, timeout: TimeInterval = 10) throws {
        #if os(Windows)
        // An anonymous pipe is a named one underneath, and takes the same setting.
        var mode = DWORD(PIPE_READMODE_BYTE) | DWORD(PIPE_NOWAIT)
        guard SetNamedPipeHandleState(handle._handle, &mode, nil, nil) else { throw WriteError.pipe(EBADF) }
        self.handle = handle
        self.timeout = timeout
        #else
        // `WriteError.pipe` can only be reported if the write returns.
        ChildProcess.ignoreBrokenPipe()
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw WriteError.pipe(errno) }
        self.handle = handle
        self.fd = fd
        self.timeout = timeout
        #endif
    }

    package func send(_ data: Data, completion: @escaping @Sendable (Result<Void, SendFailure>) -> Void) {
        queue.async { [self] in
            var offset = 0
            do {
                try sendLine(data, offset: &offset)
                completion(.success(()))
            } catch {
                completion(.failure(SendFailure(underlying: error, bytesWritten: offset)))
            }
        }
    }

    package func close() {
        let changed = lock.withLock {
            guard !closed else { return false }
            closed = true
            return true
        }
        if changed { queue.async { [handle] in try? handle.close() } }
    }

    private func sendLine(_ data: Data, offset: inout Int) throws {
        #if os(Windows)
        let deadline = DispatchTime.now() + timeout
        try data.withUnsafeBytes { bytes in
            while offset < bytes.count {
                guard DispatchTime.now() < deadline else { throw WriteError.timedOut }
                let written = try lock.withLock { () -> Int in
                    guard !closed else { throw CancellationError() }
                    var count: DWORD = 0
                    // Small parts: a pipe without room for all of a write may take none of it.
                    let size = DWORD(min(bytes.count - offset, 4_096))
                    guard WriteFile(handle._handle, bytes.baseAddress! + offset, size, &count, nil) else { throw WriteError.pipe(EPIPE) }
                    return Int(count)
                }
                offset += written
                if written == 0 { Sleep(5) }
            }
        }
        #else
        let deadline = DispatchTime.now() + timeout
        try data.withUnsafeBytes { bytes in
            while offset < bytes.count {
                let now = DispatchTime.now().uptimeNanoseconds
                guard now < deadline.uptimeNanoseconds else { throw WriteError.timedOut }
                // Close and each syscall are ordered by the same lock. This
                // write is non-blocking, so close never waits on the child.
                let (count, code) = try lock.withLock {
                    guard !closed else { throw CancellationError() }
                    let count = write(fd, bytes.baseAddress! + offset, bytes.count - offset)
                    return (count, errno)
                }
                if count > 0 {
                    offset += count
                    continue
                }
                if count < 0, code == EINTR { continue }
                guard count < 0, code == EAGAIN || code == EWOULDBLOCK else {
                    throw WriteError.pipe(count == 0 ? EPIPE : code)
                }

                let remaining = deadline.uptimeNanoseconds - now
                let milliseconds = Int32(min(50, (remaining + 999_999) / 1_000_000))
                var waiting = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let result = poll(&waiting, 1, milliseconds)
                if result < 0, errno != EINTR { throw WriteError.pipe(errno) }
            }
        }
        #endif
    }
}
