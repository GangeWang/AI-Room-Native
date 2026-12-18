import Foundation

/// What AI Room does with OBS during a show.
public struct OBSSettings: Codable, Equatable, Sendable {
    public enum Output: String, Codable, CaseIterable, Sendable {
        /// AI Room only fills its scene; the user starts and stops OBS.
        case none
        case record
        case stream
        case streamAndRecord

        public var records: Bool { self == .record || self == .streamAndRecord }
        public var streams: Bool { self == .stream || self == .streamAndRecord }
    }

    public var enabled: Bool
    public var port: Int
    /// The obs-websocket server password (OBS → Tools → WebSocket Server Settings).
    /// Stored with the encrypted state, like the VTube Studio tokens.
    public var password: String
    public var output: Output
    /// The chat panel: every spoken line, host cut-in and audience comment.
    public var notes: Bool

    public init(enabled: Bool = false, port: Int = 4455, password: String = "", output: Output = .none,
                notes: Bool = true) {
        self.enabled = enabled
        self.port = min(65_535, max(1_024, port))
        self.password = String(password.prefix(256))
        self.output = output
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey { case enabled, port, password, output, notes }
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(enabled: try box.decodeIfPresent(Bool.self, forKey: .enabled) ?? false,
                  port: try box.decodeIfPresent(Int.self, forKey: .port) ?? 4455,
                  password: try box.decodeIfPresent(String.self, forKey: .password) ?? "",
                  output: (try? box.decodeIfPresent(Output.self, forKey: .output)) ?? Output.none,
                  notes: try box.decodeIfPresent(Bool.self, forKey: .notes) ?? true)
    }
}
