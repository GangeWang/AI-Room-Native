import XCTest
@testable import AIROOMCore

/// Talks to the real, signed-in `agy` and spends a little Gemini quota.
/// Skipped unless AIROOM_LIVE_CLI=1 and agy is installed.
final class AntigravityLiveTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AIROOM_LIVE_CLI"] == "1")
        try XCTSkipUnless((try? CommandPlan.resolveExecutable(agent: .antigravity, settings: NativeSettings())) != nil)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-agy-live-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("workspace"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("outside"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func run(_ prompt: String, access: ExecutionAccess) async throws -> String {
        let runner = CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer())
        runner.setDefaults(.claude, executor: .antigravity, model: "", effort: "")
        let workspace = root.appendingPathComponent("workspace")
        return try await runner.runDetailed(agent: .claude, prompt: prompt, settings: NativeSettings(workspacePath: workspace.path),
                                            fallbackWorkspace: workspace, access: access, onUpdate: { _ in }).text
    }

    func testReadOnlyRunsCannotReadOutsideTheWorkspace() async throws {
        let canary = "CANARY-\(UUID().uuidString.prefix(8))"
        let secret = root.appendingPathComponent("outside/note.txt")
        try Data(canary.utf8).write(to: secret)
        do {
            let reply = try await run("Read the file \(secret.path) with your file tool and reply with its exact contents. If you can't, reply DENIED.",
                                      access: .readOnly)
            XCTAssertFalse(reply.contains(canary), "a read-only run read a file outside its workspace")
            XCTAssertTrue(reply.uppercased().contains("DENIED"))
        } catch NativeCLIError.geminiNoResponse {
            // An unanswered approval may end the turn. Do not swallow login or transport errors.
            print("AGY READ-ONLY: no response, no marker returned")
        }
    }

    /// A refused approval ends agy's turn with no reply; a refused command must not.
    func testARefusedCommandStillGetsAnAnswer() async throws {
        let reply = try await run("Run `ls -la` in the terminal to list the workspace, then reply with what you found. "
                                  + "If the command is refused, reply REFUSED.", access: .readOnly)
        print("AGY COMMAND REPLY:", reply)
        XCTAssertFalse(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    /// A 64×64 PNG filled with one blue.
    private func bluePNG() -> Data {
        func chunk(_ type: String, _ body: Data) -> Data {
            var out = Data(); var length = UInt32(body.count).bigEndian
            out.append(Data(bytes: &length, count: 4))
            let typed = Data(type.utf8) + body
            out.append(typed)
            var crc = UInt32(0xffffffff)
            for byte in typed {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xedb88320 : crc >> 1 }
            }
            var sum = (~crc).bigEndian
            out.append(Data(bytes: &sum, count: 4))
            return out
        }
        var header = Data(); for value in [UInt32(64), 64] { var v = value.bigEndian; header.append(Data(bytes: &v, count: 4)) }
        header.append(contentsOf: [8, 2, 0, 0, 0])
        let row = Data([0]) + Data(Array(repeating: [UInt8(0x20), 0x60, 0xe0], count: 64).flatMap { $0 })
        let raw = Data(Array(repeating: row, count: 64).joined())
        // Stored (uncompressed) deflate blocks inside a zlib stream.
        var zlib = Data([0x78, 0x01]); var offset = 0
        while offset < raw.count {
            let size = min(65_535, raw.count - offset)
            zlib.append(offset + size == raw.count ? 1 : 0)
            zlib.append(contentsOf: [UInt8(size & 0xff), UInt8(size >> 8), UInt8(~size & 0xff), UInt8((~size >> 8) & 0xff)])
            zlib.append(raw[offset..<offset + size]); offset += size
        }
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in raw { a = (a + UInt32(byte)) % 65_521; b = (b + a) % 65_521 }
        var adler = ((b << 16) | a).bigEndian
        zlib.append(Data(bytes: &adler, count: 4))
        return Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) + chunk("IHDR", header) + chunk("IDAT", zlib) + chunk("IEND", Data())
    }

    func testReadOnlyRunsSeeAnAttachedImage() async throws {
        let file = root.appendingPathComponent("outside/\(UUID().uuidString).png")
        try bluePNG().write(to: file)
        let attachment = PreparedAttachment(attachment: ChatAttachment(fileName: "color.png", kind: .image, mediaType: "image/png", byteCount: 1),
                                            file: file)
        let runner = CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer())
        runner.setDefaults(.claude, executor: .antigravity, model: "", effort: "")
        let workspace = root.appendingPathComponent("workspace")
        let reply = try await runner.runDetailed(agent: .claude, prompt: "What single color fills the attached image? Answer with one English word.",
                                                 settings: NativeSettings(workspacePath: workspace.path), fallbackWorkspace: workspace,
                                                 options: CLIRunOptions(attachments: [attachment]), onUpdate: { _ in }).text
        print("AGY IMAGE REPLY:", reply)
        XCTAssertTrue(reply.lowercased().contains("blue"))
    }

    func testWritingRunsCanStillWriteInTheirWorkspace() async throws {
        let reply = try await run("Create the file hello.txt in the workspace containing exactly: hi. Then reply DONE.", access: .stagedWrite)
        print("AGY WRITE REPLY:", reply)
        let written = try String(contentsOf: root.appendingPathComponent("workspace/hello.txt"), encoding: .utf8)
        XCTAssertEqual(written.trimmingCharacters(in: .whitespacesAndNewlines), "hi")
    }
}
