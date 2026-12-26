#if os(Windows)
import AIROOMWindowsTransport
import Foundation
import XCTest

final class WindowsWebSocketTests: XCTestCase {
    func testServerSpeaksFirstAndUTF8SpansFragmentsAndReads() async throws {
        let peer = try LocalWebSocket()
        let hello = "開場 🪟" + String(repeating: "茶", count: 20_000)
        let server = peer.serve { stream in
            let bytes = Array(hello.utf8)
            try stream.frame(Array(bytes.prefix(1)), last: false)
            try stream.frame(Array(bytes.dropFirst()), opcode: 0)
            let command = try stream.message()
            try stream.frame(Array("回應".utf8), opcode: 2)
            try stream.acknowledgeClose()
            return command
        }
        let client = WebSocketVTSTransport(port: peer.port)
        defer { client.close() }
        let greeting = try await client.receive()
        XCTAssertEqual(greeting, hello)
        try await client.send("設定場景")
        let response = try await client.receive()
        XCTAssertEqual(response, "回應")
        client.close()
        client.close()
        let sent = try await server.value
        XCTAssertEqual(sent, "設定場景")
    }

    func testReadingBeforeTheFirstClientMessageDoesNotBlockSending() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { stream in
            let command = try stream.message()
            try stream.text("Hello")
            try stream.acknowledgeClose()
            return command
        }
        let client = WebSocketVTSTransport(port: peer.port)
        defer { client.close() }
        async let waiting = client.receive()
        try await client.send("authenticate")
        let received = try await waiting
        XCTAssertEqual(received, "Hello")
        client.close()
        let sent = try await server.value
        XCTAssertEqual(sent, "authenticate")
    }

    func testCloseInterruptsAnOutstandingReadAndSubsequentWritesFail() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { stream in
            try stream.text("connected")
            try stream.acknowledgeClose()
        }
        let client = WebSocketVTSTransport(port: peer.port)
        _ = try await client.receive()
        let reader = Task { try await client.receive() }
        try await Task.sleep(for: .milliseconds(60))
        let then = ContinuousClock.now
        client.close()
        do { _ = try await reader.value; XCTFail("pending receive should fail") } catch {}
        XCTAssertLessThan(then.duration(to: .now), .seconds(3))
        do { try await client.send("late"); XCTFail("closed") } catch {}
        try await server.value
    }

    func testCancelledReadDoesNotKeepListeningAfterTheCallerLeaves() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { stream in
            try stream.text("ready")
            try stream.acknowledgeClose()
        }
        let client = WebSocketVTSTransport(port: peer.port)
        defer { client.close() }
        _ = try await client.receive()
        let reader = Task { try await client.receive() }
        try await Task.sleep(for: .milliseconds(50))
        reader.cancel()
        do { _ = try await reader.value; XCTFail("pending receive did not cancel") } catch {}
        try await server.value
    }

    func testInterruptedMessageIsNotDeliveredOrRetried() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { stream in
            try stream.frame(Array("incomplete".utf8), last: false)
        }
        let client = WebSocketVTSTransport(port: peer.port)
        defer { client.close() }
        do { _ = try await client.receive(); XCTFail("unexpected partial text") } catch {}
        do { try await client.send("retry"); XCTFail("unexpected reconnect") } catch {}
        try await server.value
    }

    func testFourMiBExactlyIsAcceptedWithoutTruncation() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { stream in
            try stream.frame(Array(repeating: 97, count: 4_194_304))
            try stream.acknowledgeClose()
        }
        let client = WebSocketVTSTransport(port: peer.port)
        defer { client.close() }
        let answer = try await client.receive()
        XCTAssertEqual(answer.utf8.count, 4_194_304)
        client.close()
        try await server.value
    }

    func testAnOversizedMessageAcrossIndividuallySmallFramesIsRefused() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { stream in
            let piece = Array(repeating: UInt8(97), count: 262_144)
            for i in 0..<16 { try stream.frame(piece, opcode: i == 0 ? 1 : 0, last: false) }
            try stream.frame([98], opcode: 0)
            try stream.acknowledgeClose()
        }
        let client = WebSocketVTSTransport(port: peer.port)
        defer { client.close() }
        do { _ = try await client.receive(); XCTFail("over 4 MiB") }
        catch { XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum) }
        client.close()
        try await server.value
    }

    func testHTTPRedirectCannotForwardTheHandshakeToAnotherLocalPort() async throws {
        let target = try LocalWebSocket()
        let peer = try LocalWebSocket()
        let server = peer.serve(upgrade: false) { stream in
            _ = try stream.headers()
            let redirect = "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:\(target.port)/\r\nContent-Length: 0\r\n\r\n"
            try stream.write(Array(redirect.utf8))
        }
        let client = WebSocketVTSTransport(port: peer.port)
        defer { client.close() }
        do { try await client.send("local only"); XCTFail("accepted redirect") }
        catch { XCTAssertEqual((error as NSError).domain, "WinHTTP") }
        XCTAssertFalse(target.hasIncomingConnection())
        try await server.value
    }
}
#endif
