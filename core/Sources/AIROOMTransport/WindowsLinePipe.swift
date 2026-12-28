#if os(Windows)
import Foundation
import WinSDK

/// A handle for overlapped calls. Closing wakes every waiting call; the last
/// user closes the handle, so its number is never used for something else.
private final class PipeHandle: @unchecked Sendable {
    private let handle: HANDLE
    private let stop: HANDLE
    private let lock = NSLock()
    private var users = 0
    private var closed = false

    init?(_ handle: HANDLE) {
        guard let stop = CreateEventW(nil, true, false, nil) else { CloseHandle(handle); return nil }
        self.handle = handle
        self.stop = stop
    }

    deinit { close(); CloseHandle(stop) }

    var isClosed: Bool { lock.withLock { closed } }

    func close() {
        lock.withLock {
            guard !closed else { return }
            closed = true
            SetEvent(stop)
            if users == 0 { CloseHandle(handle) }
        }
    }

    enum Outcome { case finished(Int), failed(DWORD), timedOut, stopped }

    /// Runs one call and waits for it, for `close()` or for the time limit.
    func perform(milliseconds: DWORD = INFINITE, _ call: (HANDLE, inout OVERLAPPED) -> Bool) -> Outcome {
        let isOpen = lock.withLock { () -> Bool in
            guard !closed else { return false }
            users += 1
            return true
        }
        guard isOpen else { return .stopped }
        defer {
            lock.withLock {
                users -= 1
                if closed && users == 0 { CloseHandle(handle) }
            }
        }
        guard let finished = CreateEventW(nil, true, false, nil) else { return .failed(GetLastError()) }
        defer { CloseHandle(finished) }
        var overlapped = OVERLAPPED()
        overlapped.hEvent = finished
        return withUnsafeMutablePointer(to: &overlapped) { overlapped in
            var count: DWORD = 0
            if !call(handle, &overlapped.pointee) {
                let code = GetLastError()
                guard code == ERROR_IO_PENDING else { return .failed(code) }
                var events: [HANDLE?] = [finished, stop]
                let woken = WaitForMultipleObjects(2, &events, false, milliseconds)
                if woken != WAIT_OBJECT_0 {
                    // The call may still finish while it is being cancelled.
                    CancelIoEx(handle, overlapped)
                    if GetOverlappedResult(handle, overlapped, &count, true) { return .finished(Int(count)) }
                    return woken == DWORD(WAIT_TIMEOUT) ? .timedOut : .stopped
                }
            }
            guard GetOverlappedResult(handle, overlapped, &count, true) else { return .failed(GetLastError()) }
            return .finished(Int(count))
        }
    }
}

/// One end of a named pipe that carries one JSON message per line. Writes may
/// come from any thread; reading happens on the caller's thread.
final class WindowsPipeConnection: LineConnection, @unchecked Sendable {
    private let pipe: PipeHandle
    private let writeLock = NSLock()

    fileprivate init(_ pipe: PipeHandle) { self.pipe = pipe }
    deinit { close() }

    /// SECURITY_IDENTIFICATION: the other side may see who calls, but not act in that name.
    private static let identification = DWORD(0x0001_0000)

    /// Connects to a listening pipe, or nil when nothing listens there.
    static func connect(to path: String) -> WindowsPipeConnection? {
        let name = WindowsPipeName.name(for: path), deadline = GetTickCount64() + 5_000
        while true {
            let handle = name.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING),
                            DWORD(FILE_FLAG_OVERLAPPED) | DWORD(SECURITY_SQOS_PRESENT) | identification, nil)
            }
            if let handle, handle != INVALID_HANDLE_VALUE { return PipeHandle(handle).map(WindowsPipeConnection.init) }
            guard GetLastError() == ERROR_PIPE_BUSY, GetTickCount64() < deadline else { return nil }
            _ = name.withCString(encodedAs: UTF16.self) { WaitNamedPipeW($0, 200) }
        }
    }

    /// Sends `line` followed by a newline. False once the pipe is closed or broken.
    @discardableResult
    func send(_ line: Data) -> Bool {
        var data = line
        data.append(0x0A)
        writeLock.lock(); defer { writeLock.unlock() }
        let deadline = GetTickCount64() + 2_000
        let sent = data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let now = GetTickCount64()
                guard now < deadline else { return false }
                let outcome = pipe.perform(milliseconds: DWORD(deadline - now)) {
                    WriteFile($0, raw.baseAddress! + offset, DWORD(raw.count - offset), nil, &$1)
                }
                guard case .finished(let count) = outcome, count > 0 else { return false }
                offset += count
            }
            return true
        }
        if !sent { close() }
        return sent
    }

    func close() { pipe.close() }

    /// Blocks, calling `handle` with each line, until the pipe closes. A
    /// peer that sends more than `limit` bytes without a newline is cut off.
    func readLines(limit: Int, _ handle: (Data) -> Void) {
        defer { close() }
        var lines = LineBuffer(limit: limit)
        let size = 16_384
        let chunk = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 1)
        defer { chunk.deallocate() }
        while case .finished(let count) = pipe.perform({ ReadFile($0, chunk.baseAddress, DWORD(size), nil, &$1) }), count > 0 {
            guard lines.append(UnsafeRawBufferPointer(rebasing: chunk[0..<count]), handle) else { return }
        }
    }
}

