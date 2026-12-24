import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The parent owns only the endpoints it asks for. Configure all endpoints
/// before run(); attaching a task to a cancellation slot and starting it
/// remain a single operation in the caller.
package final class ChildProcess: @unchecked Sendable {
    private let task = Process()

    package init(executable: URL, arguments: [String], directory: URL? = nil,
                 environment: [String: String]? = nil, inheritInput: Bool = false) {
        task.executableURL = executable
        task.arguments = arguments
        if let directory { task.currentDirectoryURL = directory }
        if let environment { task.environment = environment }
        if !inheritInput { task.standardInput = FileHandle.nullDevice }
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
    }

    package static func ignoreBrokenPipe() {
        #if canImport(Darwin) || canImport(Glibc)
        _ = signal(SIGPIPE, SIG_IGN)
        #endif
    }

    package func input() -> FileHandle {
        let pipe = Pipe()
        task.standardInput = pipe
        return pipe.fileHandleForWriting
    }

    package func output() -> FileHandle {
        let pipe = Pipe()
        task.standardOutput = pipe
        return pipe.fileHandleForReading
    }

    package func errors() -> FileHandle {
        let pipe = Pipe()
        task.standardError = pipe
        return pipe.fileHandleForReading
    }

    package func onExit(_ handler: @escaping @Sendable (Int32) -> Void) {
        task.terminationHandler = { handler($0.terminationStatus) }
    }

    package func run() throws {
        try task.run()
        // Readers must see EOF even if the host retains the process object.
        try? (task.standardInput as? Pipe)?.fileHandleForReading.close()
        try? (task.standardOutput as? Pipe)?.fileHandleForWriting.close()
        try? (task.standardError as? Pipe)?.fileHandleForWriting.close()
    }

    /// Drain stdout while the child runs. EOF and process exit are independent:
    /// a child can close stdout early or leave a writer open in another process.
    /// Both steps share one deadline. Nil indicates that it expired.
    package func runReadingOutput(timeout: TimeInterval, receive: (Data) -> Void) throws -> Int32? {
        let stdout = output()
        defer { try? stdout.close() }
        let finished = DispatchSemaphore(value: 0)
        onExit { _ in finished.signal() }
        let deadline = DispatchTime.now() + timeout
        try run()
        defer { stopInBackground() }

        var stream = ProcessOutput(stdout: stdout)
        while true {
            let now = DispatchTime.now()
            guard now < deadline else { return nil }
            let remaining = deadline.uptimeNanoseconds - now.uptimeNanoseconds
            let milliseconds = Int32(clamping: max(1, remaining / 1_000_000))
            guard let data = try stream.next(milliseconds: milliseconds)?.output else { continue }
            if data.isEmpty { break }
            receive(data)
        }
        guard finished.wait(timeout: deadline) == .success else { return nil }
        return terminationStatus
    }

    package var isRunning: Bool { task.isRunning }
    package var terminationStatus: Int32 { task.terminationStatus }
    package func waitUntilExit() { task.waitUntilExit() }
    package func terminate() { task.terminate() }

    private func forceStop() {
        guard isRunning else { return }
        #if canImport(Darwin) || canImport(Glibc)
        _ = kill(task.processIdentifier, SIGKILL)
        #else
        task.terminate()
        #endif
    }

    package func stopInBackground() {
        guard isRunning else { return }
        terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in forceStop() }
    }

    package func stopAndWait() {
        if isRunning {
            #if canImport(Darwin) || canImport(Glibc)
            _ = kill(task.processIdentifier, SIGTERM)
            #else
            terminate()
            #endif
            for _ in 0..<10 where isRunning { Thread.sleep(forTimeInterval: 0.05) }
            forceStop()
        }
        waitUntilExit()
    }

    /// Unlike a buffered read, a single short JSON line must be visible even
    /// while the writer is waiting for a reply.
    package static func readAvailable(_ reader: FileHandle, into bytes: inout [UInt8]) -> Int {
        #if canImport(Darwin) || canImport(Glibc)
        return read(reader.fileDescriptor, &bytes, bytes.count)
        #else
        guard let data = try? reader.read(upToCount: bytes.count) else { return 0 }
        bytes.replaceSubrange(0..<data.count, with: data)
        return data.count
        #endif
    }
}

/// Poll both channels with a single deadline. Keep draining stderr after
/// the caller's retention limit. EOF on stderr is not the end of stdout.
package struct ProcessOutput {
    package enum Failure: Error { case pollFailed, readFailed }
    package struct Event {
        package var output: Data?
        package var errors = Data()
    }

    private let stdout: FileHandle
    private let stderr: FileHandle?
    private var stderrEnded = false

    package init(stdout: FileHandle, stderr: FileHandle? = nil) {
        self.stdout = stdout
        self.stderr = stderr
    }

    /// nil means timeout/interruption, an empty output means EOF.
    package mutating func next(milliseconds: Int32) throws -> Event? {
        #if canImport(Darwin) || canImport(Glibc)
        var descriptors = [
            pollfd(fd: stdout.fileDescriptor, events: Int16(POLLIN | POLLHUP), revents: 0),
            pollfd(fd: stderrEnded ? -1 : (stderr?.fileDescriptor ?? -1), events: Int16(POLLIN | POLLHUP), revents: 0)
        ]
        let ready = descriptors.withUnsafeMutableBufferPointer { poll($0.baseAddress, nfds_t($0.count), milliseconds) }
        if ready == 0 || (ready < 0 && errno == EINTR) { return nil }
        guard ready > 0 else { throw Failure.pollFailed }
        var event = Event()
        var bytes = [UInt8](repeating: 0, count: 8192)
        if let stderr, descriptors[1].revents != 0 && !stderrEnded {
            let n = ChildProcess.readAvailable(stderr, into: &bytes)
            if n > 0 { event.errors = Data(bytes.prefix(n)) }
            else if n == 0 || errno != EINTR { stderrEnded = true }
        }
        if descriptors[0].revents != 0 {
            let n = ChildProcess.readAvailable(stdout, into: &bytes)
            if n >= 0 { event.output = Data(bytes.prefix(n)) }
            else if errno != EINTR { throw Failure.readFailed }
        }
        return event
        #else
        throw CocoaError(.featureUnsupported)
        #endif
    }
}
