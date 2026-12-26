#if os(Windows)
import AIROOMTransport
import CWindowsWebSocket
import Dispatch
import Foundation

/// A loopback-only WebSocket. OBS talks first, VTube Studio listens first.
/// WinHTTP operations block, so neither direction runs on the caller's executor.
public final class WebSocketVTSTransport: VTSTransport {
    private let socket: LoopbackConnection

    public init(port: Int) {
        socket = LoopbackConnection(port: UInt16(min(65_535, max(1_024, port))))
    }

    public func send(_ text: String) async throws { try await socket.send(text) }
    public func receive() async throws -> String { try await socket.receive() }
    public func close() { socket.close() }
    deinit { socket.close() }
}

private final class LoopbackConnection: @unchecked Sendable {
    private static let maximum = 4 * 1024 * 1024
    private let port: UInt16
    private let handshake = DispatchQueue(label: "airoom.websocket.open")
    private let incoming = DispatchQueue(label: "airoom.websocket.read")
    private let outgoing = DispatchQueue(label: "airoom.websocket.write")
    private let lock = NSLock()
    private var closed = false   // protected by lock
    private var attempt: Result<Handle, Error>?   // accessed only on handshake

    init(port: UInt16) { self.port = port }

    /// A read may still be using the handle when close interrupts it. The last
    /// in-flight operation releases the native handles, not the close request.
    private final class Handle: @unchecked Sendable {
        let raw: OpaquePointer

        init(port: UInt16) throws {
            var pointer: OpaquePointer?
            let code = room_socket_open(port, &pointer)
            guard code == 0, let pointer else { throw failure(code) }
            raw = pointer
        }

        deinit { room_socket_free(raw) }
    }

    private func connected() throws -> Handle {
        try handshake.sync {
            try checkOpen()
            // A failed handshake is terminal. Clients decide whether to retry
            // using a fresh transport; never silently replay a failed message.
            if let attempt { return try attempt.get() }
            let opened = Result { try Handle(port: port) }
            attempt = opened
            try checkOpen()
            return try opened.get()
        }
    }

    private func checkOpen() throws {
        lock.lock()
        defer { lock.unlock() }
        if closed { throw CancellationError() }
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        // WinHTTP allows close during receive but not during send. Never wait
        // here: this call also serves the main actor and cancellation handlers.
        outgoing.async { [self] in
            let handle = handshake.sync {
                defer { attempt = nil }
                return try? attempt?.get()
            }
            if let handle {
                withExtendedLifetime(handle) { room_socket_close(handle.raw) }
            }
        }
    }

    private func perform<T: Sendable>(on queue: DispatchQueue, _ operation: @escaping @Sendable (OpaquePointer) throws -> T) async throws -> T {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { reply in
                queue.async { [self] in
                    do {
                        let handle = try connected()
                        let result = try withExtendedLifetime(handle) { try operation(handle.raw) }
                        try checkOpen()
                        reply.resume(returning: result)
                    } catch {
                        close()
                        reply.resume(throwing: error)
                    }
                }
            }
        } onCancel: { self.close() }
    }

    func send(_ text: String) async throws {
        guard text.utf8.count <= Self.maximum else { throw URLError(.dataLengthExceedsMaximum) }
        try await perform(on: outgoing) { handle in
            let status = Array(text.utf8).withUnsafeBufferPointer {
                room_socket_write(handle, $0.baseAddress, UInt32($0.count))
            }
            if status != 0 { throw failure(status) }
        }
    }

    func receive() async throws -> String {
        try await perform(on: incoming) { handle in
            var bytes = [UInt8]()
            var piece = [UInt8](repeating: 0, count: 16 * 1024)
            var complete: Int32 = 0
            repeat {
                var count: UInt32 = 0
                let status = piece.withUnsafeMutableBufferPointer {
                    room_socket_read(handle, $0.baseAddress, UInt32($0.count), &count, &complete)
                }
                guard status == 0 else { throw failure(status) }
                guard bytes.count + Int(count) <= Self.maximum else { throw URLError(.dataLengthExceedsMaximum) }
                bytes.append(contentsOf: piece.prefix(Int(count)))
            } while complete == 0
            // UTF-8 scalars may straddle either a frame or a WinHTTP read.
            guard let text = String(bytes: bytes, encoding: .utf8) else { throw URLError(.cannotDecodeContentData) }
            return text
        }
    }
}

private func failure(_ status: UInt32) -> NSError {
    NSError(domain: "WinHTTP", code: Int(status))
}
#endif
