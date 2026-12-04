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

/// One end of a local (Unix domain) socket that carries one JSON message per
/// line. Writes may come from any thread; reading happens on the caller's thread.
public final class LineSocket: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private var isClosed = false

    public init(fd: Int32) { self.fd = fd }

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
        lock.lock(); defer { lock.unlock() }
        guard !isClosed else { return false }
        return data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
    }

    public func close() {
        lock.lock(); defer { lock.unlock() }
        guard !isClosed else { return }
        isClosed = true
        shutdown(fd, Int32(SHUT_RDWR))
        Self.closeDescriptor(fd)
    }

    /// Blocks, calling `handle` with each line, until the socket closes. A
    /// peer that sends more than `limit` bytes without a newline is cut off.
    public func readLines(limit: Int = 1_000_000, _ handle: (Data) -> Void) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = read(fd, &chunk, chunk.count)
            if count <= 0 { return }
            buffer.append(contentsOf: chunk[0..<count])
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
                handle(line)
            }
            if buffer.count > limit { close(); return }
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

/// A listening local socket that only its owner (mode 0600) can connect to.
public final class LineSocketListener: @unchecked Sendable {
    public let path: String
    private let lock = NSLock()
    private var fd: Int32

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
        self.fd = fd
    }

    /// Accepts connections on a background thread until `close()`.
    public func acceptLoop(_ handle: @escaping @Sendable (LineSocket) -> Void) {
        lock.lock(); let fd = self.fd; lock.unlock()
        let thread = Thread {
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { return }
                handle(LineSocket(fd: client))
            }
        }
        thread.name = "AIROOM line socket"
        thread.start()
    }

    public func close() {
        lock.lock(); defer { lock.unlock() }
        guard fd >= 0 else { return }
        shutdown(fd, Int32(SHUT_RDWR))
        LineSocket.closeDescriptor(fd)
        fd = -1
        unlink(path)
    }
}
