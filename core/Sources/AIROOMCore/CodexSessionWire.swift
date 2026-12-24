import Foundation

/// Codex app-server frames. Mutable protocol state is guarded by the owning session's lock.
final class CodexSessionWire: AgentSessionWire, @unchecked Sendable {
    private let plan: AgentSessionPlan
    private let cwd: URL
    private let model: String
    private let effort: String
    private let serverListTimeout: TimeInterval
    private var nextID = 10
    private var threadID: String?
    private var turnStartRequestID: Int?
    private var userServers: [String] = []
    private var codexReply: [String] = []
    private struct SubAgentTurn: Hashable, Sendable {
        let thread: String
        let turn: String
    }
    private struct SubAgentStop {
        enum Phase { case queued, awaitingEnd, uncertain }
        let requestID: Int
        var phase: Phase = .queued
    }
    private var subAgentStops: [SubAgentTurn: SubAgentStop] = [:]
    private var interruptRequests: [Int: SubAgentTurn] = [:]
    private let subAgentStopTimeout: TimeInterval
    private var codexWorktreeReader: CommandWorktreeReader?

    init(plan: AgentSessionPlan, cwd: URL, model: String, effort: String,
         serverListTimeout: TimeInterval, subAgentStopTimeout: TimeInterval) {
        self.plan = plan
        self.cwd = cwd
        self.model = model
        self.effort = effort
        self.serverListTimeout = serverListTimeout
        self.subAgentStopTimeout = subAgentStopTimeout
    }

    func preflight(binary: URL) -> AgentSessionPreflight? {
        let inventory = CodexServerInventory()
        return AgentSessionPreflight(read: { [cwd, serverListTimeout] in
            let output = try await inventory.read(binary: binary, cwd: cwd, timeout: serverListTimeout)
            return try AgentSessionArguments.enabledCodexServers(fromListJSON: output)
        }, cancel: { inventory.cancel() })
    }

    func processOptions(discovered: [String]) throws -> AgentSessionProcessOptions {
        let reader = plan.codexWorktreeTools ? try CommandWorktreeReader(root: cwd) : nil
        return AgentSessionProcessOptions(arguments: ["app-server", "--listen", "stdio://"], bindState: {
            self.userServers = discovered
            self.codexWorktreeReader = reader
        })
    }

    func didLaunch(on session: AgentSession) {
        var params: [String: Any] = ["clientInfo": ["name": "airoom_native", "title": "AI Room Native", "version": "0.2.0"]]
        if plan.codexWorktreeTools { params["capabilities"] = ["experimentalApi": true] }
        session.write(Self.codexLine(["id": 1, "method": "initialize", "params": params]))
    }

    func send(_ text: String, turn: [UUID], on session: AgentSession) {
        let request: (Int, String)? = session.withStateLock { stopped in
            guard !stopped, let thread = threadID else { return nil }
            let id = nextID
            nextID += 1
            turnStartRequestID = id
            return (id, thread)
        }
        guard let (id, thread) = request else { return }
        var params: [String: Any] = ["threadId": thread, "input": [["type": "text", "text": text]]]
        if !model.isEmpty { params["model"] = model }
        if !effort.isEmpty { params["effort"] = effort }
        session.write(Self.codexLine(["id": id, "method": "turn/start", "params": params]), turn: turn)
    }

    func clearTurn() { turnStartRequestID = nil }

    func didStop() {
        interruptRequests.removeAll()
        subAgentStops.removeAll()
    }

