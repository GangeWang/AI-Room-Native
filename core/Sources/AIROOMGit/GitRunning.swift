import Foundation
#if canImport(Glibc)
import Glibc
#endif

public struct GitResult: Equatable, Sendable {
    public var status: Int32
    public var stdout: Data
    public var stderr: String

    public init(status: Int32, stdout: Data = Data(), stderr: String = "") {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }

    public var output: String { String(decoding: stdout, as: UTF8.self) }
    public var succeeded: Bool { status == 0 }
}

/// Runs git. The command room's worktree logic goes through this, so tests
/// can script git's answers.
public protocol GitRunning: Sendable {
    func run(_ arguments: [String], in directory: URL, input: Data?, environment: [String: String]) throws -> GitResult
}

extension GitRunning {
    public func run(_ arguments: [String], in directory: URL, input: Data?) throws -> GitResult {
        try run(arguments, in: directory, input: input, environment: [:])
    }
}

public enum GitRunError: Error, LocalizedError, Equatable {
    case timedOut([String])

    public var errorDescription: String? {
        switch self {
        case .timedOut(let arguments): return "git \(arguments.first ?? "") 沒有在時限內結束，已中止。"
        }
    }
}

/// The real git. No terminal prompts (a credential or signing prompt would
/// hang a background run), and a time limit as a last resort.
public struct GitProcessRunner: GitRunning {
    public var executable: URL
    public var timeout: TimeInterval
    /// Variables passed through from AI Room's own environment.
    public var passing: [String]
    /// Set on top, e.g. to turn off a tool's prompts.
    public var extraEnvironment: [String: String]

    /// Git may exit before reading its input; with SIGPIPE ignored that write
    /// fails with EPIPE instead of killing AI Room.
    public init(executable: URL = GitProcessRunner.installed, timeout: TimeInterval = 120,
                passing: [String] = GitProcessRunner.passedEnvironment, extraEnvironment: [String: String] = [:]) {
        self.executable = executable
        self.timeout = timeout
        self.passing = passing
        self.extraEnvironment = extraEnvironment
        #if !os(Windows)
        _ = signal(SIGPIPE, SIG_IGN)
        #endif
    }

    #if os(Windows)
    /// Looked up once. A computer without Git gets the usual place, which fails to start.
    public static let installed = WindowsGit.installed() ?? URL(fileURLWithPath: "C:/Program Files/Git/cmd/git.exe", isDirectory: false)
    /// Git and its helpers find the account's folders and the system through these.
    public static let passedEnvironment = ["HOME", "PATH", "LANG", "LC_ALL", "TEMP", "TMP", "USERNAME", "USERPROFILE", "HOMEDRIVE",
                                           "HOMEPATH", "APPDATA", "LOCALAPPDATA", "PROGRAMDATA", "PROGRAMFILES", "SYSTEMROOT",
                                           "SYSTEMDRIVE", "COMSPEC", "PATHEXT"]
    #else
    public static let installed = URL(fileURLWithPath: "/usr/bin/git")
    public static let passedEnvironment = ["HOME", "PATH", "LANG", "LC_ALL", "TMPDIR", "USER", "LOGNAME"]
    #endif

