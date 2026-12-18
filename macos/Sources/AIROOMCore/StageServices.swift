// The body companion and the host share their actual wire and value types.
// Keep the Core names for existing callers and persisted values.
import AIROOMIdentity
import AIROOMStage
#if canImport(AIROOMSpeech)
import AIROOMSpeech
public typealias SpeechPlayer = AIROOMSpeech.SpeechPlayer
extension SpeechPlayer: SpeechPlaying {}
#endif

public typealias Executor = AIROOMIdentity.Executor
public typealias MemberID = AIROOMIdentity.MemberID
public typealias InterfaceLanguage = AIROOMIdentity.InterfaceLanguage

public typealias LiveEmotion = AIROOMStage.LiveEmotion
public typealias LivePose = AIROOMStage.LivePose
public typealias LiveEvent = AIROOMStage.LiveEvent
public typealias ParsedLiveReply = AIROOMStage.ParsedLiveReply
public typealias LiveCueParser = AIROOMStage.LiveCueParser
public typealias LiveSpeechText = AIROOMStage.LiveSpeechText
public typealias LiveCharacterStage = AIROOMStage.LiveCharacterStage
public typealias LiveHotkeyMatcher = AIROOMStage.LiveHotkeyMatcher
public typealias LipSync = AIROOMStage.LipSync
public typealias LiveBodyConfig = AIROOMStage.LiveBodyConfig
public typealias LiveBodyMessage = AIROOMStage.LiveBodyMessage
public typealias LiveBodyCommand = AIROOMStage.LiveBodyCommand
public typealias LiveBodyTools = AIROOMStage.LiveBodyTools
public typealias LivePoseAnimator = AIROOMStage.LivePoseAnimator
public typealias JSONValue = AIROOMStage.JSONValue
public typealias VTSEnvelope = AIROOMStage.VTSEnvelope
public typealias VTSHotkey = AIROOMStage.VTSHotkey
public typealias VTSExpression = AIROOMStage.VTSExpression
public typealias VTSModel = AIROOMStage.VTSModel
public typealias VTSError = AIROOMStage.VTSError
public typealias VTSProtocol = AIROOMStage.VTSProtocol
public typealias VTSStreamDiagnostic = AIROOMStage.VTSStreamDiagnostic
public typealias VTubeStudioClient = AIROOMStage.VTubeStudioClient
