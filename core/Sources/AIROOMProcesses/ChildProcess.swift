import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

/// The parent owns only the endpoints it asks for. Configure all endpoints
/// before run(); attaching a task to a cancellation slot and starting it
/// remain a single operation in the caller.
package final class ChildProcess: @unchecked Sendable {
    #if os(Windows)
    private let task = WindowsProcess()
    private let launch: WindowsProcess.Launch
    private let inheritInput: Bool
    private var childEnds: (input: HANDLE?, output: HANDLE?, errors: HANDLE?)
    private var exitHandler: (@Sendable (Int32) -> Void)?
    #else
    private let task = Process()
    #endif

    package init(executable: URL, arguments: [String], directory: URL? = nil,
                 environment: [String: String]? = nil, inheritInput: Bool = false) {
        #if os(Windows)
        launch = .init(executable: executable, arguments: arguments, directory: directory, environment: environment)
        self.inheritInput = inheritInput
        #else
        task.executableURL = executable
        task.arguments = arguments
        if let directory { task.currentDirectoryURL = directory }
        if let environment { task.environment = environment }
        if !inheritInput { task.standardInput = FileHandle.nullDevice }
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        #endif
    }

    package static func ignoreBrokenPipe() {
        #if canImport(Darwin) || canImport(Glibc)
        _ = signal(SIGPIPE, SIG_IGN)
        #endif
    }

    #if os(Windows)
    package func input() -> FileHandle { endpoint(\.childEnds.input, childReads: true) }
    package func output() -> FileHandle { endpoint(\.childEnds.output, childReads: false) }
    package func errors() -> FileHandle { endpoint(\.childEnds.errors, childReads: false) }

    /// A pipe that cannot be made leaves the child's end empty, and run() reports it.
    private func endpoint(_ end: ReferenceWritableKeyPath<ChildProcess, HANDLE?>, childReads: Bool) -> FileHandle {
        guard let pipe = try? WindowsPipe.create() else { return .nullDevice }
        self[keyPath: end] = childReads ? pipe.reading : pipe.writing
        return WindowsPipe.file(childReads ? pipe.writing : pipe.reading, reading: !childReads)
    }

    package func onExit(_ handler: @escaping @Sendable (Int32) -> Void) { exitHandler = handler }

    package func run() throws {
        let null = try WindowsPipe.null()
        defer {
            // Readers must see EOF even if the host retains the process object.
            for handle in [childEnds.input, childEnds.output, childEnds.errors, null] { if let handle { CloseHandle(handle) } }
            childEnds = (nil, nil, nil)
        }
        let input = childEnds.input ?? (inheritInput ? GetStdHandle(DWORD(bitPattern: -10)) : nil) ?? null
        try task.start(launch, streams: .init(input: input, output: childEnds.output ?? null, errors: childEnds.errors ?? null),
                       onExit: exitHandler)
    }
    #else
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
    #endif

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
    #if os(Windows)
    /// The child may finish its files; it and what it started end within two seconds.
    package func terminate() { task.requestStop() }
    /// Ends the child and everything it started, also what it left behind.
    package func endJob() { task.terminate() }
    #else
    package func terminate() { if task.isRunning { task.terminate() } }
    #endif

    #if os(Windows)
    /// Asks the child to clean up and leave, as Ctrl+C would. False when it could not be asked.
    package func interrupt() -> Bool { isRunning && ConsoleInterrupt.send(to: task.identifier) }
    #endif

    private func forceStop() {
        guard isRunning else { return }
        #if os(Windows)
        task.terminate()
        #else
        _ = kill(task.processIdentifier, SIGKILL)
        #endif
    }

    package func stopInBackground() {
        #if os(Windows)
        // WindowsProcess owns the grace timer and the entire job.
        terminate()
        #else
        guard isRunning else { return }
        terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in forceStop() }
        #endif
    }

    package func stopAndWait() {
        #if os(Windows)
        terminate()
        #endif
        if isRunning {
            #if !os(Windows)
            _ = kill(task.processIdentifier, SIGTERM)
            #endif
            for _ in 0..<10 where isRunning { Thread.sleep(forTimeInterval: 0.05) }
            forceStop()
        }
        waitUntilExit()
    }

    /// Unlike a buffered read, a single short JSON line must be visible even
    /// while the writer is waiting for a reply.
    package static func readAvailable(_ reader: FileHandle, into bytes: inout [UInt8]) -> Int {
        #if os(Windows)
        guard let data = try? WindowsPipe.read(reader, limit: bytes.count) else { return -1 }
        bytes.replaceSubrange(0..<data.count, with: data)
        return data.count
        #else
        return read(reader.fileDescriptor, &bytes, bytes.count)
        #endif
    }

    /// The next part of the output, as soon as there is any. Empty or nil at the end.
    static func readChunk(_ reader: FileHandle, limit: Int) throws -> Data? {
        #if os(Windows)
        return try WindowsPipe.read(reader, limit: limit)
        #else
        return try reader.read(upToCount: limit)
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
        #if os(Windows)
        let deadline = DispatchTime.now() + .milliseconds(Int(milliseconds))
        while true {
            var event = Event(), isReady = false
            if let stderr, !stderrEnded {
                switch try? WindowsPipe.readIfReady(stderr, limit: 8192) {
                case .data(let data): event.errors = data; isReady = true
                case .nothingYet: break
                case .ended, nil: stderrEnded = true; isReady = true
                }
            }
            switch try WindowsPipe.readIfReady(stdout, limit: 8192) {
            case .data(let data): event.output = data; isReady = true
            case .nothingYet: break
            case .ended: event.output = Data(); isReady = true
            }
            if isReady { return event }
            guard DispatchTime.now() < deadline else { return nil }
            // A pipe cannot be waited on, so it is asked again shortly.
            Sleep(5)
        }
        #else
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
        #endif
    }
}
