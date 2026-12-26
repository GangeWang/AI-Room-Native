import AIROOMIdentity
import AIROOMStage
import CWindowsSpeech
import Foundation

public struct VoiceOption: Sendable, Equatable, Encodable {
    public let id, name, language: String
}

struct Utterance: Sendable {
    let text, voice, language: String
    let rate, pitch: Double

    init(_ text: String, character: LiveCharacterStage, language: InterfaceLanguage) {
        self.text = LiveSpeechText.speakable(text)
        self.voice = character.voiceIdentifier
        self.language = language == .english ? "en-US" : "zh-TW"
        // The archive uses AVSpeech's 0.3...0.65 scale, also in older Windows releases.
        self.rate = 0.85 + (min(0.65, max(0.3, character.speechRate)) - 0.3) * (2.0 - 0.85) / 0.35
        self.pitch = min(2, max(0, character.pitch))
    }
}

/// An isolated request. The only concurrent mutation in the native layer is an
/// atomic cancellation flag. A worker keeps the job alive until the read ends.
private final class NativeSpeechJob: @unchecked Sendable {
    private let job: OpaquePointer

    init() throws {
        guard let job = ar_speech_job() else { throw SpeechFailure.synthesis }
        self.job = job
    }

    deinit { ar_speech_release(job) }

    func synthesize(_ line: Utterance) async throws -> SpeechAudio {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                DispatchQueue.global(qos: .userInitiated).async { [self] in
                    defer { withExtendedLifetime(self) {} }
                    var bytes: UnsafePointer<UInt8>?, count = 0
                    let status = ar_synthesize(job, line.text, line.voice, line.language, line.rate, line.pitch, &bytes, &count)
                    guard status == 0, let bytes, let audio = SpeechAudio(wave: Data(bytes: bytes, count: count)) else {
                        reply.resume(throwing: SpeechFailure.synthesis)
                        return
                    }
                    reply.resume(returning: audio)
                }
            }
        } onCancel: { ar_speech_cancel(self.job) }
    }
}

enum WindowsSpeech {
    private final class List { var values: [VoiceOption] = [] }

    static func voices() -> [VoiceOption] {
        let list = List()
        ar_list_voices(Unmanaged.passUnretained(list).toOpaque()) { context, id, name, language in
            guard let context, let id, let name, let language else { return }
            let languageTag = String(cString: language)
            guard ["zh", "en", "ja"].contains(String(languageTag.prefix(2)).lowercased()) else { return }
            let voice = VoiceOption(id: String(cString: id), name: String(cString: name), language: languageTag)
            Unmanaged<List>.fromOpaque(context).takeUnretainedValue().values.append(voice)
        }
        return list.values.sorted { ($0.language, $0.name, $0.id) < ($1.language, $1.name, $1.id) }
    }

    static func synthesize(_ line: Utterance) async throws -> SpeechAudio {
        try await NativeSpeechJob().synthesize(line)
    }
}

@MainActor
final class WaveDevice: SpeechOutput {
    private var device: OpaquePointer?

    init(_ clip: SpeechAudio) throws {
        device = clip.samples.withUnsafeBufferPointer {
            ar_speech_play($0.baseAddress, UInt32($0.count), UInt32(clip.rate))
        }
        if device == nil { throw SpeechFailure.output }
    }

    var position: Int? {
        get throws {
            guard let device else { return nil }
            return try Self.sample(ar_speech_position(device))
        }
    }

    static func sample(_ frame: Int64) throws -> Int? {
        if frame == AR_SPEECH_DONE { return nil }
        guard frame >= 0 else { throw SpeechFailure.output }
        return Int(frame)
    }

    func stop() {
        guard let device else { return }
        ar_speech_stop(device)
        self.device = nil
    }

    deinit { if let device { ar_speech_stop(device) } }
}
