import Foundation

/// A validated MCP tool call from a commander (`command` server) or a worker
/// (`worktree` server). Task IDs stay strings here; the store resolves them.
public enum CommandToolCall: Equatable, Sendable {
    case listMembers
    case dispatch(member: String, instruction: String, files: [String])
    case wait(taskIDs: [String], timeoutSeconds: Int)
    case taskStatus(taskID: String)
    case cancel(taskID: String)
    case askOwner(question: String)
    case report(summary: String, done: Bool)
    case claimFiles(paths: [String])
    case commit(path: String, message: String)
}

/// Tool definitions and argument checks for the command room's MCP servers.
/// Pure, like `LiveBodyTools`, so the rules are unit-tested.
public enum CommandTools {
    public enum Server: String, Sendable, CaseIterable {
        /// The commander's tools. Claude Code names them `mcp__command__dispatch` etc.
        case command
        /// A worker's lock and commit tools.
        case worktree
    }

    public enum ToolError: Error, Equatable {
        case unknownTool(String)
        case badArguments(String)
    }

    public static let maxInstruction = 8_000
    public static let maxText = 4_000
    public static let maxFiles = 50
    /// `wait` must answer before the CLI's MCP tool timeout (`AgentSessionArguments.toolTimeoutSeconds`).
    public static let maxWaitSeconds = 150

    public static func names(_ server: Server) -> [String] {
        switch server {
        case .command: return ["list_members", "dispatch", "wait", "task_status", "cancel", "ask_owner", "report"]
        case .worktree: return ["claim_files", "commit"]
        }
    }

    /// MCP tool definitions (`tools/list`).
    public static func definitions(_ server: Server, english: Bool) -> [[String: Any]] {
        func text(_ en: String, _ zh: String) -> String { english ? en : zh }
        func string(_ max: Int, _ en: String, _ zh: String) -> [String: Any] {
            ["type": "string", "maxLength": max, "description": text(en, zh)]
        }
        let files: [String: Any] = ["type": "array", "maxItems": maxFiles, "items": ["type": "string", "maxLength": 512],
                                    "description": text("Paths relative to the worktree root.", "相對於 worktree 根目錄的路徑。")]
        let taskID = string(64, "A task ID returned by dispatch.", "dispatch 回傳的任務 ID。")
        func tool(_ name: String, _ en: String, _ zh: String, required: [String] = [],
                  properties: [String: Any] = [:], readOnly: Bool) -> [String: Any] {
            ["name": name, "description": text(en, zh),
             "inputSchema": ["type": "object", "required": required, "additionalProperties": false, "properties": properties],
             "annotations": ["readOnlyHint": readOnly, "openWorldHint": false]]
        }
        switch server {
        case .command:
            return [
                tool("list_members", "The members you can dispatch to: name, program, whether they are free, and their quota.",
                     "可以派工的成員：名稱、執行程式、目前是否有空，以及額度狀態。", readOnly: true),
                tool("dispatch", "Give one member one task. Returns a task ID at once; the work runs in the background. List the files the task will change in `files` (required for members whose program has no tools for claiming).",
                     "派一個任務給一位成員。會立刻回傳任務 ID，工作在背景進行。把這個任務會改的檔案列在 files（成員的程式不能自己申請檔案時必填）。",
                     required: ["member", "instruction"],
                     properties: ["member": string(64, "Member name or ID.", "成員名稱或 ID。"),
                                  "instruction": string(maxInstruction, "What to do, with the context the member needs.", "要做什麼，以及成員需要知道的背景。"),
                                  "files": files], readOnly: false),
                tool("wait", "Wait until one of the given tasks (or any task, if none are given) finishes, for at most timeout_seconds. Returns the tasks that finished.",
                     "等指定的任務（沒指定就是任一任務）結束，最多等 timeout_seconds 秒。回傳已經結束的任務。",
                     properties: ["task_ids": ["type": "array", "maxItems": maxFiles, "items": taskID],
                                  "timeout_seconds": ["type": "integer", "minimum": 1, "maximum": maxWaitSeconds]], readOnly: true),
                tool("task_status", "One task's status, result, commits, and any files it changed without claiming them.",
                     "查一個任務的狀態、結果、已提交的 commit，以及它沒申請就改到的檔案。",
                     required: ["task_id"], properties: ["task_id": taskID], readOnly: true),
                tool("cancel", "Stop one task. Its uncommitted changes stay in the worktree.",
                     "中止一個任務。它還沒提交的改動會留在 worktree 裡。",
                     required: ["task_id"], properties: ["task_id": taskID], readOnly: false),
                tool("ask_owner", "Ask the owner a question. The answer arrives later as a message.",
                     "問擁有者一個問題。答覆之後會以訊息送回。",
                     required: ["question"], properties: ["question": string(maxText, "The question.", "問題。")], readOnly: true),
                tool("report", "Tell the owner where the work stands. done=true means the goal is reached and the branch is ready for a pull request (the owner approves before anything is pushed).",
                     "向擁有者回報進度。done=true 代表目標完成、分支可以開 PR（push 之前會先經擁有者核准）。",
                     required: ["summary"],
                     properties: ["summary": string(maxText, "What was done and what is left.", "做了什麼、還剩什麼。"),
                                  "done": ["type": "boolean", "default": false]], readOnly: false),
            ]
        case .worktree:
            return [
                tool("claim_files", "Claim files before you change them. All or nothing: if another task holds one of them, nothing is claimed and you are told who holds it.",
                     "改檔前先申請。全部拿到才算成功；有其他任務持有其中任何一個，就一個都不會申請到，並告訴你是誰持有。",
                     required: ["paths"], properties: ["paths": files], readOnly: false),
                tool("commit", "Call after you finish changing one file. AI Room commits that file alone with your message and releases its claim.",
                     "改完一個檔案就呼叫。AI Room 會用你的說明單獨提交這個檔案，並釋放它的申請。",
                     required: ["path", "message"],
                     properties: ["path": string(512, "The file you changed.", "你改完的檔案。"),
                                  "message": string(maxText, "What you changed and why, in one or two sentences.", "改了什麼、為什麼，一兩句話。")],
                     readOnly: false),
            ]
        }
    }

