import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum LineSocketError: Error, LocalizedError, Equatable {
    case pathTooLong(String)
    case cannotListen(String)

    public var errorDescription: String? {
        switch self {
        case .pathTooLong(let path): return "本機連線的路徑太長：\(path)"
        case .cannotListen(let path): return "無法在 \(path) 建立本機連線。"
        }
    }
}

/// Keeps a descriptor valid while a system call uses it. Shutdown interrupts
/// blocked I/O; the last user closes the descriptor before it can be reused.
private final class SocketDescriptor: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private var users = 0
    private var closed = false

    init(_ fd: Int32) { self.fd = fd }

    func use<T>(_ operation: (Int32) -> T) -> T? {
        lock.lock()
        guard !closed else { lock.unlock(); return nil }
        users += 1
        lock.unlock()
        defer {
            lock.lock()
            users -= 1
            if closed && users == 0 { LineSocket.closeDescriptor(fd) }
            lock.unlock()
        }
        return operation(fd)
    }

    @discardableResult
    func close() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return false }
        closed = true
        shutdown(fd, Int32(SHUT_RDWR))
        if users == 0 { LineSocket.closeDescriptor(fd) }
        return true
    }
}

/// One end of a local (Unix domain) socket that carries one JSON message per
/// line. Writes may come from any thread; reading happens on the caller's thread.
public final class LineSocket: @unchecked Sendable {
    private let descriptor: SocketDescriptor
    private let writeLock = NSLock()

    public init(fd: Int32) {
        descriptor = SocketDescriptor(fd)
        #if canImport(Darwin)
        var noSignal: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    deinit { close() }

    /// Connects to a listening socket, or nil when nothing listens there.
    public static func connect(to path: String) -> LineSocket? {
        guard var address = try? address(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Foundation.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { closeDescriptor(fd); return nil }
        return LineSocket(fd: fd)
    }

    /// Sends `line` followed by a newline. False once the socket is closed or broken.
    @discardableResult
    public func send(_ line: Data) -> Bool {
        var data = line
        data.append(0x0A)
        writeLock.lock(); defer { writeLock.unlock() }
        let sent = descriptor.use { fd in
            let deadline = DispatchTime.now().uptimeNanoseconds + 2_000_000_000
            return data.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let now = DispatchTime.now().uptimeNanoseconds
                    guard now < deadline else { return false }
                    let remaining = raw.count - offset
                    #if canImport(Darwin)
                    let written = Darwin.send(fd, raw.baseAddress! + offset, remaining, MSG_DONTWAIT)
                    #else
                    let written = Glibc.send(fd, raw.baseAddress! + offset, remaining, Int32(MSG_DONTWAIT | MSG_NOSIGNAL))
                    #endif
                    if written > 0 {
                        offset += written
                    } else if written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                        var writable = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        let timeout = Int32((deadline - now + 999_999) / 1_000_000)
                        let ready = poll(&writable, 1, timeout)
                        if ready < 0 && errno == EINTR { continue }
                        guard ready > 0, writable.revents & Int16(POLLOUT) != 0 else { return false }
                    } else if written >= 0 || errno != EINTR {
                        return false
                    }
                }
                return true
            }
        } ?? false
        if !sent { close() }
        return sent
    }

    public func close() { descriptor.close() }

    /// Blocks, calling `handle` with each line, until the socket closes. A
    /// peer that sends more than `limit` bytes without a newline is cut off.
    public func readLines(limit: Int = 1_000_000, _ handle: (Data) -> Void) {
        defer { close() }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 16_384)
        while let count = descriptor.use({ read($0, &chunk, chunk.count) }) {
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return }
            buffer.append(contentsOf: chunk[0..<count])
            while let newline = buffer.firstIndex(of: 0x0A) {
                guard newline - buffer.startIndex <= limit else { return }
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
                handle(line)
            }
            if buffer.count > limit { return }
        }
    }

    static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw LineSocketError.pathTooLong(path) }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return address
    }

    static func closeDescriptor(_ fd: Int32) {
        #if canImport(Darwin)
        _ = Darwin.close(fd)
        #else
        _ = Glibc.close(fd)
        #endif
    }
}

public protocol LineSocketListening: Sendable {
    var path: String { get }
    func acceptLoop(_ handle: @escaping @Sendable (LineSocket) -> Void)
    func close()
}

/// A listening local socket that only its owner (mode 0600) can connect to.
public final class LineSocketListener: LineSocketListening {
    public let path: String
    private let descriptor: SocketDescriptor

    public init(path: String) throws {
        self.path = path
        var address = try LineSocket.address(path)
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LineSocketError.cannotListen(path) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 16) == 0 else {
            LineSocket.closeDescriptor(fd)
            unlink(path)
            throw LineSocketError.cannotListen(path)
        }
        descriptor = SocketDescriptor(fd)
    }

    deinit { close() }

    /// Accepts connections on a background thread until `close()`.
    public func acceptLoop(_ handle: @escaping @Sendable (LineSocket) -> Void) {
        let thread = Thread { [descriptor] in
            while let client = descriptor.use({ accept($0, nil, nil) }) {
                if client < 0 && errno == EINTR { continue }
                guard client >= 0 else { return }
                handle(LineSocket(fd: client))
            }
        }
        thread.name = "AIROOM line socket"
        thread.start()
    }

    public func close() {
        if descriptor.close() { unlink(path) }
    }
}
