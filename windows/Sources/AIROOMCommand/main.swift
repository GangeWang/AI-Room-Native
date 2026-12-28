import AIROOMCommandWire
import Foundation
import WinSDK

// The command room's tools on Windows: the MCP server a commander's or worker's own agent CLI
// starts (stdio). It does no work itself; every tool call goes to AI Room over a named pipe,
// after presenting the secret AI Room gave this caller, and the answer is passed back.
//
// The Mac has its own entry in macos/Sources/AIROOMCommand. Only the ends differ: the standard
// handles are read and written directly here, past the C runtime, which would change line ends.
// stdout is the MCP channel; nothing else may ever be written to it.

func write(_ data: Data, to stream: DWORD) -> Bool {
    guard let handle = GetStdHandle(stream), handle != INVALID_HANDLE_VALUE else { return false }
    return data.withUnsafeBytes { bytes in
        var offset = 0
        while offset < bytes.count {
            var count: DWORD = 0
            guard WriteFile(handle, bytes.baseAddress! + offset, DWORD(bytes.count - offset), &count, nil), count > 0 else { return false }
            offset += Int(count)
        }
        return true
    }
}
func note(_ text: String) { _ = write(Data("[airoom-command] \(text)\n".utf8), to: STD_ERROR_HANDLE) }

let arguments = CommandLine.arguments
func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}
guard let serverName = option("--server"), let server = CommandTools.Server(rawValue: serverName),
      let pipePath = option("--socket") else {
    note("usage: airoom-command --server command|worktree --socket <path> [--english]")
    exit(64)
}
let secret = ProcessInfo.processInfo.environment[CommandLinkMessage.secretVariable] ?? ""

let outputLock = NSLock()
let link = CommandLinkClient(path: pipePath, secret: secret, server: server)
let bridge = CommandMCPBridge(
    server: server, english: arguments.contains("--english"),
    send: { message in link.send(message) },
    output: { data in outputLock.withLock { _ = write(data, to: STD_OUTPUT_HANDLE) } })
link.onReply = { bridge.received($0) }
link.onLost = { bridge.linkLost($0) }
if !link.connect() { note("cannot reach AI Room at \(pipePath); tool calls will fail until it can be reached") }

// MCP on stdin, one JSON message per line. Calls are relayed without waiting,
// so `wait` on one task never holds up another call.
let input = GetStdHandle(STD_INPUT_HANDLE)
var buffer = Data()
var chunk = [UInt8](repeating: 0, count: 65_536)
while true {
    var count: DWORD = 0
    guard ReadFile(input, &chunk, DWORD(chunk.count), &count, nil), count > 0 else { break }
    buffer.append(contentsOf: chunk[0..<Int(count)])
    while let newline = buffer.firstIndex(of: 0x0A) {
        let line = Data(buffer[buffer.startIndex..<newline])
        buffer.removeSubrange(buffer.startIndex...newline)
        if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { bridge.handle(object) }
    }
}
// The agent's CLI closed us.
link.close()
exit(0)
