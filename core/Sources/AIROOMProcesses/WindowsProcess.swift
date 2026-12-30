#if os(Windows)
import Foundation
import WinSDK

/// A child inherits an ordinary path. Extended file names do not extend
/// the current directory that CreateProcessW can pass on to that child.
package struct WindowsWorkingDirectoryLimit: LocalizedError, Equatable {
    package static let maximum = 258
    package let path: String
    package let excess: Int

    package init?(_ directory: URL) {
        let path = directory.path.replacingOccurrences(of: "/", with: "\\")
        let excess = path.utf16.count - Self.maximum
        guard excess > 0 else { return nil }
        self.path = path
        self.excess = excess
    }

    package var errorDescription: String? {
        "The Windows working directory is \(excess) \(excess == 1 ? "character" : "characters") too long. \(path)"
    }
}

/// One child in a job of its own, so that stopping it also stops whatever it
/// started, and closing the app leaves nothing behind.
///
/// Foundation's Process ends only the direct child. It also lets a child inherit
/// every inheritable handle in the app, so one CLI can hold another's pipe open
/// and its reader never sees the end.
final class WindowsProcess: @unchecked Sendable {
    struct Launch {
        var executable: URL
        var arguments: [String]
        var directory: URL?
        var environment: [String: String]?
    }

    /// The child's ends. They stay with the caller, who closes them after the start.
    struct Streams { var input, output, errors: HANDLE }

    enum Failure: Error, LocalizedError {
        /// `cmd.exe` would read the arguments again, with rules of its own.
        case batchFile(String)
        case commandLineTooLong
        case system(String, DWORD)

        var errorDescription: String? {
            switch self {
            case .batchFile(let path): return "A batch file cannot be started directly: \(path)"
            case .commandLineTooLong: return "The command line is longer than Windows allows."
            case .system(let call, let code): return "\(call) failed (Windows error \(code))."
            }
        }
    }

    private let lock = NSLock()
    private let exited = DispatchGroup()
    private var process: HANDLE?
    private var job: HANDLE?
    private var wait: HANDLE?
    private var status: Int32?
    private var isStopping = false
    private(set) var identifier: DWORD = 0

    /// Closing the job ends everything still in it.
    deinit {
        if let wait { UnregisterWaitEx(wait, nil) }
        for handle in [job, process] { if let handle { CloseHandle(handle) } }
    }

    var isRunning: Bool { lock.withLock { process != nil && status == nil } }
    var terminationStatus: Int32 { lock.withLock { status ?? 0 } }
    func waitUntilExit() { exited.wait() }

    /// Ends the child and its descendants at once, also those it left behind.
    func terminate(_ code: UINT = 15) {
        lock.withLock { if let job { TerminateJobObject(job, code) } }
    }

    /// Asks the child to finish, as SIGTERM would, and ends it after `grace`.
    /// What it leaves behind ends with it. At once when it cannot be asked.
    func requestStop(grace: TimeInterval = 2) {
        guard lock.withLock({ () -> Bool in
            guard process != nil, !isStopping else { return false }
            isStopping = true
            // The launcher may have exited while a descendant still owns a pipe.
            // There is no launcher to interrupt then, but the job is still ours.
            if status != nil {
                if let job { TerminateJobObject(job, 15) }
                return false
            }
            return true
        }) else { return }
        guard ConsoleInterrupt.send(to: identifier) else { return terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [self] in if isRunning { terminate() } }
    }

