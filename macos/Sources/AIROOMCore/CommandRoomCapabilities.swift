/// The capabilities command rooms require from an executor.
public struct CommandRoomCapabilities: Sendable {
    let commanderKind: AgentSession.Kind?
    public let loadsWorkerTools: Bool

    public var canCommand: Bool { commanderKind != nil }

    public init(executor: Executor) {
        switch executor {
        case .claude:
            commanderKind = .claude
            loadsWorkerTools = true
        case .codex:
            commanderKind = .codex
            loadsWorkerTools = true
        default:
            commanderKind = nil
            loadsWorkerTools = false
        }
    }
}
