import Foundation

/// One official program's read-only usage conversation: how it is launched, what is said
/// first, and what each line it prints means. The reader owns the process and the clock.
protocol QuotaWire {
    var arguments: [String] { get }
    /// Sent as soon as the process is running.
    var opening: [[String: Any]] { get }
    var windows: [QuotaWindow] { get }
    var finished: Bool { get }
    var failed: Bool { get }
    /// Reads one line; returns what to send back.
    mutating func receive(_ line: String) -> [[String: Any]]
}

private func packet(_ line: String) -> [String: Any]? {
    line.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
}

/// Codex's App Server: the usual handshake, then one rate-limit read. Requests from its side are refused.
struct CodexQuotaWire: QuotaWire {
    let arguments = ["app-server", "--listen", "stdio://"]
    let opening: [[String: Any]] = [["id": 1, "method": "initialize", "params": [
        "clientInfo": ["name": "airoom_native", "title": "AI Room Native", "version": "0.3.0"]
    ]]]
    private(set) var windows: [QuotaWindow] = []
    private(set) var finished = false
    private(set) var failed = false
    private var initialized = false

    mutating func receive(_ line: String) -> [[String: Any]] {
        guard let value = packet(line) else { return [] }
        // Codex numbers its requests separately from ours: look at what a line is before its id.
        if value["method"] != nil {
            guard let id = value["id"] else { return [] }
            return [["id": id, "error": ["code": -32601, "message": "Read-only usage query"]]]
        }
        if !initialized, value["id"] as? Int == 1 {
            guard value["error"] == nil else { failed = true; return [] }
            initialized = true
            return [["method": "initialized"], ["id": 2, "method": "account/rateLimits/read", "params": [String: Any]()]]
        }
        // The query goes out with the handshake's reply, so an earlier answer belongs to nothing we asked.
        if initialized, value["id"] as? Int == 2 {
            if value["error"] != nil { failed = true }
            else { windows = QuotaProjection.codex(value["result"]); finished = true }
        }
        return []
    }
}

/// Claude Code's print mode. It explicitly verifies the built-in /usage command
/// before sending it, and refuses tool requests.
struct ClaudeQuotaWire: QuotaWire {
    let arguments = [
        "--restricted", "-p", "--verbose", "--input-format", "stream-json", "--output-format", "stream-json",
        "--no-session-persistence", "--tools", "", "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}"
    ]
    var opening: [[String: Any]] {
        [["type": "control_request", "request_id": requestID, "request": ["subtype": "initialize"]]]
    }
    private(set) var windows: [QuotaWindow] = []
    private(set) var finished = false
    private(set) var failed = false
    private(set) var sentQuery = false
    private let requestID: String

    init(requestID: String = UUID().uuidString) { self.requestID = requestID }

    mutating func receive(_ line: String) -> [[String: Any]] {
        guard let value = packet(line) else { return [] }
        let kind = value["type"] as? String
        if kind == "control_response", let response = value["response"] as? [String: Any],
           response["request_id"] as? String == requestID && !sentQuery {
            let supported = (response["response"] as? [String: Any])?["commands"] as? [[String: Any]] ?? []
            guard response["subtype"] as? String == "success",
                  supported.contains(where: { $0["name"] as? String == "usage" && $0["builtin"] as? Bool == true }) else {
                failed = true; return []
            }
            sentQuery = true
            return [["type": "user", "uuid": UUID().uuidString, "parent_tool_use_id": NSNull(), "session_id": "",
                     "message": ["role": "user", "content": "/usage"]]]
        }
        if kind == "control_request" {
            failed = true
            return [["type": "control_response", "response": ["subtype": "error", "request_id": value["request_id"] ?? "", "error": "Usage query does not permit tools"]]]
        }
        if sentQuery && kind == "assistant" {
            let message = value["message"] as? [String: Any] ?? [:]
            let content = message["content"] as? [[String: Any]] ?? []
            if content.contains(where: { $0["type"] as? String == "tool_use" }) { failed = true; return [] }
            if let report = value["usage_report"] { windows = QuotaProjection.claude(report) }
        }
        if sentQuery && kind == "result" {
            let ok = value["subtype"] as? String == "success" && value["is_error"] as? Bool != true &&
                value["local_command"] as? String == "usage" && (value["num_turns"] as? Int) == 0
            if ok { finished = true } else { failed = true }
        }
        return []
    }
}
