import Foundation

/// The lines between the host and its client: UTF-8 JSON, one object each.
///
///     host    {"hello":{"protocol":1,"version":"…"}}
///     client  {"id":1,"call":"start","with":{…}}
///     host    {"id":1,"ok":…}  or  {"id":1,"error":{"code":"…","message":"…"}}
///     host    {"view":"desk","key":"claude","set":{…},"lists":{…}}
///     host    {"event":"…","with":{…}}
///
/// Dates are milliseconds since 1970. File paths use `/` on every system.
package enum HostWire {
    /// Raised whenever an older client could misread a line. Host and client ship together.
    package static let version = 1

    /// Each call uses a distinct nonnegative identifier for the lifetime of this connection.
    package struct Call: Decodable { package let id: Int, call: String }
    package struct With<Parameters: Decodable>: Decodable { package let with: Parameters }

    package static func decode<T: Decodable>(_ type: T.Type, from line: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try decoder.decode(type, from: line)
    }

    package static func encode(_ line: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        encoder.outputFormatting = .withoutEscapingSlashes
        return try encoder.encode(line)
    }
}

/// Any value inside a line. It goes through the encoder, so its dates are written like all others.
package struct WireValue: Encodable {
    package let value: any Encodable
    package init(_ value: any Encodable) { self.value = value }
    package func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        try box.encode(value)
    }
}

/// A call that was not carried out. The client decides by `code`; `message` is for the owner.
package struct HostError: Error, Encodable, Equatable {
    package let code: String, message: String
    package init(_ code: String, _ message: String = "") { self.code = code; self.message = message }

    static let badCall = HostError("badCall"), unknownCall = HostError("unknownCall"), notStarted = HostError("notStarted")
}

struct HelloLine: Encodable {
    struct Hello: Encodable {
        let version: String
        var `protocol` = HostWire.version
    }
    let hello: Hello
}
struct ReplyLine: Encodable { let id: Int, ok: WireValue }
struct ErrorLine: Encodable { let id: Int?, error: HostError }
struct EventLine: Encodable { let event: String, with: WireValue }
struct Nothing: Codable, Equatable {}
