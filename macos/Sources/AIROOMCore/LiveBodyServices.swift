import Foundation

/// How a body-driven show makes its hub and each member's own agent; tests pass stand-ins.
public struct LiveBodyServices {
    public var makeHub: @MainActor ([MemberID: LiveBodyConfig]) throws -> any LiveBodyLink
    public var makeSession: @MainActor (Executor, URL, MCPServerLaunch, String, String, NativeSettings) throws -> any LiveAgentSession

    public init(makeHub: @escaping @MainActor ([MemberID: LiveBodyConfig]) throws -> any LiveBodyLink = { try LiveBodyHub(configs: $0) },
                makeSession: @escaping @MainActor (Executor, URL, MCPServerLaunch, String, String, NativeSettings) throws
                    -> any LiveAgentSession = LiveBodyServices.agentSession) {
        self.makeHub = makeHub
        self.makeSession = makeSession
    }

    /// `airoom-body` beside this executable, or nil when it is not installed.
    public static func bundledBody() -> URL? { ExecutableDiscovery.companion(named: "airoom-body") }

    /// The member's own Claude Code or Codex, with the body as its MCP server.
    @MainActor
    public static func agentSession(executor: Executor, cwd: URL, launch: MCPServerLaunch, model: String, effort: String,
                                    settings: NativeSettings) throws -> any LiveAgentSession {
        guard let kind = AgentSession.Kind(executor) else {
            throw NativeCLIError.processFailed(FailureNote.bodyUnsupported.text(executor.rawValue))
        }
        let binary = try CommandPlan.resolveExecutable(agent: executor, settings: settings)
        return AgentSession(kind: kind, binary: binary, cwd: cwd,
                            plan: LiveAgentPlan.session(body: launch, model: model, effort: effort), model: model, effort: effort)
    }

    @MainActor
    public func session(for agent: MemberID, runner: any CLIRunning, body: URL, hub: any LiveBodyLink,
                        cwd: URL, settings: NativeSettings) throws -> any LiveAgentSession {
        let executor = runner.executor(for: agent)
        let choice = runner.modelChoice(for: agent)
        let english = settings.language == .english
        let launch = MCPServerLaunch(command: body.path,
                                     arguments: ["--member", agent.rawValue, "--socket", hub.path] + (english ? ["--english"] : []),
                                     environment: ["AIROOM_BODY_SECRET": hub.secret])
        return try makeSession(executor, cwd, launch, choice.model, choice.effort, settings)
    }
}
