import Foundation

public protocol VTSTransport: AnyObject, Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> String
    func close()
}

#if canImport(Darwin)
public final class WebSocketVTSTransport: VTSTransport, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    /// Loopback only; the port is the one shown in VTS → Settings → "Start API".
    public convenience init(port: Int) {
        self.init(url: URL(string: "ws://127.0.0.1:\(min(65_535, max(1_024, port)))")!)
    }
    /// Any loopback WebSocket (OBS uses this too).
    public init(url: URL) {
        task = URLSession(configuration: .ephemeral).webSocketTask(with: url)
        task.maximumMessageSize = 4 * 1024 * 1024
        task.resume()
    }
    public func send(_ text: String) async throws { try await task.send(.string(text)) }
    public func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: return ""
        }
    }
    public func close() { task.cancel(with: .normalClosure, reason: nil) }
}
#endif
