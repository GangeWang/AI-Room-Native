import AIROOMIdentity

/// Speaking a live show's lines aloud. Returns once playback finishes or `stop()` is called;
/// `onMouth` receives 0...1 mouth openness while speaking and a final 0.
@MainActor
public protocol SpeechPlaying: AnyObject {
    func stop()
    func speak(_ text: String, character: LiveCharacterStage, language: InterfaceLanguage,
               onMouth: @escaping (Double) async -> Void) async
}
