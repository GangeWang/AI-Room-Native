import Foundation

struct ClaudeSessionWire: AgentSessionWire {
    let plan: AgentSessionPlan

    func processOptions(discovered: [String]) -> AgentSessionProcessOptions {
        AgentSessionProcessOptions(arguments: plan.claudeArguments, environment: plan.claudeEnvironment)
    }

    func didLaunch(on session: AgentSession) {
        session.readyToSend()
    }

    func send(_ text: String, turn: [UUID], on session: AgentSession) {
        session.write(AgentSessionArguments.claudeUserMessage(text), turn: turn)
    }

    func receive(_ event: [String: Any], on session: AgentSession) {
        let type = event["type"] as? String
        if type == "result" {
            let subtype = event["subtype"] as? String
            let text = event["result"] as? String
            if event["is_error"] as? Bool == true || subtype?.hasPrefix("error") == true {
                let reason = text ?? (event["errors"] as? [String])?.joined(separator: "\n") ?? subtype ?? AgentNote.claudeTurnFailed.text()
                session.turnEnded(.failed(reason))
            } else {
                if subtype == "success", let text, !text.isEmpty { session.reportReply(text) }
                session.turnEnded()
            }
        }
        if type == "system", event["subtype"] as? String == "init",
           let servers = event["mcp_servers"] as? [[String: Any]] {
            let tools = servers.first { $0["name"] as? String == plan.server }
            if (tools?["status"] as? String) != "connected" { session.reportNote(AgentNote.toolNotConnected.text(plan.server, "\(tools?["status"] ?? "missing")")) }
        }
    }
}
