import Foundation

/// A commander's long-lived conversation, as a command room uses it.
/// `AgentSession` is the real one; tests use a stand-in.
public protocol CommanderSession: AnyObject {
    /// The agent's own text at the end of each turn.
    var onReply: (@Sendable (String) -> Void)? { get set }
    var onNote: (@Sendable (String) -> Void)? { get set }
    /// The conversation ended by itself (the CLI quit, a write failed).
    var onExit: (@Sendable (String) -> Void)? { get set }
    func start() async throws
    /// Sends `text` and waits for a terminal response or the deadline.
    /// Cancellation or stop releases the wait. Only confirmed unsent requests return `.notSent`.
    func sendAndAwaitTurn(_ text: String, timeout: TimeInterval) async -> AgentTurnOutcome
    func stop()
}

extension AgentSession: CommanderSession {}

public enum CommandRoomError: Error, LocalizedError, Equatable {
    case notRepository(String)
    case commanderUnsupported(String)
    case toolsMissing

    public var errorDescription: String? {
        switch self {
        case .notRepository(let path): return "「\(path)」不是 git repo。請先讓 AI Room 初始化它，再開指揮室。"
        case .commanderUnsupported(let name): return "\(name) 的執行程式不能當指揮官。指揮官目前只能是 Claude Code 或 Codex 成員。"
        case .toolsMissing: return "找不到指揮室的工具程式 airoom-command，請重新安裝 AI Room。"
        }
    }
}

public typealias CommandRoomToolLinkFactory =
    @MainActor (URL, @escaping CommandRoomToolHandler) throws -> any CommandRoomToolLink

/// Everything a command room uses from outside itself, passed in so tests
/// can use stand-ins.
public struct CommandRoomServices {
    public var runner: any CLITaskRunning
    public var worktree: CommandWorktree
    /// Where rooms keep their own git data. Members' sandboxes cannot write here.
    public var dataFolder: URL
    /// Where the tool socket listens. Not a temporary folder: sandboxed members
    /// may write there and could put their own socket in its place.
    public var socketFolder: URL
    /// `airoom-command`, or nil when it is missing.
    public var toolExecutable: () -> URL?
    public var openToolLink: CommandRoomToolLinkFactory
    public var settings: @MainActor () -> NativeSettings
    public var executor: @MainActor (MemberID) -> Executor
    public var memberName: @MainActor (MemberID) -> String
    /// The member's work persona (its profile and working style), or "".
    public var persona: @MainActor (MemberID) -> String
    /// Why a member cannot take work now (out of quota), or nil.
    public var unavailable: @MainActor (MemberID) -> String?
    /// The executor that ran the member's request reported a quota failure.
    public var quotaFailure: @MainActor (MemberID, Executor, String) -> Void
    public var makeCommander: (_ executor: Executor, _ cwd: URL, _ plan: AgentSessionPlan, _ model: String, _ effort: String,
                               _ settings: NativeSettings) throws -> any CommanderSession
    public var policy: CommandRiskPolicy
    public var now: () -> Date

    public init(runner: any CLITaskRunning, worktree: CommandWorktree = CommandWorktree(), dataFolder: URL, socketFolder: URL,
                toolExecutable: @escaping () -> URL?,
                settings: @escaping @MainActor () -> NativeSettings,
                executor: @escaping @MainActor (MemberID) -> Executor,
                memberName: @escaping @MainActor (MemberID) -> String,
                persona: @escaping @MainActor (MemberID) -> String = { _ in "" },
                unavailable: @escaping @MainActor (MemberID) -> String? = { _ in nil },
                quotaFailure: @escaping @MainActor (MemberID, Executor, String) -> Void = { _, _, _ in },
                makeCommander: @escaping (Executor, URL, AgentSessionPlan, String, String, NativeSettings) throws -> any CommanderSession
                    = CommandRoomServices.agentSession,
                openToolLink: @escaping CommandRoomToolLinkFactory = CommandHub.openForRoom,
                policy: CommandRiskPolicy = CommandRiskPolicy(), now: @escaping () -> Date = { .now }) {
        self.runner = runner
        self.worktree = worktree
        self.dataFolder = dataFolder
        self.socketFolder = socketFolder
        self.toolExecutable = toolExecutable
        self.settings = settings
        self.executor = executor
        self.memberName = memberName
        self.persona = persona
        self.unavailable = unavailable
        self.quotaFailure = quotaFailure
        self.makeCommander = makeCommander
        self.openToolLink = openToolLink
        self.policy = policy
        self.now = now
    }

    /// The real commander: Claude Code or Codex, in a long-lived session.
    public static func agentSession(executor: Executor, cwd: URL, plan: AgentSessionPlan, model: String, effort: String,
                                    settings: NativeSettings) throws -> any CommanderSession {
        guard let kind = CommandRoomCapabilities(executor: executor).commanderKind else {
            throw CommandRoomError.commanderUnsupported(executor.rawValue)
        }
        let binary = try CommandPlan.resolveExecutable(agent: executor, settings: settings)
        return AgentSession(kind: kind, binary: binary, cwd: cwd, plan: plan, model: model, effort: effort)
    }
}
