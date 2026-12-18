import Foundation

/// Minimal MCP framing: JSON-RPC 2.0, one message per line on stdio.
public enum MCPWire {
    public static let fallbackProtocolVersion = "2025-06-18"

    public static func encode(_ object: [String: Any]) -> Data {
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data()
        data.append(0x0A)
        return data
    }

    public static func result(id: Any, _ result: [String: Any]) -> Data {
        encode(["jsonrpc": "2.0", "id": id, "result": result])
    }

    public static func error(id: Any, code: Int, message: String) -> Data {
        encode(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    public static func toolResult(_ text: String, isError: Bool = false) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": isError]
    }

    public static func initializeResult(requested: String?, server: String) -> [String: Any] {
        ["protocolVersion": requested ?? fallbackProtocolVersion,
         "capabilities": ["tools": ["listChanged": false]],
         "serverInfo": ["name": server, "version": "1"]]
    }
}
