import Foundation

/// The calls a client can make, by name. A page adds its own.
@MainActor
package final class HostCommands {
    typealias Reply = @MainActor (Result<any Encodable, Error>) -> Void

    enum Handler {
        case now((Data) throws -> any Encodable)
        /// Takes its time without holding up the calls after it.
        case later((Data) async throws -> any Encodable)
        /// Capture the current data in receive order, but reply only after
        /// storage finishes. A later call may edit that same data.
        case queued((Data, @escaping Reply) throws -> Void)
    }
    private var handlers: [String: Handler] = [:]

    func handler(for name: String) -> Handler? { handlers[name] }

    package func onAsk<P: Decodable>(_ name: String, _ body: @escaping (P) throws -> any Encodable) {
        handlers[name] = .now { try body(Self.parameters($0)) }
    }

    package func on<P: Decodable>(_ name: String, _ body: @escaping (P) throws -> Void) {
        handlers[name] = .now { try body(Self.parameters($0)); return Nothing() }
    }

    package func onLater<P: Decodable>(_ name: String, _ body: @escaping (P) async throws -> any Encodable) {
        handlers[name] = .later { try await body(Self.parameters($0)) }
    }

    func onQueued<P: Decodable>(_ name: String, _ body: @escaping (P, @escaping Reply) throws -> Void) {
        handlers[name] = .queued { try body(Self.parameters($0), $1) }
    }

    private static func parameters<P: Decodable>(_ line: Data) throws -> P {
        do { return try HostWire.decode(HostWire.With<P>.self, from: line).with }
        catch { throw HostError.badCall }
    }
}