    func receive(_ frame: [String: Any], on session: AgentSession) {
        if let method = frame["method"] as? String, let id = frame["id"] {
            if method == "item/tool/call", let reader = codexWorktreeReader,
               let params = frame["params"] as? [String: Any],
               let requestThread = params["threadId"] as? String,
               requestThread == session.withStateLock({ stopped in stopped ? nil : threadID }) {
                session.write(Self.codexLine(["id": id, "result": reader.reply(to: params)]))
                return
            }
            // Other server requests (approval, elicitation) are never granted.
            if let line = try? CodexServerWire.rejectServerRequest(id: id, method: method) { session.write(line) }
            return
        }
        if let id = frame["id"] as? Int {
            if handleInterruptResponse(id: id, error: frame["error"] as? [String: Any], on: session) { return }
            let isTurnStart = session.withStateLock { _ in
                guard turnStartRequestID == id else { return false }
                turnStartRequestID = nil
                return true
            }
            if let error = frame["error"] as? [String: Any] {
                guard id == 1 || id == 2 || isTurnStart else { return }
                let reason = String(describing: error["message"] ?? error)
                session.reportNote(AgentNote.codexError.text(reason))
                if id == 1 || id == 2 {
                    session.finished((id == 1 ? AgentNote.initializeFailed : .threadFailed).text())
                    session.stop()
                } else {
                    _ = takeReply(on: session)
                    session.turnEnded(.failed(reason))
                }
                return
            }
            if id == 1 {
                session.write(Self.codexLine(["method": "initialized"]))
                session.write(Self.codexLine(["id": 2, "method": "thread/start", "params": codexThreadParameters()]))
            } else if id == 2 {
                guard let result = frame["result"] as? [String: Any],
                      let thread = (result["thread"] as? [String: Any])?["id"] as? String else {
                    session.finished(FailureNote.codexNoSession.text())
                    session.stop()
                    return
                }
                session.readyToSend { threadID = thread }
            }
            return
        }
        // Sub-agents Codex starts on its own report through the same stream.
        // Their messages and turn ends are not this session's.
        if let eventThread = (frame["params"] as? [String: Any])?["threadId"] as? String,
           eventThread != session.withStateLock({ _ in threadID }) {
            // No setting turns Codex's sub-agents off (tried 2026-12-05), so each
            // of their turns is interrupted as it starts: they would spend the
            // owner's quota outside AI Room's view.
            let turn = (frame["params"] as? [String: Any])?["turn"] as? [String: Any]
            switch frame["method"] as? String {
            case "turn/started":
                if let id = turn?["id"] as? String { interruptSubAgent(SubAgentTurn(thread: eventThread, turn: id), on: session) }
            case "turn/completed":
                if let id = turn?["id"] as? String {
                    subAgentEnded(SubAgentTurn(thread: eventThread, turn: id), status: turn?["status"] as? String ?? "unknown", on: session)
                }
            default: break
            }
            return
        }
        switch frame["method"] as? String {
        case "item/completed":
            if let item = (frame["params"] as? [String: Any])?["item"] as? [String: Any],
               item["type"] as? String == "agentMessage", let text = item["text"] as? String, !text.isEmpty {
                session.withStateLock { _ in codexReply.append(text) }
            }
        case "turn/completed":
            let reply = takeReply(on: session)
            let turn = (frame["params"] as? [String: Any])?["turn"] as? [String: Any]
            if turn?["status"] as? String == "completed", !reply.isEmpty { session.reportReply(reply) }
            if turn?["status"] as? String == "failed" {
                let reason = (turn?["error"] as? [String: Any])?["message"] as? String ?? AgentNote.codexTurnFailed.text()
                session.reportNote(AgentNote.codexError.text(reason))
                session.turnEnded(.failed(reason))
            } else {
                session.turnEnded()
            }
        case "mcpServer/startupStatus/updated":
            if let params = frame["params"] as? [String: Any], params["name"] as? String == plan.server,
               params["status"] as? String == "failed" {
                session.reportNote(AgentNote.toolFailed.text(plan.server))
            }
        default: break
        }
    }

    private func codexThreadParameters() -> [String: Any] {
        var params: [String: Any] = [
            "cwd": cwd.path, "approvalPolicy": "never", "ephemeral": true, "sandbox": "read-only",
            "config": plan.codexThreadConfig(userServers),
        ]
        if plan.codexWorktreeTools {
            params["dynamicTools"] = CommandWorktreeReader.tools
            params["environments"] = []
        }
        return params
    }

    private func interruptSubAgent(_ turn: SubAgentTurn, on session: AgentSession) {
        let id: Int? = session.withStateLock { stopped in
            guard !stopped, subAgentStops[turn] == nil else { return nil }
            let id = nextID; nextID += 1
            interruptRequests[id] = turn
            subAgentStops[turn] = SubAgentStop(requestID: id)
            session.enqueueNote(AgentNote.subAgentStarted.text())
            return id
        }
        guard let id else { return }
        session.write(Self.codexLine(["id": id, "method": "turn/interrupt", "params": ["threadId": turn.thread, "turnId": turn.turn]])) { [weak self, weak session] in
            guard let session else { return }
            self?.interruptWasSent(id: id, turn: turn, on: session)
        }
    }

    private func interruptWasSent(id: Int, turn: SubAgentTurn, on session: AgentSession) {
        let waiting = session.withStateLock { stopped in
            guard !stopped, let stop = subAgentStops[turn],
                  stop.requestID == id, stop.phase == .queued else { return false }
            subAgentStops[turn]?.phase = .awaitingEnd
            return true
        }
        guard waiting else { return }

        let timeout = subAgentStopTimeout
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self, weak session] in
            guard let self, let session else { return }
            session.withStateLock { stopped in
                guard !stopped, let stop = self.subAgentStops[turn],
                      stop.requestID == id, stop.phase == .awaitingEnd else { return }
                self.subAgentStops[turn]?.phase = .uncertain
                self.interruptRequests.removeValue(forKey: id)
                session.enqueueNote(AgentNote.subAgentSilent.text("\(Int(timeout.rounded()))"))
            }
        }
    }

    private func handleInterruptResponse(id: Int, error: [String: Any]?, on session: AgentSession) -> Bool {
        session.withStateLock { _ in
            guard let turn = interruptRequests.removeValue(forKey: id) else { return false }
            if let error, subAgentStops[turn]?.requestID == id {
                subAgentStops[turn]?.phase = .uncertain
                session.enqueueNote(AgentNote.subAgentUnstoppable.text("\(error["message"] ?? "未知錯誤")"))
            }
            return true
        }
    }

    private func subAgentEnded(_ turn: SubAgentTurn, status: String, on session: AgentSession) {
        session.withStateLock { _ in
            guard let stop = subAgentStops.removeValue(forKey: turn) else { return }
            interruptRequests.removeValue(forKey: stop.requestID)
            session.enqueueNote(status == "interrupted" ? AgentNote.subAgentStopped.text()
                                               : AgentNote.subAgentFinished.text(status))
        }
    }

    private func takeReply(on session: AgentSession) -> String {
        session.withStateLock { _ in
            let reply = codexReply.joined(separator: "\n\n")
            codexReply.removeAll()
            return reply
        }
    }

    private static func codexLine(_ object: [String: Any]) -> Data {
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data()
        data.append(0x0A)
        return data
    }
}
