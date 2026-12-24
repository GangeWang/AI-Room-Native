import Foundation
import XCTest
@testable import AIROOMCore

/// Use only the production stage rules, with deterministic device callbacks.
final class PortableMediaTests: XCTestCase {
    func testRotatedAndFractionalCropBoxesKeepTheirCenter() throws {
        let upright = try XCTUnwrap(PDFPageLayout(width: 400, height: 199, rotation: 180))
        XCTAssertEqual([upright.width, upright.height], [1800, 896])
        XCTAssertEqual(upright.scale, 4.5)
        XCTAssertEqual(upright.offsetX, 0)
        XCTAssertEqual(upright.offsetY, 0.25)
        for rotation in [90, 270, -90] {
            let rotated = try XCTUnwrap(PDFPageLayout(width: 400, height: 199, rotation: rotation))
            XCTAssertEqual([rotated.width, rotated.height], [896, 1800])
            XCTAssertEqual([rotated.pageWidth, rotated.pageHeight], [199, 400])
            XCTAssertEqual(rotated.offsetX, 0.25)
            XCTAssertEqual(rotated.offsetY, 0)
        }
        let narrow = try XCTUnwrap(PDFPageLayout(width: 6_000, height: 0.01, rotation: 0))
        XCTAssertEqual([narrow.width, narrow.height], [1800, 1])
    }

    func testInvalidPageDimensionsCannotReachDrawing() {
        for bad in [0.0, -1, .infinity, -.infinity, .nan] {
            XCTAssertNil(PDFPageLayout(width: bad, height: 10, rotation: 0))
            XCTAssertNil(PDFPageLayout(width: 10, height: bad, rotation: 90))
        }
        XCTAssertNil(PDFPageLayout(width: .leastNonzeroMagnitude, height: .leastNonzeroMagnitude, rotation: 0))
    }

    @MainActor
    private final class Voice: SpeechPlaying {
        var phrases: [String] = []
        var stops = 0
        var onPhrase: (() -> Void)?
        func stop() { stops += 1 }
        func speak(_ text: String, character: LiveCharacterStage, language: InterfaceLanguage,
                   onMouth: @escaping (Double) async -> Void) async {
            phrases.append(text)
            onPhrase?()
            await onMouth(0.4)
            await onMouth(0)
        }
    }

    @MainActor
    private func director(_ voice: Voice, _ launcher: VTubeStudioLauncher) -> LiveStageDirector {
        LiveStageDirector(speech: voice, launcher: launcher, makeClient: { XCTFail("unexpected VTS client")
            return VTubeStudioClient(makeTransport: { _ in Link() })
        })
    }

    @MainActor
    func testStageOrdersSpeechAndStopsBeforeTheNextLine() async {
        let voice = Voice()
        let launcher = VTubeStudioLauncher(isListening: { _ in false }, launch: { _ in XCTFail() })
        let stage = director(voice, launcher)
        let events = ["one", "two"].enumerated().map {
            LiveEvent(turnID: UUID(), sequence: $0.offset, speaker: .claude, utterance: $0.element, emotion: .neutral)
        }
        voice.onPhrase = { [weak stage] in
            XCTAssertEqual(stage?.speaking, .claude)
            XCTAssertEqual(stage?.subtitle, "one")
            stage?.stop()
        }
        await stage.perform(events.reversed(), stage: LiveStageSettings(speechEnabled: true), language: .english)
        XCTAssertEqual(voice.stops, 1)
        XCTAssertEqual(voice.phrases, ["one"])
        XCTAssertNil(stage.speaking)
        voice.onPhrase = nil
        await stage.perform(events, stage: LiveStageSettings(speechEnabled: true), language: .english)
        XCTAssertEqual(voice.phrases, ["one", "one", "two"])
        XCTAssertEqual(stage.subtitle, "two")
    }

    @MainActor
    func testNoInstalledStudioNeverLaunchesOrCallsCompletion() {
        let launcher = VTubeStudioLauncher(isListening: { _ in XCTFail(); return false }, launch: { _ in XCTFail() })
        let stage = director(Voice(), launcher)
        stage.launchVTubeStudio(ports: [8001]) { XCTFail("no app") }
        XCTAssertNil(stage.launchStatus)
        XCTAssertEqual(stage.lastWarning, .launcher(.notInstalled))
    }

