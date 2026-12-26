import AIROOMIdentity
import AIROOMStage

/// The Windows body reports a text-only turn on the existing room channel.
/// An audible line starts there only after Windows accepts the audio.
@MainActor
package enum BodySpeech {
    package enum Delivery: Equatable { case textOnly, spoken, empty, failed, interrupted }

    package static func deliver(_ text: String, member: MemberID, config: LiveBodyConfig, language: InterfaceLanguage,
                                player: SpeechPlayer, emit: @escaping (LiveBodyMessage) -> Void,
                                onMouth: @escaping (Double) async -> Void) async -> Delivery {
        let begin = LiveBodyMessage(kind: .speech, member: member.rawValue, text: text)
        let end = LiveBodyMessage(kind: .speech, member: member.rawValue, text: text, done: true)
        if config.speechEnabled == false {
            emit(begin)
            emit(end)
            return .textOnly
        }
        guard !LiveSpeechText.speakable(text).isEmpty else { return .empty }
        let character = LiveCharacterStage(agent: member, voiceIdentifier: config.voiceIdentifier,
                                           speechRate: config.speechRate, pitch: config.pitch)
        var started = false
        await player.speak(text, character: character, language: language, onPlaybackStarted: {
            started = true
            emit(begin)
        }, onMouth: onMouth)
        if started { emit(end) }
        if player.lastFailure != nil { return .failed }
        return started ? .spoken : .interrupted
    }
}
