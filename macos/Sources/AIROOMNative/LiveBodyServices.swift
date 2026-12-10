import Foundation
import AIROOMCore

extension LiveBodyHub: LiveBodyLink {}

struct LiveBodyServices {
    var makeHub: @MainActor ([MemberID: LiveBodyConfig]) throws -> any LiveBodyLink = { try LiveBodyHub(configs: $0) }
    var makeSession: @MainActor (Executor, URL, MCPServerLaunch, String, String, NativeSettings) throws -> any LiveAgentSession = {
        executor, cwd, launch, model, effort, settings in
        let binary = try CommandPlan.resolveExecutable(agent: executor, settings: settings)
        return AgentSession(kind: executor == .codex ? .codex : .claude, binary: binary, cwd: cwd,
                            plan: LiveAgentPlan.session(body: launch, model: model, effort: effort), model: model, effort: effort)
    }

    @MainActor
    func session(for agent: MemberID, runner: any CLIRunning, body: URL, hub: any LiveBodyLink,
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
