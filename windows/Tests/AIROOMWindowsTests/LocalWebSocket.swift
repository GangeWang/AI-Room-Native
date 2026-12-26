#if os(Windows)
import Foundation
import WinSDK

/// One disposable WebSocket peer. Bind a fresh IPv4 loopback port, never a
/// configured broadcast endpoint. Blocking socket operations run off the test actor.
final class LocalWebSocket: @unchecked Sendable {
    struct Problem: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    let port: Int
    private let listener: SOCKET

    init(listening: Bool = true) throws {
        var data = WSADATA()
        guard WSAStartup(0x0202, &data) == 0 else { throw Problem("WSAStartup") }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        do {
            guard fd != INVALID_SOCKET else { throw Problem("socket") }
            var address = sockaddr_in()
            address.sin_family = ADDRESS_FAMILY(AF_INET)
            address.sin_addr.S_un.S_addr = UInt32(0x7f000001).bigEndian
            var length = Int32(MemoryLayout<sockaddr_in>.size)
            let ready = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    WinSDK.bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
                }
            }
            guard ready, !listening || listen(fd, 1) == 0 else { throw Problem("listen \(WSAGetLastError())") }
            port = Int(UInt16(bigEndian: address.sin_port))
            listener = fd
        } catch {
            if fd != INVALID_SOCKET { closesocket(fd) }
            WSACleanup()
            throw error
        }
    }

    deinit {
        closesocket(listener)
        WSACleanup()
    }

    func hasIncomingConnection() -> Bool {
        var wait = WSAPOLLFD(fd: listener, events: Int16(POLLRDNORM), revents: 0)
        return WSAPoll(&wait, 1, 0) != 0
    }

    func serve<T: Sendable>(upgrade: Bool = true, _ body: @escaping @Sendable (Peer) throws -> T) -> Task<T, Error> {
        let work = DispatchQueue(label: "airoom.tests.localws")
        return Task {
            try await withCheckedThrowingContinuation { reply in
                work.async { [self] in
                    do {
                        var wait = WSAPOLLFD(fd: listener, events: Int16(POLLRDNORM), revents: 0)
                        guard WSAPoll(&wait, 1, 6000) == 1 else { throw Problem("No local client") }
                        let client = accept(listener, nil, nil)
                        guard client != INVALID_SOCKET else { throw Problem("accept") }
                        defer { closesocket(client) }
                        for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
                            var timeout: DWORD = 5_000
                            let result = withUnsafeBytes(of: &timeout) {
                                setsockopt(client, SOL_SOCKET, option, $0.baseAddress!.assumingMemoryBound(to: CChar.self), Int32($0.count))
                            }
                            guard result == 0 else { throw Problem("socket timeout") }
                        }
                        let peer = Peer(fd: client)
                        if upgrade { try peer.handshake() }
                        reply.resume(returning: try body(peer))
                    } catch { reply.resume(throwing: error) }
                }
            }
        }
    }

    struct Peer {
        fileprivate let fd: SOCKET

        func write(_ data: [UInt8]) throws {
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let address = bytes.baseAddress!.advanced(by: offset).assumingMemoryBound(to: CChar.self)
                    let count = WinSDK.send(fd, address, Int32(bytes.count - offset), 0)
                    guard count > 0 else { throw Problem("send \(WSAGetLastError())") }
                    offset += Int(count)
                }
            }
        }

        private func read(_ count: Int) throws -> [UInt8] {
            var data = [UInt8](repeating: 0, count: count)
            try data.withUnsafeMutableBytes { bytes in
                var offset = 0
                while offset < count {
                    let address = bytes.baseAddress!.advanced(by: offset).assumingMemoryBound(to: CChar.self)
                    let n = recv(fd, address, Int32(count - offset), 0)
                    guard n > 0 else { throw Problem("recv \(WSAGetLastError())") }
                    offset += Int(n)
                }
            }
            return data
        }

        func headers() throws -> String {
            var request = [UInt8]()
            while !request.suffix(4).elementsEqual([13,10,13,10]) {
                guard request.count < 16_384 else { throw Problem("head too long") }
                request += try read(1)
            }
            return String(decoding: request, as: UTF8.self)
        }

        fileprivate func handshake() throws {
            let request = try headers()
            guard let line = request.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("sec-websocket-key:") }) else {
                throw Problem("missing upgrade header")
            }
            let key = line.dropFirst("sec-websocket-key:".count).trimmingCharacters(in: .whitespaces)
            var input = Array((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)
            var digest = [UInt8](repeating: 0, count: 20)
            var algorithm: BCRYPT_ALG_HANDLE?
            let status = "SHA1".withCString(encodedAs: UTF16.self) { BCryptOpenAlgorithmProvider(&algorithm, $0, nil, 0) }
            guard status == 0 else { throw Problem("SHA1 provider") }
            defer { BCryptCloseAlgorithmProvider(algorithm, 0) }
            let size = ULONG(input.count)
            guard BCryptHash(algorithm, nil, 0, &input, size, &digest, 20) == 0 else { throw Problem("accept header") }
            let accept = Data(digest).base64EncodedString()
            let response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
            try write(Array(response.utf8))
        }

        func frame(_ payload: [UInt8], opcode: UInt8 = 1, last: Bool = true) throws {
            var head = [opcode | (last ? 128 : 0)]
            if payload.count < 126 { head.append(UInt8(payload.count)) }
            else if payload.count <= 65535 {
                head.append(126)
                head += withUnsafeBytes(of: UInt16(payload.count).bigEndian, Array.init)
            } else {
                head.append(127)
                head += withUnsafeBytes(of: UInt64(payload.count).bigEndian, Array.init)
            }
            try write(head + payload)
        }

        func text(_ value: String) throws { try frame(Array(value.utf8)) }

        func next() throws -> (opcode: UInt8, data: [UInt8]) {
            let head = try read(2)
            guard head[1] & 128 != 0 else { throw Problem("missing client mask") }
            var count = Int(head[1] & 127)
            if count >= 126 {
                count = try read(count == 126 ? 2 : 8).reduce(0) { $0 << 8 | Int($1) }
            }
            guard (0...4_194_304).contains(count) else { throw Problem("unexpected frame size") }
            let mask = try read(4)
            let bytes = try read(count)
            return (head[0] & 15, bytes.enumerated().map { $0.element ^ mask[$0.offset % 4] })
        }

        func message() throws -> String {
            let (opcode, bytes) = try next()
            guard opcode == 1 else { throw Problem("expected text") }
            return String(decoding: bytes, as: UTF8.self)
        }

        func acknowledgeClose() throws {
            let (opcode, bytes) = try next()
            guard opcode == 8 else { throw Problem("expected close") }
            try frame(bytes, opcode: 8)
        }
    }
}
#endif