    /// Validates a `tools/call` for one server.
    public static func call(_ server: Server, name: String, arguments: [String: Any]) -> Result<CommandToolCall, ToolError> {
        guard names(server).contains(name) else { return .failure(.unknownTool(name)) }
        func text(_ key: String, max: Int) -> String {
            String((arguments[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(max))
        }
        // Paths keep their spaces (they can be part of a file name); blank entries are dropped.
        func list(_ key: String) -> [String] {
            (arguments[key] as? [Any] ?? []).compactMap { $0 as? String }
                .map { $0.trimmingCharacters(in: .newlines) }
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        }
        func flag(_ key: String) -> Bool {
            if let number = arguments[key] as? NSNumber { return number.boolValue }
            let text = (arguments[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return ["true", "yes", "1", "on"].contains(text)
        }
        func required(_ key: String, max: Int) -> Result<String, ToolError> {
            let value = text(key, max: max)
            return value.isEmpty ? .failure(.badArguments("\(key) is empty")) : .success(value)
        }
        switch name {
        case "list_members":
            return .success(.listMembers)
        case "dispatch":
            let files = list("files")
            guard files.count <= maxFiles else { return .failure(.badArguments("at most \(maxFiles) files")) }
            return required("member", max: 64).flatMap { member in
                required("instruction", max: maxInstruction).map { .dispatch(member: member, instruction: $0, files: files) }
            }
        case "wait":
            let seconds = (arguments["timeout_seconds"] as? NSNumber)?.intValue ?? maxWaitSeconds
            return .success(.wait(taskIDs: list("task_ids"), timeoutSeconds: min(maxWaitSeconds, max(1, seconds))))
        case "task_status":
            return required("task_id", max: 64).map { .taskStatus(taskID: $0) }
        case "cancel":
            return required("task_id", max: 64).map { .cancel(taskID: $0) }
        case "ask_owner":
            return required("question", max: maxText).map { .askOwner(question: $0) }
        case "report":
            return required("summary", max: maxText).map { .report(summary: $0, done: flag("done")) }
        case "claim_files":
            let paths = list("paths")
            guard !paths.isEmpty else { return .failure(.badArguments("paths is empty")) }
            guard paths.count <= maxFiles else { return .failure(.badArguments("at most \(maxFiles) paths")) }
            return .success(.claimFiles(paths: paths))
        case "commit":
            let path = String((arguments["path"] as? String ?? "").trimmingCharacters(in: .newlines).prefix(512))
            guard !path.trimmingCharacters(in: .whitespaces).isEmpty else { return .failure(.badArguments("path is empty")) }
            return required("message", max: maxText).map { .commit(path: path, message: $0) }
        default:
            return .failure(.unknownTool(name))
        }
    }
}
