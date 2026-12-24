/// What an agent session says about itself: why it could not start, what happened to a sub-agent,
/// and how it ended. Hosts save these lines in a command room's log.
package enum AgentNote: String, NoteTemplate {
    case serverListTimedOut = "Codex 在 %@ 秒內沒有列出它的 MCP 伺服器，已停止啟動。可以在終端機執行 `codex mcp list` 看是哪裡卡住。"
    case serverListFailed = "Codex 無法列出 MCP 伺服器，已停止啟動。通常是 ~/.codex/config.toml 裡有 MCP 設定讀不了；請在終端機執行 `codex mcp list` 看錯誤訊息。"
    case serverListInvalid = "Codex 回傳的 MCP 伺服器清單格式不符，已停止啟動。請在終端機執行 `codex mcp list --json` 確認輸出，或更新 Codex。"
    case alreadyStarted = "這個代理工作階段已經啟動。"

    case subAgentStarted = "Codex 開了子代理，AI Room 正在中斷它。"
    case subAgentSilent = "AI Room 在 %@ 秒內沒等到 Codex 的子代理停下，它可能還在執行並用掉額度。"
    case subAgentUnstoppable = "AI Room 無法中斷 Codex 的子代理（%@），它可能還在執行並用掉額度。"
    case subAgentStopped = "已中斷 Codex 開的子代理。"
    case subAgentFinished = "Codex 的子代理在中斷生效前就結束了（%@）。"

    // These have always been saved in English.
    case toolNotConnected = "%@ tool not connected: %@"
    case toolFailed = "%@ tool failed to start"
    case codexError = "codex error: %@"
    case exited = "exited (%@)"
    case writeFailed = "write failed: %@"
    case initializeFailed = "initialize failed"
    case threadFailed = "thread/start failed"
    case claudeTurnFailed = "Claude turn failed"
    case codexTurnFailed = "Codex turn failed"

    package static let startFailures: [AgentNote] = [.serverListTimedOut, .serverListFailed, .serverListInvalid, .alreadyStarted]

    package var savedInEnglish: Bool {
        switch self {
        case .serverListTimedOut, .serverListFailed, .serverListInvalid, .alreadyStarted,
             .subAgentStarted, .subAgentSilent, .subAgentUnstoppable, .subAgentStopped, .subAgentFinished: false
        case .toolNotConnected, .toolFailed, .codexError, .exited, .writeFailed, .initializeFailed, .threadFailed,
             .claudeTurnFailed, .codexTurnFailed: true
        }
    }
}
