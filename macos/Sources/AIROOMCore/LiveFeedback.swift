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
}

/// These values only reach the stage panel. External notes remain verbatim.
public enum LiveBodyNote: Equatable, Sendable {
    case received(String)
    case agentExited(name: String, reason: String)
    case silentTurn
}