    func start(_ launch: Launch, streams: Streams, onExit: (@Sendable (Int32) -> Void)?) throws {
        if let directory = launch.directory, let limit = WindowsWorkingDirectoryLimit(directory) { throw limit }
        let path = launch.executable.path.replacingOccurrences(of: "/", with: "\\")
        guard !["bat", "cmd"].contains(launch.executable.pathExtension.lowercased()) else { throw Failure.batchFile(path) }
        guard launch.executable.isFileURL, !launch.executable.absoluteURL.path(percentEncoded: true).contains("%00"),
              let application = WindowsExecutable.applicationName(path) else {
            throw Failure.system("CreateProcess", DWORD(ERROR_INVALID_NAME))
        }
        let commandLine = ([path] + launch.arguments).map(Self.quoted).joined(separator: " ")
        guard commandLine.utf16.count < 32_767 else { throw Failure.commandLineTooLong }

        guard let job = CreateJobObjectW(nil, nil) else { throw Self.failure("CreateJobObject") }
        var limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
        limits.BasicLimitInformation.LimitFlags = DWORD(JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE)
        guard SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, DWORD(MemoryLayout.size(ofValue: limits))) else {
            let error = Self.failure("SetInformationJobObject")
            CloseHandle(job)
            throw error
        }
        // A program started by a shell in the background ignores Ctrl+C, and its
        // children inherit that. They would then not hear ConsoleInterrupt.
        SetConsoleCtrlHandler(nil, false)
        let created: PROCESS_INFORMATION
        do { created = try Self.create(application, commandLine, launch, streams, job) }
        catch { CloseHandle(job); throw error }
        CloseHandle(created.hThread)

