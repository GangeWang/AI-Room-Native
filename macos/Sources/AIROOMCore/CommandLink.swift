import Foundation

/// Who is calling AI Room's command tools. AI Room decides this from the
/// secret a connection presents, never from what the connection claims.
public enum CommandCaller: Hashable, Sendable {
    case commander(room: UUID)
    case worker(room: UUID, task: UUID)

    public var server: CommandTools.Server {
        switch self {
        case .commander: return .command
        case .worker: return .worktree
        }
    }

    public var room: UUID {
        switch self {
        case .commander(let room), .worker(let room, _): return room
        }
    }
}

/// What a tool call answers: text for the agent, and whether it is an error.
public struct CommandToolReply: Equatable, Sendable {
    public var text: String
    public var isError: Bool
    public init(_ text: String, isError: Bool = false) {
        self.text = text
        self.isError = isError
    }
}

/// One JSON line on the local socket between AI Room and `airoom-command`.
public struct CommandLinkMessage: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// tool server → AI Room: the secret it was started with, and which tool set it serves.
        case hello
        /// tool server → AI Room: a tool call, with its arguments as a JSON object.
        case call
        /// AI Room → tool server: the answer to one call.
        case reply
    }
    public var kind: Kind
    public var secret: String?
    public var server: String?
    public var id: String?
    public var tool: String?
    /// The arguments as JSON text (an object).
    public var arguments: String?
    public var text: String?
    public var isError: Bool?

    public init(kind: Kind, secret: String? = nil, server: String? = nil, id: String? = nil, tool: String? = nil,
                arguments: String? = nil, text: String? = nil, isError: Bool? = nil) {
        self.kind = kind
        self.secret = secret
        self.server = server
        self.id = id
        self.tool = tool
        self.arguments = arguments
        self.text = text
        self.isError = isError
    }

    public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }
    public static func parse(_ line: Data) -> CommandLinkMessage? { try? JSONDecoder().decode(CommandLinkMessage.self, from: line) }

    /// The arguments as a dictionary; an empty one when missing or not an object.
    public var argumentObject: [String: Any] {
        guard let data = arguments?.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }
}

/// The MCP side of `airoom-command`: answers `initialize` and `tools/list`
/// itself and forwards each `tools/call` to AI Room, which does the work.
/// No tool runs in the agent's process; this only relays.
public final class CommandMCPBridge: @unchecked Sendable {
    public let server: CommandTools.Server
    public let english: Bool
    private let send: @Sendable (CommandLinkMessage) -> Bool
    private let output: @Sendable (Data) -> Void
    private let lock = NSLock()
    /// Calls sent to AI Room, by link ID, waiting for a reply: the MCP request ID to answer.
    private var pending: [String: Any] = [:]
    private var linkOpen: Bool

    /// `send` delivers a message to AI Room (false when the link is down);
    /// `output` writes one MCP message to stdout.
    public init(server: CommandTools.Server, english: Bool, linked: Bool,
                send: @escaping @Sendable (CommandLinkMessage) -> Bool, output: @escaping @Sendable (Data) -> Void) {
        self.server = server
        self.english = english
        self.linkOpen = linked
        self.send = send
        self.output = output
    }

    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }

    /// One MCP message from the agent's CLI.
    public func handle(_ message: [String: Any]) {
        guard let id = message["id"] else { return } // notifications need no reply
        switch message["method"] as? String {
        case "initialize":
            let requested = (message["params"] as? [String: Any])?["protocolVersion"] as? String
            output(MCPWire.result(id: id, MCPWire.initializeResult(requested: requested, server: "airoom-\(server.rawValue)")))
        case "tools/list":
            output(MCPWire.result(id: id, ["tools": CommandTools.definitions(server, english: english)]))
        case "tools/call":
            let params = message["params"] as? [String: Any] ?? [:]
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            let json = (try? JSONSerialization.data(withJSONObject: arguments)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            let linkID = UUID().uuidString
            lock.lock()
            let open = linkOpen
            if open { pending[linkID] = id }
            lock.unlock()
            guard open else {
                output(MCPWire.result(id: id, MCPWire.toolResult(unreachable, isError: true)))
                return
            }
            if !send(CommandLinkMessage(kind: .call, id: linkID, tool: params["name"] as? String ?? "", arguments: json)) {
                received(CommandLinkMessage(kind: .reply, id: linkID, text: unreachable, isError: true))
            }
        case "ping":
            output(MCPWire.result(id: id, [:]))
        default:
            output(MCPWire.error(id: id, code: -32601, message: "Method not found"))
        }
    }

    /// A message from AI Room.
    public func received(_ message: CommandLinkMessage) {
        guard message.kind == .reply, let linkID = message.id else { return }
        lock.lock()
        let requestID = pending.removeValue(forKey: linkID)
        lock.unlock()
        guard let requestID else { return }
        output(MCPWire.result(id: requestID, MCPWire.toolResult(message.text ?? "", isError: message.isError ?? false)))
    }

    /// AI Room went away: every waiting call is answered with an error.
    public func linkClosed() {
        lock.lock()
        linkOpen = false
        let waiting = pending
        pending = [:]
        lock.unlock()
        for (_, requestID) in waiting {
            output(MCPWire.result(id: requestID, MCPWire.toolResult(unreachable, isError: true)))
        }
    }

    private var unreachable: String {
        t("連不上 AI Room，這個工具現在不能用。請結束這一輪，向擁有者說明。",
          "AI Room cannot be reached, so this tool is unavailable. End your turn and tell the owner.")
    }
}
