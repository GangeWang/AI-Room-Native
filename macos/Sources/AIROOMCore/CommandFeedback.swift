/// Capture the language when the event occurs. Observers can change the
/// preference while processing the related room entry or error.
public struct CommandNotice: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case approvalRequired(path: String)
        case commanderStopped(room: String)
        case resumeFailed(detail: String)
        case budgetExhausted(room: String)
        case question(String)
        case reportedDone(room: String)
        case paused(CommandWorktreeError)
        case unclaimedFiles([String])
        case handedBack(branch: String, pullRequestURL: String?)
        case quotaExhausted(member: String)
    }

    public let kind: Kind
    public let language: InterfaceLanguage
}

public struct CommandRoomIssue: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case storageUnavailable
        case saveFailed(detail: String)
        case deliveryStopped
        case delivery(CommandDeliveryError)
        case upgradeRefused
        case upgradeChanged
        case upgradeStopped
        case upgradeFailed(detail: String)
        case operationFailed(detail: String)
    }

    public let kind: Kind
    public let language: InterfaceLanguage
}
