/// A refusal has the same identity regardless of the host's display language.
public enum RoomRejection: Equatable, Sendable {
    case meetingInProgress
    case invalidRoomMessage
    case noEnabledMember
    case unreadableReference
    case oversizedReference(maxBytes: Int)
    case unsupportedReference
    case memoryOnlySchedule
    case unavailableSchedule
    case invalidSchedule
    case pastSchedule
    case missingSchedule
    case scheduleRefused(name: String)
    case missingMaterial
    case materialTooLong(limit: Int)
    case tooFewMembers
    case missingFolder(path: String)
    case peerReviewTooLong
    case invalidDeliberationMessage
}

/// Reports describe operations. The host formats errors and chooses how to present them.
/// They never replace the delivery result, a schedule run, or a room entry.
public enum RoomReport: Sendable {
    case rejected(RoomRejection)
    case reminder(name: String, text: String)
    case failure(any Error)
    case scheduleSaveFailed(any Error)
    case imageSaveFailed(any Error)
    case imageCleanupFailed(remaining: [String])
    case roundtableSaveFailed(any Error, remaining: [String])
    case summaryFailed(any Error)
    case memberChatFailed(member: String, cause: any Error)
}

/// The companion payload is the original body, title, or reminder text.
public enum RoomNotice: Equatable, Sendable {
    case question(member: String)
    case waitingForOwner
    case minutesReady
    case imageReady(member: String)
    case roundtableReady
    case reminder(name: String)
}

public enum RoomProgress: Equatable, Sendable {
    case compressingContext
    case summarizingPreviousTopic
}
