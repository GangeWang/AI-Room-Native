// Copy into Tests/AIROOMNativeTests only for the supervised device run.
// The ordinary suite does not play audio or require a running VTube Studio.
import Foundation
import XCTest
import AIROOMCore
import AIROOMAppleStage

@MainActor
final class NativeMediaChecks: XCTestCase {
    private func sample(_ player: SpeechPlayer, text: String, interrupt: Bool) async throws -> Double {
        let start = Date()
        var levels: [Double] = []
        var stopAt: Date?
        await player.speak(text, character: LiveCharacterStage(agent: .codex), language: .english) { value in
            await MainActor.run {
                levels.append(value)
                if value > 0, interrupt, stopAt == nil {
                    stopAt = Date()
                    player.stop()
                }
            }
        }
        let end = Date()
        // The voice schedules its last closed-mouth callback on the main actor.
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(levels.allSatisfy { (0...1).contains($0) })
        XCTAssertTrue(levels.contains { $0 > 0 }, "no audio level reached playback")
        XCTAssertEqual(levels.last, 0)
        XCTAssertEqual(stopAt != nil, interrupt)
        if let stopAt { XCTAssertLessThan(end.timeIntervalSince(stopAt), 1) }
        let elapsed = end.timeIntervalSince(start)
        print("TTS_CHECK interrupted=\(interrupt) samples=\(levels.count) positive=\(levels.filter { $0 > 0 }.count) final=\(levels.last ?? -1) elapsed=\(elapsed)")
        return elapsed
    }

    func testSpeechEndsStopsAndCanSpeakAgain() async throws {
        let player = SpeechPlayer()
        defer { player.stop() }
        let short = "AI Room, audio check."
        let complete = try await sample(player, text: short, interrupt: false)
        XCTAssertGreaterThan(complete, 0.25)
        let stopped = try await sample(player, text: String(repeating: "AI Room cancellation test. ", count: 5),
                                       interrupt: true)
        XCTAssertLessThan(stopped, 4)
        let again = try await sample(player, text: "Audio resumed.", interrupt: false)
        XCTAssertGreaterThan(again, 0.25)
    }

    func testEachStudioRespondsClosesAndReconnects() async throws {
        // No authentication request, token, model change, camera or expression control.
        for port in [8001, 8002] {
            for attempt in 1...2 {
                let socket = WebSocketVTSTransport(port: port)
                defer { socket.close() }
                let id = "AIROOM\(port)QA\(attempt)"
                let request = VTSEnvelope(requestID: id, messageType: "APIStateRequest")
                try await socket.send(VTSProtocol.encode(request))
                let text = try await socket.receive()
                let response = try VTSProtocol.decode(text)
                XCTAssertEqual(response.requestID, id)
                let state = try VTSProtocol.payload(response, expecting: "APIStateResponse")
                XCTAssertEqual(state["active"]?.bool, true)
                socket.close()
                do {
                    _ = try await socket.receive()
                    XCTFail("received data after closing the WebSocket")
                } catch {
                    print("VTS_CHECK port=\(port) round=\(attempt) stateReply=true closed=true")
                }
            }
        }
    }
}