    private final class Ports: @unchecked Sendable {
        private let lock = NSLock()
        private var active = Set([8001])
        private var attempts = 0
        func launched() { lock.withLock { attempts += 1; active.insert(8001 + attempts) } }
        func open(_ port: Int) -> Bool { lock.withLock { active.contains(port) } }
        var count: Int { lock.withLock { attempts } }
    }

    @MainActor
    func testHostLaunchIsOrderedSingleFlightAndSkipsOpenPorts() async {
        let ports = Ports()
        let url = URL(fileURLWithPath: "/fixture/studio")
        let launcher = VTubeStudioLauncher(locate: { url }, isListening: { ports.open($0) },
                                           launch: { XCTAssertEqual($0, url); ports.launched() },
                                           sleep: { _ in XCTFail("immediate fixture") })
        let stage = director(Voice(), launcher)
        var states: [LiveStageLaunch] = []
        stage.onChange = { [weak stage] in
            if let state = stage?.launchStatus, states.last != state { states.append(state) }
        }
        let done = expectation(description: "one completed launch")
        stage.launchVTubeStudio(ports: [8003, 8001, 8002, 8003]) { done.fulfill() }
        XCTAssertEqual(stage.launchStatus, .checking)
        stage.launchVTubeStudio(ports: [8004]) { XCTFail("overlap") }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertNil(stage.lastWarning)
        XCTAssertNil(stage.launchStatus)
        XCTAssertEqual(ports.count, 2)
        XCTAssertEqual(states, [.checking, .opening(port: 8002), .opening(port: 8003)])
    }

    func testTimeoutReportsTheMissingPortAndNeverStartsTheNext() async {
        let ports = Ports()
        let launcher = VTubeStudioLauncher(isListening: { _ in false }, launch: { _ in ports.launched() }, sleep: { _ in })
        do {
            _ = try await launcher.start(ports: [8003, 8002], app: URL(fileURLWithPath: "/fixture/studio"), timeout: 1)
            XCTFail("expected timeout")
        } catch {
            XCTAssertEqual(error as? VTubeStudioLauncher.Failure, .portNeverOpened(8002))
        }
        XCTAssertEqual(ports.count, 1)
    }

    private final class Link: VTSTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var closed = false
        private var inbox: [String] = []
        private var waiting: CheckedContinuation<String, Error>?
        var didClose: Bool { lock.withLock { closed } }
        func send(_ text: String) async throws {
            let request = try VTSProtocol.decode(text)
            let reply: VTSEnvelope
            switch request.messageType {
            case "AuthenticationRequest":
                reply = VTSEnvelope(requestID: request.requestID, messageType: "AuthenticationResponse",
                                    data: .object(["authenticated": .bool(true)]))
            case "CurrentModelRequest":
                reply = VTSEnvelope(requestID: request.requestID, messageType: "CurrentModelResponse",
                                    data: .object(["modelLoaded": .bool(true), "modelName": .string("fixture"), "modelID": .string("model")]))
            default:
                XCTFail(request.messageType)
                throw VTSError.unexpectedResponse(request.messageType)
            }
            let response = try VTSProtocol.encode(reply)
            lock.withLock {
                if let pending = waiting {
                    waiting = nil
                    pending.resume(returning: response)
                } else { inbox.append(response) }
            }
        }
        func receive() async throws -> String {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    if closed { continuation.resume(throwing: VTSError.disconnected) }
                    else if !inbox.isEmpty { continuation.resume(returning: inbox.removeFirst()) }
                    else { waiting = continuation }
                }
            }
        }
        func close() {
            lock.withLock {
                closed = true
                waiting?.resume(throwing: VTSError.disconnected)
                waiting = nil
            }
        }
    }

    func testDisconnectClearsAuthenticationAndClosesExactlyTheInjectedLink() async throws {
        let link = Link()
        let client = VTubeStudioClient(makeTransport: { port in XCTAssertEqual(port, 8002); return link })
        let state = try await client.connect(port: 8002, token: "fixture", plugin: "offline", mayAsk: false)
        XCTAssertEqual(state.model.id, "model")
        let authenticated = await client.authenticated
        XCTAssertTrue(authenticated)
        await client.setOnConnectionLost { XCTFail("explicit disconnect must not reconnect") }
        await client.disconnect()
        let after = await client.authenticated
        XCTAssertFalse(after)
        XCTAssertTrue(link.didClose)
    }
}
