import Foundation
import AIROOMCore

// The command room's tools: the MCP server a commander's or worker's own
// agent CLI starts (stdio). It does no work itself; every tool call is
// relayed to AI Room over a local socket, after presenting the secret AI Room
// gave this caller, and AI Room's answer is passed back.
//
// stdout is the MCP channel. Nothing else may ever be written to it.

setvbuf(stderr, nil, _IONBF, 0)
_ = signal(SIGPIPE, SIG_IGN)
func note(_ text: String) { FileHandle.standardError.write(Data("[airoom-command] \(text)\n".utf8)) }

let arguments = CommandLine.arguments
func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}
guard let serverName = option("--server"), let server = CommandTools.Server(rawValue: serverName),
      let socketPath = option("--socket") else {
    note("usage: airoom-command --server command|worktree --socket <path> [--english]")
    exit(64)
}
let secret = ProcessInfo.processInfo.environment[CommandHub.secretVariable] ?? ""

let outputLock = NSLock()
let link = LineSocket.connect(to: socketPath)
if link == nil { note("cannot reach AI Room at \(socketPath); every tool call will fail") }
let bridge = CommandMCPBridge(
    server: server, english: arguments.contains("--english"), linked: link != nil,
    send: { message in link?.send(message.encoded()) ?? false },
    output: { data in
        outputLock.lock(); defer { outputLock.unlock() }
        FileHandle.standardOutput.write(data)
    })

if let link {
    link.send(CommandLinkMessage(kind: .hello, secret: secret, server: server.rawValue).encoded())
    Thread {
        link.readLines { line in if let message = CommandLinkMessage.parse(line) { bridge.received(message) } }
        bridge.linkClosed()
    }.start()
}

// MCP on stdin, one JSON message per line. Calls are relayed without waiting,
// so `wait` on one task never holds up another call.
var buffer = Data()
var chunk = [UInt8](repeating: 0, count: 65_536)
while true {
    let count = read(STDIN_FILENO, &chunk, chunk.count)
    if count <= 0 { break }
    buffer.append(contentsOf: chunk[0..<count])
    while let newline = buffer.firstIndex(of: 0x0A) {
        let line = Data(buffer[buffer.startIndex..<newline])
        buffer.removeSubrange(buffer.startIndex...newline)
        if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { bridge.handle(object) }
    }
}
// The agent's CLI closed us.
link?.close()
exit(0)
