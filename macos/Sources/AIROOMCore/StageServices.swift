// The body companion and the host share their actual wire and value types.
// These names form the public Core interface for stage and identity services.
import AIROOMIdentity
import AIROOMStage
import AIROOMTransport

public typealias VTSTransport = AIROOMTransport.VTSTransport

public typealias SpeechPlaying = AIROOMStage.SpeechPlaying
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
