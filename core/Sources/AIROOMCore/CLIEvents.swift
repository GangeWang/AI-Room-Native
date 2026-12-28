import Foundation

/// Convert JSONL into displayable answers. Keep each parser a value type so
/// copies of an in-progress accumulator can continue independently.
/// Never display tool calls or raw JSON events as assistant answers.
public struct CLIEventAccumulator {
    private var parser: any CLIEventParser

    public init(agent: Executor) {
        switch agent {
        case .claude: parser = ClaudeEvents()
        case .deepseek: parser = DeepSeekEvents()
        case .antigravity: parser = AntigravityEvents()
        case .codex: parser = CodexJSONLEvents()
        case .zcode: parser = ZCodeJSONLEvents()
        case .unavailable: parser = UnavailableEvents()
        }
    }

    public var agent: Executor { parser.output.agent }
    public var text: String { parser.output.text }
    public var failure: String? { parser.output.failure }
    /// Model reported by the CLI itself, such as Claude's `system/init` event.
    public var model: String? { parser.output.model }
    /// Session ID reported by the CLI, which may differ from the requested resume ID.
    public var sessionID: String? { parser.output.sessionID }
    /// The CLI reported an error before any model turn. This alone does not prove the session was lost.
    public var endedBeforeModel: Bool { parser.output.endedBeforeModel }

    @discardableResult public mutating func consume(line: String) -> String? {
        guard let data = line.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return parser.consume(value)
    }

    func rejectedSession(_ resumeID: String, stderr: String) -> Bool {
        parser.rejectedSession(resumeID, stderr: stderr)
    }

    func result(resumeID: String?, requestedModel: String, language: InterfaceLanguage) throws -> CLIRunResult {
        var result = try parser.result(resumeID: resumeID, requestedModel: requestedModel, language: language)
        result.text = PrivacyGuard.redact(result.text)
        return result
    }
}

private struct CLIOutput {
    let agent: Executor
    var text = ""
    var failure: String?
    var model: String?
    var sessionID: String?
    var endedBeforeModel = false

    func answer(fallbackModel: String? = nil, emptyError: NativeCLIError? = nil) throws -> CLIRunResult {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw emptyError ?? NativeCLIError.noResponse(agent.rawValue)
        }
        return CLIRunResult(text: text, model: model ?? fallbackModel, sessionID: sessionID)
    }
}

private protocol CLIEventParser {
    var output: CLIOutput { get }
    mutating func consume(_ value: [String: Any]) -> String?
    func rejectedSession(_ resumeID: String, stderr: String) -> Bool
    func result(resumeID: String?, requestedModel: String, language: InterfaceLanguage) throws -> CLIRunResult
}

private extension CLIEventParser {
    func missingConversation(in stderr: String) -> Bool {
        stderr.contains("No conversation found")
    }

    func rejectedSession(_ resumeID: String, stderr: String) -> Bool {
        missingConversation(in: stderr)
    }

    func result(resumeID: String?, requestedModel: String, language: InterfaceLanguage) throws -> CLIRunResult {
        try output.answer()
    }
}

private struct UnavailableEvents: CLIEventParser {
    let output = CLIOutput(agent: .unavailable)
    mutating func consume(_ value: [String: Any]) -> String? { nil }
}

private struct ClaudeEvents: CLIEventParser {
    var output = CLIOutput(agent: .claude)
    private var claudeDeltas = ""
    #if os(Windows)
    private var startedTurn = false
    private var reportedError: String?
    #endif

    func rejectedSession(_ resumeID: String, stderr: String) -> Bool {
        #if os(Windows)
        // Even a tool call without text may already have changed the workspace.
        guard !startedTurn, output.text.isEmpty, output.sessionID == nil || output.sessionID == resumeID,
              output.failure == nil || output.endedBeforeModel else { return false }
        let missing = "No conversation found with session ID: \(resumeID)"
        if let reportedError, reportedError != missing { return false }
        let diagnostic = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !diagnostic.isEmpty { return diagnostic == missing }
        // Keep the legacy zero-turn, zero-time refusal only without a contradictory diagnosis.
        return output.endedBeforeModel
        #else
        missingConversation(in: stderr) || (output.endedBeforeModel && output.text.isEmpty)
        #endif
    }