    public func run(_ arguments: [String], in directory: URL, input: Data?, environment overrides: [String: String]) throws -> GitResult {
        #if os(Windows)
        // Windows ignores the case of variable names: PATH is often spelled Path.
        let names = Set(passing.map { $0.uppercased() })
        var environment = ProcessInfo.processInfo.environment.filter { names.contains($0.key.uppercased()) }
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        // The credential manager would open a window and wait for an answer.
        environment["GCM_INTERACTIVE"] = "never"
        environment.merge(extraEnvironment) { _, new in new }
        environment.merge(overrides) { _, new in new }
        return try WindowsGit.run(executable, arguments, in: directory, input: input ?? Data(), environment: environment, timeout: timeout)
        #else
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment.filter { passing.contains($0.key) }
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment.merge(extraEnvironment) { _, new in new }
        environment.merge(overrides) { _, new in new }
        process.environment = environment
        let stdout = Pipe(), stderr = Pipe(), stdin = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = stdin
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        let deadline = DispatchTime.now() + timeout
        try process.run()
        let inputWriter = stdin.fileHandleForWriting
        let outputReaders = [stdout.fileHandleForReading, stderr.fileHandleForReading]
        defer {
            try? inputWriter.close()
            for reader in outputReaders { try? reader.close() }
        }
        do {
            guard let output = try GitProcessIO.exchange(input ?? Data(), writer: inputWriter,
                                                         readers: outputReaders, deadline: deadline),
                  finished.wait(timeout: deadline) == .success else {
                throw GitRunError.timedOut(arguments)
            }
            return GitResult(status: process.terminationStatus, stdout: output[0],
                             stderr: String(decoding: output[1], as: UTF8.self))
        } catch {
            // Foundation launches Process in its own group. The group may still
            // own the pipes after its leader has already exited.
            let group = -process.processIdentifier
            if kill(group, SIGTERM) == 0 {
                // Give Git time to clean up index and ref locks before forcing an exit.
                let grace = ContinuousClock.now + .seconds(1)
                while kill(group, 0) == 0 {
                    if ContinuousClock.now >= grace {
                        _ = kill(group, SIGKILL)
                        break
                    }
                    Thread.sleep(forTimeInterval: 0.01)
                }
            }
            _ = finished.wait(timeout: .now() + 1)
            throw error
        }
        #endif
    }
}

#if !os(Windows)
private enum GitProcessIO {
    /// Drain both outputs while writing input, under the same deadline as process exit.
    /// Only this caller touches the parent ends, so a timeout can close them immediately.
    static func exchange(_ input: Data, writer: FileHandle, readers: [FileHandle],
                         deadline: DispatchTime) throws -> [Data]? {
        var descriptors = readers.map { pollfd(fd: $0.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        let inputIndex = descriptors.count
        descriptors.append(pollfd(fd: writer.fileDescriptor, events: Int16(POLLOUT), revents: 0))
        let descriptorCount = nfds_t(descriptors.count)
        for descriptor in descriptors {
            let flags = fcntl(descriptor.fd, F_GETFL)
            guard flags >= 0, fcntl(descriptor.fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
                throw pipeError(errno)
            }
        }
        var output = readers.map { _ in Data() }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var written = 0
        while true {
            if written == input.count, descriptors[inputIndex].fd >= 0 {
                try writer.close()
                descriptors[inputIndex].fd = -1
            }
            if descriptors.allSatisfy({ $0.fd < 0 }) { return output }
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else { return nil }
            let remaining = deadline.uptimeNanoseconds - now
            let milliseconds = Int32(min((remaining - 1) / 1_000_000 + 1, UInt64(Int32.max)))
            let ready = poll(&descriptors, descriptorCount, milliseconds)
            if ready < 0 {
                guard errno == EINTR else { throw pipeError(errno) }
                continue
            }
            for index in readers.indices where descriptors[index].revents != 0 {
                let count = buffer.withUnsafeMutableBytes { read(descriptors[index].fd, $0.baseAddress, $0.count) }
                if count > 0 { output[index].append(contentsOf: buffer.prefix(count)) }
                else if count == 0 { descriptors[index].fd = -1 }
                else if errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK { throw pipeError(errno) }
            }
            if descriptors[inputIndex].revents != 0 {
                let count = input.withUnsafeBytes {
                    write(descriptors[inputIndex].fd, $0.baseAddress?.advanced(by: written), $0.count - written)
                }
                if count > 0 { written += count }
                else if count < 0 && errno == EPIPE { written = input.count }
                else if count < 0 && errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK { throw pipeError(errno) }
            }
        }
    }

    private static func pipeError(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}

#endif
