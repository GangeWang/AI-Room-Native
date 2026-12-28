import AIROOMIdentity
import AIROOMStage
import Foundation

public enum SpeechFailure: Error { case synthesis, output }

@MainActor
protocol SpeechOutput: AnyObject {
    /// Current sample. Nil after playback has finished.
    var position: Int? { get throws }
    func stop()
}

/// Both the room and the MCP body use this player. Neither depends on a window
/// or a connected desktop client. The Windows audio device owns its own copy of the samples.
@MainActor
public final class SpeechPlayer: SpeechPlaying {
    private let render: @Sendable (Utterance) async throws -> SpeechAudio
    private let play: @MainActor (SpeechAudio) throws -> any SpeechOutput
    private var output: (any SpeechOutput)?
    private var task: Task<Void, Never>?
    private var generation = 0
    public private(set) var lastFailure: SpeechFailure?

    public convenience init() {
        self.init(render: { try await WindowsSpeech.synthesize($0) }, play: { try WaveDevice($0) })
    }

    init(render: @escaping @Sendable (Utterance) async throws -> SpeechAudio,
         play: @escaping @MainActor (SpeechAudio) throws -> any SpeechOutput) {
        self.render = render
        self.play = play
    }

    public nonisolated static func voices() -> [VoiceOption] { WindowsSpeech.voices() }

    public func stop() {
        generation &+= 1
        task?.cancel()
        task = nil
        output?.stop()
        output = nil
    }

    public func speak(_ text: String, character: LiveCharacterStage, language: InterfaceLanguage,
                      onMouth: @escaping (Double) async -> Void) async {
        await speak(text, character: character, language: language, onPlaybackStarted: {}, onMouth: onMouth)
    }

    /// The body publishes a line only after the device accepts it. A short
    /// clip may already have finished by the time the first position is read.
    package func speak(_ text: String, character: LiveCharacterStage, language: InterfaceLanguage,
                       onPlaybackStarted: @escaping @MainActor () -> Void,
                       onMouth: @escaping (Double) async -> Void) async {
        stop()
        lastFailure = nil
        let line = Utterance(text, character: character, language: language)
        let current = generation
        guard !line.text.isEmpty, !Task.isCancelled else { await onMouth(0); return }
        let active = Task { @MainActor in
            do {
                try Task.checkCancellation()
                let audio = try await render(line)
                try Task.checkCancellation()
                let levels = audio.levels(), peak = levels.max() ?? 0
                let player = try play(audio)
                output = player
                let duration = Double(audio.samples.count) / Double(audio.rate)
                let deadline = ContinuousClock.now.advanced(by: .seconds(duration + 3))
                var first = true
                while !Task.isCancelled {
                    let position = try player.position
                    if first {
                        try Task.checkCancellation()
                        first = false
                        onPlaybackStarted()
                    }
                    guard !Task.isCancelled, let sample = position else { break }
                    guard ContinuousClock.now < deadline else { throw SpeechFailure.output }
                    let index = sample / audio.window
                    let value = levels.indices.contains(index) ? LipSync.mouth(level: levels[index], peak: peak) : 0
                    await onMouth(value)
                    try await Task.sleep(for: .milliseconds(33))
                }
            } catch {
                if !Task.isCancelled && generation == current {
                    lastFailure = error as? SpeechFailure ?? .synthesis
                }
            }
            if generation == current {
                output?.stop()
                output = nil
                task = nil
            }
            await onMouth(0)
        }
        task = active
        await withTaskCancellationHandler { await active.value } onCancel: { active.cancel() }
    }
}
