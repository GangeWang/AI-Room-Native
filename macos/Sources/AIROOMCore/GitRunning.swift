import Foundation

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
    public init(executable: URL = URL(fileURLWithPath: "/usr/bin/git"), timeout: TimeInterval = 120,
                passing: [String] = GitProcessRunner.passedEnvironment, extraEnvironment: [String: String] = [:]) {
        self.executable = executable
        self.timeout = timeout
        self.passing = passing
        self.extraEnvironment = extraEnvironment
        _ = signal(SIGPIPE, SIG_IGN)
    }

    public static let passedEnvironment = ["HOME", "PATH", "LANG", "LC_ALL", "TMPDIR", "USER", "LOGNAME"]

    public func run(_ arguments: [String], in directory: URL, input: Data?, environment overrides: [String: String]) throws -> GitResult {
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
        try process.run()
        // Read both pipes while git runs so a large output cannot fill a pipe and
        // stall it, and write the input on its own thread so a git that never
        // reads it still runs into the time limit instead of blocking here.
        let reads = DispatchGroup()
        let out = OutputBox(), err = OutputBox()
        DispatchQueue.global().async(group: reads) { out.data = stdout.fileHandleForReading.readDataToEndOfFile() }
        DispatchQueue.global().async(group: reads) { err.data = stderr.fileHandleForReading.readDataToEndOfFile() }
        DispatchQueue.global().async(group: reads) {
            if let input { try? stdin.fileHandleForWriting.write(contentsOf: input) }
            try? stdin.fileHandleForWriting.close()
        }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = finished.wait(timeout: .now() + 5)
            throw GitRunError.timedOut(arguments)
        }
        reads.wait()
        return GitResult(status: process.terminationStatus, stdout: out.data, stderr: String(decoding: err.data, as: UTF8.self))
    }

    /// Written by one reader thread, read only after `reads.wait()`.
    private final class OutputBox: @unchecked Sendable { var data = Data() }
}
