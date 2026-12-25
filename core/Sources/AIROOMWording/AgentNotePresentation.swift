import AIROOMCore

/// What an agent session said about itself. Half of these sentences are saved in Chinese and half
/// in English, so either language may need the other. A program's own message stays as it is.
package struct AgentNotePresentation: BilingualPresentation {
    package let language: InterfaceLanguage
    package init(language: InterfaceLanguage) { self.language = language }

    /// Nil when `saved` is none of `notes`.
    package func text(_ saved: String, among notes: [AgentNote]) -> String? {
        guard let match = AgentNote.read(saved, among: notes) else { return nil }
        guard match.note.savedInEnglish != (language == .english) else { return saved }
        return translated(match.note, match.details)
    }

    private func translated(_ note: AgentNote, _ d: [String]) -> String? {
        switch note {
        case .serverListTimedOut: return "Codex did not list its MCP servers within \(d[0]) s, so it was not started. Run `codex mcp list` in Terminal to see where it stops."
        case .serverListFailed: return "Codex could not list its MCP servers, so it was not started. Usually an MCP setting in ~/.codex/config.toml can't be read. Run `codex mcp list` in Terminal to see the error."
        case .serverListInvalid: return "Codex returned its MCP server list in an unexpected format, so it was not started. Check `codex mcp list --json` in Terminal, or update Codex."
        case .alreadyStarted: return "This agent session has already started."

        case .subAgentStarted: return "Codex started a sub-agent. AI Room is stopping it."
        case .subAgentSilent: return "Codex's sub-agent did not stop within \(d[0]) s. It may still be running and using quota."
        case .subAgentUnstoppable: return "AI Room could not stop Codex's sub-agent (\(d[0] == "未知錯誤" ? "unknown error" : d[0])). It may still be running and using quota."
        case .subAgentStopped: return "The sub-agent Codex started was stopped."
        case .subAgentFinished: return "Codex's sub-agent ended before it could be stopped (\(d[0]))."

        // A server's name is one word. Anything longer is a sentence someone else wrote.
        case .toolNotConnected: return d[0].contains(" ") ? nil : "\(d[0]) 工具沒有連上：\(d[1])"
        case .toolFailed: return d[0].contains(" ") ? nil : "\(d[0]) 工具無法啟動"
        case .codexError: return "Codex 錯誤：\(d[0])"
        case .exited: return Int(d[0]) == nil ? nil : "程式已結束（\(d[0])）"
        case .writeFailed: return "寫入失敗：\(failure(d[0]))"
        case .initializeFailed: return "初始化失敗"
        case .threadFailed: return "無法開始對話"
        case .claudeTurnFailed: return "Claude 沒有完成這一輪"
        case .codexTurnFailed: return "Codex 沒有完成這一輪"
        }
    }
}

extension BilingualPresentation {
    /// A line an agent session reported, or the reason it ended.
    package func agentNote(_ saved: String) -> String {
        AgentNotePresentation(language: language).text(saved, among: AgentNote.allCases) ?? failure(saved)
    }
}