        exited.enter()
        lock.withLock {
            self.job = job
            process = created.hProcess
            identifier = created.dwProcessId
        }
        // The wait keeps this object until the child has ended.
        let context = Unmanaged.passRetained(Ending(owner: self, notify: onExit)).toOpaque()
        var wait: HANDLE?
        let ended: @convention(c) (PVOID?, BOOLEAN) -> Void = { context, _ in
            guard let context else { return }
            Unmanaged<Ending>.fromOpaque(context).takeRetainedValue().run()
        }
        guard RegisterWaitForSingleObject(&wait, created.hProcess, ended, context, INFINITE, ULONG(WT_EXECUTEONLYONCE)) else {
            // Without the notification nobody would learn of the end.
            let error = Self.failure("RegisterWaitForSingleObject")
            Unmanaged<Ending>.fromOpaque(context).release()
            TerminateJobObject(job, 1)
            finish(1)
            throw error
        }
        lock.withLock { self.wait = wait }
    }

    private final class Ending {
        let owner: WindowsProcess
        let notify: (@Sendable (Int32) -> Void)?
        init(owner: WindowsProcess, notify: (@Sendable (Int32) -> Void)?) { self.owner = owner; self.notify = notify }

        func run() {
            var code: DWORD = 0
            if let process = owner.lock.withLock({ owner.process }) { GetExitCodeProcess(process, &code) }
            let status = Int32(bitPattern: code)
            owner.finish(status)
            notify?(status)
        }
    }

    private func finish(_ code: Int32) {
        lock.withLock {
            status = code
            if isStopping, let job { TerminateJobObject(job, 15) }
        }
        exited.leave()
    }

    private static func failure(_ call: String) -> Failure { .system(call, GetLastError()) }

    // MARK: CreateProcess

    // These two are C macros with arguments, which Swift does not import.
    private static let handleListAttribute: DWORD_PTR = 0x0002_0002
    private static let jobListAttribute: DWORD_PTR = 0x0002_000D

    private static func create(_ path: String, _ commandLine: String, _ launch: Launch, _ streams: Streams,
                               _ job: HANDLE) throws -> PROCESS_INFORMATION {
        // Each handle may be listed once, even when two streams share it.
        var inherited: [HANDLE] = []
        for handle in [streams.input, streams.output, streams.errors] where !inherited.contains(handle) { inherited.append(handle) }
        for handle in inherited {
            guard SetHandleInformation(handle, DWORD(HANDLE_FLAG_INHERIT), DWORD(HANDLE_FLAG_INHERIT)) else { throw failure("SetHandleInformation") }
        }
        var jobs = [job]
        var size: SIZE_T = 0
        InitializeProcThreadAttributeList(nil, 2, 0, &size)
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { memory.deallocate() }
        let attributes = OpaquePointer(memory)
        guard InitializeProcThreadAttributeList(attributes, 2, 0, &size) else { throw failure("InitializeProcThreadAttributeList") }
        defer { DeleteProcThreadAttributeList(attributes) }

        var startup = STARTUPINFOEXW()
        startup.StartupInfo.cb = DWORD(MemoryLayout<STARTUPINFOEXW>.size)
        startup.StartupInfo.dwFlags = DWORD(STARTF_USESTDHANDLES)
        startup.StartupInfo.hStdInput = streams.input
        startup.StartupInfo.hStdOutput = streams.output
        startup.StartupInfo.hStdError = streams.errors
        startup.lpAttributeList = attributes

        var created = PROCESS_INFORMATION()
        let flags = DWORD(CREATE_UNICODE_ENVIRONMENT) | DWORD(EXTENDED_STARTUPINFO_PRESENT) | DWORD(CREATE_NO_WINDOW)
        var line = Array(commandLine.utf16) + [0]
        var block = launch.environment.map(environmentBlock)
        let directory = launch.directory?.path.replacingOccurrences(of: "/", with: "\\")
        // The lists are read by CreateProcess, not when they are set, so they
        // stay in place until it returns.
        try inherited.withUnsafeMutableBytes { handles in
            try jobs.withUnsafeMutableBytes { jobs in
                guard UpdateProcThreadAttribute(attributes, 0, handleListAttribute, handles.baseAddress, SIZE_T(handles.count), nil, nil),
                      UpdateProcThreadAttribute(attributes, 0, jobListAttribute, jobs.baseAddress, SIZE_T(jobs.count), nil, nil) else {
                    throw failure("UpdateProcThreadAttribute")
                }
                let started = path.withCString(encodedAs: UTF16.self) { path in
                    withOptionalWide(directory) { directory in
                        withOptionalBytes(&block) { environment in
                            withUnsafeMutablePointer(to: &startup) {
                                $0.withMemoryRebound(to: STARTUPINFOW.self, capacity: 1) {
                                    CreateProcessW(path, &line, nil, nil, true, flags, environment, directory, $0, &created)
                                }
                            }
                        }
                    }
                }
                guard started else { throw failure("CreateProcess") }
            }
        }
        return created
    }

    private static func withOptionalWide<T>(_ text: String?, _ body: (UnsafePointer<WCHAR>?) -> T) -> T {
        guard let text else { return body(nil) }
        return text.withCString(encodedAs: UTF16.self) { body($0) }
    }

    private static func withOptionalBytes<T>(_ units: inout [WCHAR]?, _ body: (UnsafeMutableRawPointer?) -> T) -> T {
        guard units != nil else { return body(nil) }
        return units!.withUnsafeMutableBytes { body($0.baseAddress) }
    }

    /// `NAME=value` entries in the order Windows expects, each ended by a zero.
    static func environmentBlock(_ environment: [String: String]) -> [WCHAR] {
        let entries = environment.filter { !$0.key.isEmpty && !$0.key.contains("\0") && !$0.value.contains("\0") }
            .sorted { $0.key.uppercased() < $1.key.uppercased() }
        return entries.flatMap { Array("\($0.key)=\($0.value)".utf16) + [0] } + (entries.isEmpty ? [0, 0] : [0])
    }

    /// Quotes one argument so that the usual C runtime reads it back unchanged.
    static func quoted(_ argument: String) -> String {
        guard argument.isEmpty || argument.unicodeScalars.contains(where: { " \t\n\u{b}\"".unicodeScalars.contains($0) }) else { return argument }
        var out = "\"", slashes = 0
        for scalar in argument.unicodeScalars {
            switch scalar {
            case "\\":
                slashes += 1
                continue
            case "\"":
                // Backslashes before a quote are doubled, and the quote is escaped.
                out += String(repeating: "\\", count: slashes * 2 + 1)
            default:
                out += String(repeating: "\\", count: slashes)
            }
            slashes = 0
            out.unicodeScalars.append(scalar)
        }
        return out + String(repeating: "\\", count: slashes * 2) + "\""
    }
}
#endif
