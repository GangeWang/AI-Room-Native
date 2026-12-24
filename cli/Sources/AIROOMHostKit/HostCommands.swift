import Foundation

/// The calls a client can make, by name. A page adds its own.
@MainActor
package final class HostCommands {
    enum Handler {
        case now((Data) throws -> any Encodable)
        /// Takes its time without holding up the calls after it.
        case later((Data) async throws -> any Encodable)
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

    private static func parameters<P: Decodable>(_ line: Data) throws -> P {
        do { return try HostWire.decode(HostWire.With<P>.self, from: line).with }
        catch { throw HostError.badCall }
    }
}
