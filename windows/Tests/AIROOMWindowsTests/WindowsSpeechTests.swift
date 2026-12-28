#if os(Windows)
import AIROOMIdentity
@testable import AIROOMWindowsSpeech
import AIROOMStage
import Foundation
import XCTest

/// Never opens the default audio device. The integration case reads Windows
/// synthesized samples; the player tests supply both the clock and output.
@MainActor
final class WindowsSpeechTests: XCTestCase {
    private final class FakeDevice: SpeechOutput {
        var samples = [0, 320, 640], stopped = false
        var position: Int? {
            get throws { try WaveDevice.sample(samples.isEmpty ? -1 : Int64(samples.removeFirst())) }
        }
        func stop() { stopped = true }
    }

    private func fixture() -> Data {
        func u16(_ value: UInt16) -> Data { withUnsafeBytes(of: value.littleEndian, Data.init(_:)) }
        func u32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian, Data.init(_:)) }
        var pcm = Data(repeating: 0, count: 640)
        for sample: UInt16 in [12_000, 6_000] {
            for _ in 0..<320 { pcm += u16(sample) }
        }
        var chunks = Data("WAVEfmt ".utf8)
        chunks += u32(16) + u16(1) + u16(1)
        chunks += u32(9600) + u32(19_200)
        chunks += u16(2) + u16(16)
        chunks += Data("JUNK".utf8) + u32(3) + Data([1, 2, 3, 0])
        chunks += Data("data".utf8) + u32(UInt32(pcm.count)) + pcm
        return Data("RIFF".utf8) + u32(UInt32(chunks.count)) + chunks
    }

    func testWindowsSynthesizesSamplesWithoutPlayingThem() async throws {
        let list = SpeechPlayer.voices()
        let voice = list.first { $0.language.hasPrefix("en") } ?? list.first
        let line = Utterance("Play a test.", character: LiveCharacterStage(agent: .claude, voiceIdentifier: voice?.id ?? ""), language: .english)
        do {
            let audio = try await WindowsSpeech.synthesize(line)
            XCTAssertGreaterThan(audio.samples.count, audio.rate / 20)
            XCTAssertTrue(audio.levels().contains { $0 > 0 })
            print("Windows speech: \(list.count) supported voices, \(audio.rate) Hz, \(audio.samples.count) samples, device unopened")
        } catch {
            // A reduced Windows image with no voices must fail closed.
            XCTAssertTrue(list.isEmpty, "An installed voice should synthesize audio: \(error)")
            XCTAssertEqual(error as? SpeechFailure, .synthesis)
            print("Windows speech: no supported voices, synthesis unavailable, device unopened")
        }
    }

    func testVoiceSelectionAndRateStayCompatibleWithEarlierWindowsVersions() {
        let stored = LiveCharacterStage(agent: .claude, voiceIdentifier: "saved-id", speechRate: 0.3, pitch: 1.3)
        let line = Utterance("Hello! https://example.invalid", character: stored, language: .english)
        XCTAssertEqual(line.text, "Hello!")
        XCTAssertEqual(line.language, "en-US")
        XCTAssertEqual(line.voice, "saved-id")
        XCTAssertEqual(line.pitch, 1.3)
        XCTAssertEqual(line.rate, 0.85, accuracy: 0.00001)
        let fast = Utterance("試音", character: .init(agent: .codex, speechRate: 0.65), language: .zhTW)
        XCTAssertEqual(fast.language, "zh-TW")
        XCTAssertEqual(fast.rate, 2.0, accuracy: 0.00001)
    }

    func testPlaybackPositionDrivesTheMouthAndTheLastFrameClosesIt() async throws {
        let sample = try XCTUnwrap(SpeechAudio(wave: fixture()))
        let fake = FakeDevice()
        let player = SpeechPlayer(render: { _ in sample }, play: { _ in fake })
        var levels = [Double]()
        await player.speak("Hello", character: .init(agent: .claude), language: .english) { levels.append($0) }
        XCTAssertEqual(levels, [0, 1, LipSync.mouth(level: 6_000, peak: 12_000), 0])
        XCTAssertTrue(fake.stopped)
        XCTAssertNil(player.lastFailure)
    }

    func testStopDoesNotLetAnotherBufferThroughAndClosesTheMouth() async throws {
        let sample = try XCTUnwrap(SpeechAudio(wave: fixture()))
        let fake = FakeDevice()
        fake.samples = [320, 640]
        let player = SpeechPlayer(render: { _ in sample }, play: { _ in fake })
        var levels = [Double]()
        await player.speak("試試", character: .init(agent: .codex), language: .zhTW) { level in
            levels.append(level)
            if level > 0 { player.stop() }
        }
        XCTAssertEqual(levels, [1, 0])
        XCTAssertTrue(fake.stopped)
        XCTAssertEqual(fake.samples, [640])
        XCTAssertNil(player.lastFailure)
    }

    func testPlaybackDeviceFailureDoesNotReportCompletionAndCanRecover() async throws {
        let sample = try XCTUnwrap(SpeechAudio(wave: fixture()))
        let lost = FakeDevice(), recovered = FakeDevice()
        lost.samples = [320, -2, 640]
        recovered.samples = [320, -1, 640]
        var devices = [lost, recovered]
        let player = SpeechPlayer(render: { _ in sample }, play: { _ in devices.removeFirst() })
        var levels = [Double]()
        await player.speak("斷線", character: .init(agent: .codex), language: .zhTW) { levels.append($0) }
        XCTAssertEqual(player.lastFailure, .output)
        XCTAssertEqual(levels, [1, 0])
        XCTAssertTrue(lost.stopped)
        XCTAssertEqual(lost.samples, [640])
        await player.speak("重試", character: .init(agent: .codex), language: .zhTW) { levels.append($0) }
        XCTAssertNil(player.lastFailure)
        XCTAssertEqual(levels, [1, 0, 1, 0])
        XCTAssertTrue(recovered.stopped)
        XCTAssertEqual(recovered.samples, [640])
    }

    func testPlaybackOpenFailureIsReportedBeforeTheFirstFrame() async throws {
        let sample = try XCTUnwrap(SpeechAudio(wave: fixture()))
        let player = SpeechPlayer(render: { _ in sample }, play: { _ in throw SpeechFailure.output })
        var levels = [Double]()
        await player.speak("裝置無法開啟", character: .init(agent: .codex), language: .zhTW,
                           onPlaybackStarted: { XCTFail("The body would announce a line that never started") }) { levels.append($0) }
        XCTAssertEqual(player.lastFailure, .output)
        XCTAssertEqual(levels, [0])
    }

    func testPlaybackStartsOnceEvenIfFirstPositionAlreadyReportsDone() async throws {
        let audio = try XCTUnwrap(SpeechAudio(wave: fixture()))
        for positions in [[-1], [0, 320, -1], [320, -2]] {
            let output = FakeDevice()
            output.samples = positions
            let player = SpeechPlayer(render: { _ in audio }, play: { _ in output })
            var events = [String]()
            await player.speak("測試", character: .init(agent: .codex), language: .zhTW,
                               onPlaybackStarted: { events.append("start") }) { _ in events.append("mouth") }
            XCTAssertEqual(events.first, "start")
            XCTAssertEqual(events.last, "mouth")
            XCTAssertEqual(events.filter { $0 == "start" }.count, 1)
            XCTAssertEqual(player.lastFailure, positions.last == -2 ? .output : nil)
            XCTAssertTrue(output.stopped)
        }
    }

    func testPlaybackFailureOnFirstPositionNeverAnnouncesSpeech() async throws {
        let audio = try XCTUnwrap(SpeechAudio(wave: fixture()))
        let output = FakeDevice()
        output.samples = [-2]
        let player = SpeechPlayer(render: { _ in audio }, play: { _ in output })
        var levels = [Double]()
        await player.speak("測試", character: .init(agent: .codex), language: .zhTW,
                           onPlaybackStarted: { XCTFail("No frame was confirmed") }) { levels.append($0) }
        XCTAssertEqual(levels, [0])
        XCTAssertTrue(output.stopped)
        XCTAssertEqual(player.lastFailure, .output)
    }

    func testPlaybackCancelledWhileRenderingNeverAnnouncesSpeech() async throws {
        let audio = try XCTUnwrap(SpeechAudio(wave: fixture()))
        let player = SpeechPlayer(render: { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return audio
        }, play: { _ in XCTFail("Cancelled before opening"); return FakeDevice() })
        var levels = [Double]()
        await player.speak("測試", character: .init(agent: .codex), language: .zhTW,
                           onPlaybackStarted: { XCTFail("Cancelled before playing") }) { levels.append($0) }
        XCTAssertEqual(levels, [0])
        XCTAssertNil(player.lastFailure)
    }

    private func config(_ voice: Bool?) throws -> LiveBodyConfig {
        var value = LiveBodyConfig(member: MemberID.codex.rawValue, displayName: "Test", port: 0, token: "",
                                   plugin: "test", mouthParameter: "MouthOpen", voiceIdentifier: "",
                                   speechRate: 0.5, pitch: 1, english: false)
        value.speechEnabled = voice
        let data = LiveBodyMessage(kind: .config, config: value).encoded()
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let fields = try XCTUnwrap(object["config"] as? [String: Any])
        XCTAssertEqual(fields["speechEnabled"] as? Bool, voice)
        XCTAssertEqual(fields.keys.contains("speechEnabled"), voice != nil)
        return try XCTUnwrap(LiveBodyMessage.parse(data)?.config)
    }

    func testPlaybackMutedDeliversTextWithoutSynthesisDeviceOrMouth() async throws {
        let player = SpeechPlayer(render: { _ in XCTFail("Muted speech must not synthesize"); throw SpeechFailure.synthesis },
                                  play: { _ in XCTFail("Muted speech must not open a device"); return FakeDevice() })
        let muted = try config(false)
        for line in ["主題測試", "https://example.invalid"] {
            var events = [LiveBodyMessage]()
            let result = await BodySpeech.deliver(line, member: .codex, config: muted, language: .zhTW, player: player,
                                                  emit: { events.append($0); return true }) { _ in XCTFail("No mouth input") }
            XCTAssertEqual(result, .textOnly)
            XCTAssertEqual(events, [.init(kind: .speech, member: MemberID.codex.rawValue, text: line),
                                    .init(kind: .speech, member: MemberID.codex.rawValue, text: line, done: true)])
        }
    }

    func testBodyNeverReportsSuccessIfTheRoomPipeRejectsEitherEvent() async throws {
        let audio = try XCTUnwrap(SpeechAudio(wave: fixture()))
        for enabled in [false, true] {
            let settings = try config(enabled)
            for failAt in [1, 2] {
                let device = FakeDevice()
                device.samples = [320, -1]
                let player = SpeechPlayer(render: { _ in audio }, play: { _ in device })
                var events = [LiveBodyMessage](), mouth = [Double]()
                let result = await BodySpeech.deliver("訊息", member: .codex, config: settings, language: .zhTW, player: player,
                    emit: { event in
                        events.append(event)
                        return events.count != failAt
                    }, onMouth: { mouth.append($0) })
                XCTAssertEqual(result, .disconnected)
                XCTAssertEqual(events.count, failAt)
                XCTAssertEqual(events.first?.text, "訊息")
                XCTAssertEqual(events.last?.done, failAt == 2 ? true : nil)
                XCTAssertEqual(device.stopped, enabled)
                if failAt == 1 { XCTAssertFalse(mouth.contains { $0 != 0 }) }
            }
        }
    }

    func testPlaybackOldBodyConfigStillSpeaksAndFailedOutputNeverPublishes() async throws {
        let audio = try XCTUnwrap(SpeechAudio(wave: fixture()))
        for enabled in [nil, true] as [Bool?] {
            let settings = try config(enabled)
            for first in [-1, -2] {
                let device = FakeDevice()
                device.samples = [first]
                let player = SpeechPlayer(render: { _ in audio }, play: { _ in device })
                var events = [LiveBodyMessage]()
                let result = await BodySpeech.deliver("聲音", member: .codex, config: settings, language: .zhTW, player: player,
                                                      emit: { events.append($0); return true }) { _ in }
                XCTAssertTrue(device.stopped)
                XCTAssertEqual(result, first == -1 ? .spoken : .failed)
                XCTAssertEqual(events.map(\.done), first == -1 ? [nil, true] : [])
            }
        }
    }

    func testUnavailableVoiceAndUnsupportedOrIncompleteAudioAreSafe() async {
        let bytes = fixture()
        XCTAssertNil(SpeechAudio(wave: bytes.dropLast()))
        XCTAssertNil(SpeechAudio(wave: Data([0, 1, 2])))
        var malformed = bytes
        malformed[4] = 255
        malformed[7] = 255
        XCTAssertNil(SpeechAudio(wave: malformed))
        var stereo = bytes
        stereo[22] = 2
        XCTAssertNil(SpeechAudio(wave: stereo))

        let player = SpeechPlayer(render: { _ in throw SpeechFailure.synthesis }, play: { _ in
            XCTFail("No samples to play")
            return FakeDevice()
        })
        var levels = [Double]()
        await player.speak("test", character: .init(agent: .claude), language: .english,
                           onPlaybackStarted: { XCTFail("Synthesis failed") }) { levels.append($0) }
        XCTAssertEqual(levels, [0])
        XCTAssertEqual(player.lastFailure, .synthesis)
        await player.speak("    ", character: .init(agent: .claude), language: .english) { levels.append($0) }
        XCTAssertEqual(levels, [0, 0])
        XCTAssertNil(player.lastFailure)
    }
}
#endif
