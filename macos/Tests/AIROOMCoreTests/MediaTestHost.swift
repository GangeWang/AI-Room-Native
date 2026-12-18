import Foundation
import XCTest
@testable import AIROOMCore

/// Disconnected services for shared tests. Any unexpected use fails the test
/// instead of reaching an installed synthesizer or a real socket.
@MainActor
enum MediaTestHost {
    private final class NoVoice: SpeechPlaying {
        func stop() {}
        func speak(_ text: String, character: LiveCharacterStage, language: InterfaceLanguage,
                   onMouth: @escaping (Double) async -> Void) async { XCTFail("unexpected speech") }
    }

    private final class NoConnection: VTSTransport {
        func close() {}
        func receive() async throws -> String { throw VTSError.disconnected }
        func send(_ text: String) async throws { XCTFail("unexpected send"); throw VTSError.disconnected }
    }

    static func stage(speech: (any SpeechPlaying)? = nil, launcher: VTubeStudioLauncher? = nil,
                      makeClient: @escaping () -> VTubeStudioClient = {
                          VTubeStudioClient(makeTransport: { _ in NoConnection() })
                      }) -> LiveStageDirector {
        let missing = VTubeStudioLauncher(isListening: { _ in false }, launch: { _ in XCTFail("unexpected launch") })
        return LiveStageDirector(speech: speech ?? NoVoice(), launcher: launcher ?? missing, makeClient: makeClient)
    }

    static func obs() -> OBSClient { OBSClient(makeTransport: { _ in NoConnection() }) }
}
