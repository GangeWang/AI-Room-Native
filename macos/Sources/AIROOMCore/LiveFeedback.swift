/// Transient feedback. Room entries, model input and broadcast captions use their own content.
public enum LiveReport: Sendable {
    case invalidAudienceMessage(messageLimit: Int, nameLimit: Int)
    case invalidInterjection(limit: Int)
    case inputRejected(any Error)
    case interjectionAccepted
    case noHosts
    case topicRequired
    case quotaExhausted(MemberID)
    case replyFailed(MemberID)
    case missingBody
    case bodyUnavailable(any Error)
    case agentFailed(name: String, cause: any Error)
    case agentExited(name: String, reason: String)
    case turnTimedOut(name: String, seconds: Int)
    /// Turn after turn, every host failed or had no body. `name` is the last one.
    case nobodyCanSpeak(name: String, reason: String)
}

/// These values only reach the stage panel. External notes remain verbatim.
public enum LiveBodyNote: Equatable, Sendable {
    case received(String)
    case agentExited(name: String, reason: String)
    case turnFailed(reason: String)
    case silentTurn
}
