import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

/// The live show's body link, end to end: the real hub and the real
/// `airoom-body` executable (built next to this test bundle), spoken to over
/// MCP the way a member's CLI does. No VTube Studio and no speech: the body
/// has port 0 and only `describe_body` is called.
final class LiveBodyHubTests: XCTestCase {
    private var bodyExecutable: URL {
        Bundle(for: LiveBodyHubTests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("airoom-body")
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [[String: Any]] = []
        func add(_ item: [String: Any]) { lock.lock(); items.append(item); lock.unlock() }
        func answer(_ id: Int) -> [String: Any]? { lock.lock(); defer { lock.unlock() }; return items.first { $0["id"] as? Int == id } }
    }

    private struct Body {
        let process: Process
        let input: FileHandle
        let lines: Lines
        func send(_ object: [String: Any]) throws {
            var data = try JSONSerialization.data(withJSONObject: object)
            data.append(0x0A)
            input.write(data)
        }
        func stop() { try? input.close(); process.waitUntilExit() }
    }

    @MainActor
    private func startBody(member: MemberID, hub: LiveBodyHub, secret: String) throws -> Body {
        let process = Process()
        process.executableURL = bodyExecutable
        process.arguments = ["--member", member.rawValue, "--socket", hub.path]
        process.environment = ["AIROOM_BODY_SECRET": secret]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let lines = Lines()
        let handle = output.fileHandleForReading
        Thread {
            var buffer = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { return }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[buffer.startIndex..<newline])
                    buffer.removeSubrange(buffer.startIndex...newline)
                    if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { lines.add(object) }
                }
            }
        }.start()
        return Body(process: process, input: input.fileHandleForWriting, lines: lines)
    }

    private func describe(_ body: Body, id: Int) async throws -> String {
        try body.send(["jsonrpc": "2.0", "id": id, "method": "tools/call", "params": ["name": "describe_body", "arguments": [:]]])
        for _ in 0..<100 {
            if let answer = body.lines.answer(id),
               let text = ((answer["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String {
                return text
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("describe_body did not answer")
        return ""
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("timed out")
    }

    @MainActor
    func testABodyWithTheSecretGetsItsSettingsAndTheFloor() async throws {
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bodyExecutable.path), "airoom-body was not built")
        let config = LiveBodyConfig(member: "claude", displayName: "Claude", port: 0, token: "", plugin: "AIROOM Native (claude)",
                                    mouthParameter: "MouthOpen", voiceIdentifier: "", speechRate: 0.5, pitch: 1, english: false,
                                    arms: [])
        let hub = try LiveBodyHub(configs: [.claude: config])
        defer { hub.stop() }
        let attributes = try FileManager.default.attributesOfItem(atPath: hub.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        let impostor = try startBody(member: .claude, hub: hub, secret: "guess")
        let stranger = try startBody(member: .codex, hub: hub, secret: hub.secret)
        let body = try startBody(member: .claude, hub: hub, secret: hub.secret)
        defer { impostor.stop(); stranger.stop(); body.stop() }
        try body.send(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]])
        try await waitFor { hub.connected == [.claude] }

        let before = try await describe(body, id: 2)
        XCTAssertTrue(before.contains("沒有 Live2D 模型"), "The body got its settings (port 0): \(before)")
        XCTAssertTrue(before.contains("不在你手上"))
        hub.setFloor(.claude)
        try await Task.sleep(nanoseconds: 300_000_000)
        let after = try await describe(body, id: 3)
        XCTAssertTrue(after.contains("在你手上，可以 say"), after)
        XCTAssertEqual(hub.connected, [.claude], "A wrong secret or a member without settings is not let in.")

        hub.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: hub.path))
    }
}