    mutating func consume(_ value: [String: Any]) -> String? {
        guard let type = value["type"] as? String else { return nil }
        if let session = value["session_id"] as? String, !session.isEmpty { output.sessionID = session }
        #if os(Windows)
        if type == "assistant" || type == "stream_event" { startedTurn = true }
        #endif
        if type == "system", value["subtype"] as? String == "init", let name = value["model"] as? String {
            output.model = name
            return nil
        }
        if type == "stream_event", let event = value["event"] as? [String: Any],
           event["type"] as? String == "content_block_delta",
           let delta = event["delta"] as? [String: Any],
           delta["type"] as? String == "text_delta",
           let part = delta["text"] as? String {
            claudeDeltas += part
            output.text = claudeDeltas
            return output.text
        }
        if type == "assistant", let message = value["message"] as? [String: Any],
           let blocks = message["content"] as? [[String: Any]] {
            let completed = blocks.compactMap { block -> String? in
                guard block["type"] as? String == "text" else { return nil }
                return block["text"] as? String
            }.joined(separator: "\n")
            if !completed.isEmpty { output.text = completed; return output.text }
        }
        if type == "result" {
            // An error result carries its reason (e.g. a usage limit) in
            // `result`; it must never be mistaken for an answer.
            if value["is_error"] as? Bool == true {
                output.endedBeforeModel = (value["num_turns"] as? Int) == 0 && (value["duration_api_ms"] as? Int) == 0
                let reason = (value["result"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                #if os(Windows)
                reportedError = reason ?? (value["errors"] as? [String])?.first
                #endif
                output.failure = reason ?? (value["subtype"] as? String).map { FailureNote.programFailedBecause.text("Claude", $0) }
                    ?? FailureNote.programFailed.text("Claude")
                return nil
            }
            if let result = value["result"] as? String, !result.isEmpty {
                output.text = result
                return output.text
            }
        }
        return nil
    }
}

private struct DeepSeekEvents: CLIEventParser {
    var output = CLIOutput(agent: .deepseek)
    private var streamed = ""

    #if os(Windows)
    private var startedTurn = false
    #endif

    func rejectedSession(_ resumeID: String, stderr: String) -> Bool {
        #if os(Windows)
        guard !startedTurn, output.text.isEmpty, output.sessionID == nil || output.sessionID == resumeID else { return false }
        let line = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = line.hasPrefix("dsh: ") ? String(line.dropFirst(5)) : line
        guard !reason.contains(where: \.isNewline), output.failure == nil || output.failure == reason else { return false }
        if reason == "No conversation found" || reason == "No conversation found with session ID: \(resumeID)" {
            return true
        }
        guard output.sessionID == nil else { return false }
        // dsh may report a directory mismatch before opening the session.
        // Do not mistake a missing credential, tool or unrelated ID for that refusal.
        let session = "session \"\(resumeID)\""
        if reason == "unknown session" || reason == "unknown \(session)" ||
            reason == "no such \(session)" || reason == "\(session) not found" { return true }
        let prefix = "\(session) was recorded in \""
        guard reason.hasPrefix(prefix), reason.hasSuffix("\"") else { return false }
        let folders = reason.dropFirst(prefix.count).dropLast().components(separatedBy: "\", not \"")
        return folders.count == 2 && folders.allSatisfy { !$0.isEmpty && !$0.contains("\"") }
        #else
        missingConversation(in: stderr) || (output.sessionID == nil && DeepSeekHarness.isUnknownSession(stderr))
        #endif
    }

    func result(resumeID: String?, requestedModel: String, language: InterfaceLanguage) throws -> CLIRunResult {
        try output.answer(fallbackModel: requestedModel.isEmpty ? DeepSeekHarness.defaultModel : requestedModel)
    }

    mutating func consume(_ value: [String: Any]) -> String? {
        guard let type = value["type"] as? String else { return nil }
        // dsh headless --json: session, status, thinking, text, tool_call, tool_result, final.
        #if os(Windows)
        if type != "session" && type != "error" { startedTurn = true }
        #endif
        switch type {
        case "session":
            if let id = value["sessionId"] as? String, !id.isEmpty { output.sessionID = id }
        case "text":
            if let part = value["text"] as? String, !part.isEmpty {
                streamed += part
                output.text = streamed
                return output.text
            }
        case "final":
            if let final = value["text"] as? String, !final.isEmpty { output.text = final; return output.text }
        case "error":
            output.failure = (value["message"] as? String) ?? FailureNote.programFailed.text("DeepSeek Harness")
        case "status":
            if value["phase"] as? String == "turn_end",
               let reason = value["reason"] as? [String: Any], let kind = reason["kind"] as? String, kind != "completed" {
                let message = (reason["error"] as? [String: Any])?["message"] as? String
                output.failure = message ?? FailureNote.turnIncomplete.text("DeepSeek Harness", kind)
            }
        default: break
        }
        return nil
    }
}

/// agy stream-json emits `init`, then `step_update` events, then `result`.
/// Stream agent text between tool steps. A nonempty final response replaces the streamed text.
private struct AntigravityEvents: CLIEventParser {
    var output = CLIOutput(agent: .antigravity)
    private var streamed = ""
    #if os(Windows)
    private var sawStep = false
    #endif

    func rejectedSession(_ resumeID: String, stderr: String) -> Bool {
        // Retrying resends the full history. Even a zero-turn error needs an explicit
        // missing-conversation diagnostic for the requested ID and no streamed answer.
        #if os(Windows)
        guard !sawStep else { return false }
        #endif
        return Antigravity.isMissingConversation(resumeID, reported: output.sessionID, failure: output.failure,
                                           endedBeforeModel: output.endedBeforeModel, hasOutput: !output.text.isEmpty)
    }

    func result(resumeID: String?, requestedModel: String, language: InterfaceLanguage) throws -> CLIRunResult {
        // An empty turn can omit its ID. Check for text before deciding to replay history.
        let answer = try output.answer(fallbackModel: requestedModel.isEmpty ? nil : requestedModel,
                                       emptyError: .geminiNoResponse(language))
        if Antigravity.lostConversation(resumeID: resumeID, reported: output.sessionID) {
            #if os(Windows)
            // A response already exists. SessionUnavailable would automatically
            // submit the entire request a second time, including possible edits.
            throw NativeCLIError.processFailed(Antigravity.unconfirmedReply(in: language))
            #else
            throw SessionUnavailable()
            #endif
        }
        return answer
    }

    mutating func consume(_ value: [String: Any]) -> String? {
        switch value["event"] as? String {
        case "init":
            if let id = value["conversation_id"] as? String, !id.isEmpty { output.sessionID = id }
        case "step_update":
            #if os(Windows)
            sawStep = true
            #endif
            guard let step = value["step_update"] as? [String: Any], step["step_type"] as? String == "agent_response",
                  let part = step["text_delta"] as? String, !part.isEmpty else { return nil }
            streamed += part
            output.text = streamed
            return output.text
        case "result":
            guard let result = value["result"] as? [String: Any] else { return nil }
            if let id = result["conversation_id"] as? String, !id.isEmpty { output.sessionID = id }
            guard result["status"] as? String == "SUCCESS" else {
                // agy 1.5.28 ends here, with no turn and no tokens, when it doesn't know the
                // conversation it was asked to continue.
                let tokens = (result["usage"] as? [String: Any])?["total_tokens"] as? Int
                output.endedBeforeModel = result["status"] as? String == "ERROR"
                    && (result["num_turns"] as? Int) == 0 && tokens == 0
                    && (result["response"] as? String ?? "").isEmpty
                output.failure = (result["error"] as? String) ?? FailureNote.turnIncomplete.text("Antigravity", result["status"] as? String ?? "未知狀態")
                return nil
            }
            if let final = result["response"] as? String, !final.isEmpty { output.text = final; return output.text }
        default: break
        }
        return nil
    }
}

// The public accumulator still understands legacy Codex JSONL. Production
// app-server calls have their own wire protocol and rejection handling.
private struct CodexJSONLEvents: CLIEventParser {
    var output = CLIOutput(agent: .codex)

    mutating func consume(_ value: [String: Any]) -> String? {
        guard let type = value["type"] as? String else { return nil }
        if ["item.completed", "item.updated"].contains(type),
           let item = value["item"] as? [String: Any],
           item["type"] as? String == "agent_message",
           let content = item["text"] as? String {
            output.text = content
            return output.text
        }
        if type == "error" || type == "turn.failed" {
            let source = (value["error"] as? [String: Any])?["message"] as? String
            output.failure = source ?? (value["message"] as? String) ?? FailureNote.programFailed.text("Codex")
        }
        return nil
    }
}

// ZCode.runTurn handles the real transport. JSONL has never produced a ZCode answer.
private struct ZCodeJSONLEvents: CLIEventParser {
    let output = CLIOutput(agent: .zcode)
    func consume(_ value: [String: Any]) -> String? { nil }
}
