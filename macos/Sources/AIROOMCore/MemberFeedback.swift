/// Member actions share the same status area, but only proposals generate a notification.
public enum MemberReport: Sendable {
    case busy(MemberID)
    case failure(any Error)
    case imported(count: Int, disabled: Int)
    case proposalBlocked
    case nothingToPropose(member: String)
    case proposed(member: String, count: Int)
    case proposalFailed(any Error)
}

public struct MemoryProposalNotice: Equatable, Sendable {
    public let member: String
    public let entries: [String]
}