/// A listening named pipe that only this account on this computer can connect to.
final class WindowsPipeListener: LineSocketListening {
    let path: String
    private let acceptor: PipeAcceptor

    init(path: String) throws {
        self.path = path
        acceptor = try PipeAcceptor(path: path)
    }

    deinit { close() }

    /// Accepts connections on a background thread until `close()`.
    func acceptLoop(_ handle: @escaping @Sendable (LineSocket) -> Void) {
        guard acceptor.start() else { return }
        let thread = Thread { [acceptor] in
            while let connected = acceptor.next() { handle(LineSocket(connection: WindowsPipeConnection(connected))) }
        }
        thread.name = "AIROOM line pipe"
        thread.start()
    }

    func close() { acceptor.close() }
}

/// An idle ConnectNamedPipe must not keep its listener alive. Track just
/// the pending accept, never a callback or a socket already handed to it.
private final class PipeAcceptor: @unchecked Sendable {
    private let name: String
    private let lock = NSLock()
    private let pending = DispatchGroup()
    private var started = false
    private var waiting: PipeHandle?

    init(path: String) throws {
        name = WindowsPipeName.name(for: path)
        guard let first = Self.instance(name, isFirst: true) else { throw LineSocketError.cannotListen(path) }
        waiting = first
    }

    func start() -> Bool {
        lock.withLock {
            guard !started, waiting != nil else { return false }
            started = true
            return true
        }
    }

    func close() {
        lock.withLock {
            waiting?.close()
            waiting = nil
        }
        // PipeHandle only releases its handle once cancelled I/O has
        // returned. A new first instance cannot be created before that.
        pending.wait()
    }

    private func takePending() -> PipeHandle? {
        lock.withLock {
            guard let waiting else { return nil }
            pending.enter()
            return waiting
        }
    }

    /// The next client (blocking), or nil once the listener is closed or broken.
    func next() -> PipeHandle? {
        while let pipe = takePending() {
            defer { pending.leave() }
            var isConnected = false
            switch pipe.perform({ ConnectNamedPipe($0, &$1) }) {
            case .finished: isConnected = true
            case .failed(let code): isConnected = code == ERROR_PIPE_CONNECTED
            case .timedOut, .stopped: return nil
            }
            // Create a subsequent instance only while we still own the
            // previous one. Closing the listener cannot race this handoff.
            let goesOn = lock.withLock { () -> Bool in
                guard waiting != nil else { return false }
                waiting = Self.instance(name, isFirst: false)
                return true
            }
            guard goesOn else { return nil }
            if isConnected { return pipe }
            pipe.close() // A client that left at once.
        }
        return nil
    }

    private static func instance(_ name: String, isFirst: Bool) -> PipeHandle? {
        guard let owner = WindowsPipeName.currentAccount() else { return nil }
        // Protected: this account and nobody else, not even through inheritance.
        var descriptor: PSECURITY_DESCRIPTOR?
        guard "D:P(A;;GA;;;\(owner))".withCString(encodedAs: UTF16.self, {
            ConvertStringSecurityDescriptorToSecurityDescriptorW($0, DWORD(SDDL_REVISION_1), &descriptor, nil)
        }) else { return nil }
        defer { LocalFree(descriptor) }
        var security = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: descriptor, bInheritHandle: false)
        // The first instance fails when another program already has the name.
        let mode = DWORD(PIPE_ACCESS_DUPLEX) | DWORD(FILE_FLAG_OVERLAPPED) | (isFirst ? DWORD(FILE_FLAG_FIRST_PIPE_INSTANCE) : 0)
        let kind = DWORD(PIPE_TYPE_BYTE) | DWORD(PIPE_READMODE_BYTE) | DWORD(PIPE_WAIT) | DWORD(PIPE_REJECT_REMOTE_CLIENTS)
        let handle = name.withCString(encodedAs: UTF16.self) {
            CreateNamedPipeW($0, mode, kind, DWORD(PIPE_UNLIMITED_INSTANCES), 65_536, 65_536, 0, &security)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        return PipeHandle(handle)
    }
}

private enum WindowsPipeName {
    /// Pipes have a name of their own instead of a file. It is made from the
    /// path both sides are given, whichever way that is spelled.
    static func name(for path: String) -> String {
        let plain = path.lowercased().unicodeScalars.map { "\\/:".unicodeScalars.contains($0) ? "_" : String($0) }.joined()
        return "\\\\.\\pipe\\airoom-" + plain.suffix(200)
    }

    static func currentAccount() -> String? {
        var token: HANDLE?
        guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else { return nil }
        defer { CloseHandle(token) }
        var size: DWORD = 0
        GetTokenInformation(token, TokenUser, nil, 0, &size)
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { memory.deallocate() }
        guard size > 0, GetTokenInformation(token, TokenUser, memory, size, &size) else { return nil }
        var text: LPWSTR?
        guard ConvertSidToStringSidW(memory.assumingMemoryBound(to: TOKEN_USER.self).pointee.User.Sid, &text), let text else { return nil }
        defer { LocalFree(text) }
        return String(decodingCString: text, as: UTF16.self)
    }
}
#endif
