/// The capabilities command rooms require from an executor.
public struct CommandRoomCapabilities: Sendable {
    let commanderKind: AgentSession.Kind?
    public let loadsWorkerTools: Bool

    public var canCommand: Bool { commanderKind != nil }

    public init(executor: Executor) {
        commanderKind = AgentSession.Kind(executor)
        switch executor {
        case .claude, .codex: loadsWorkerTools = true
        case .deepseek, .antigravity, .zcode, .unavailable: loadsWorkerTools = false
        }
    }
}
