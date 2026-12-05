import Foundation

/// The text a command room sends the commander: tool answers and events.
/// Pure, so the wording is tested without running anything.
public struct CommandRoomReplies {
    public var english: Bool
    /// A member's display name.
    public var name: (MemberID) -> String

    public init(english: Bool, name: @escaping (MemberID) -> String) {
        self.english = english
        self.name = name
    }

    func t(_ zh: String, _ en: String) -> String { english ? en : zh }

    public static func shortID(_ id: UUID) -> String { String(id.uuidString.prefix(8)).lowercased() }

    public func status(_ status: CommandTaskStatus) -> String {
        switch status {
        case .queued: return t("排隊中", "queued")
        case .running: return t("執行中", "running")
        case .waitingQuota: return t("等額度", "waiting for quota")
        case .done: return t("完成", "done")
        case .failed: return t("失敗", "failed")
        case .cancelled: return t("已中止", "cancelled")
        case .interrupted: return t("已中斷", "interrupted")
        }
    }

    func list(_ items: [String]) -> String { items.joined(separator: english ? ", " : "、") }

    /// One line per task: ID, member, status.
    public func line(_ task: CommandTask) -> String {
        "\(task.id.uuidString.lowercased()) · \(name(task.member)) · \(status(task.status))"
    }

    /// Everything about one task the commander may need.
    public func detail(_ task: CommandTask, uncommitted: [String] = []) -> String {
        var lines = [line(task)]
        let result = task.result.trimmingCharacters(in: .whitespacesAndNewlines)
        if !result.isEmpty { lines.append(t("結果：", "Result: ") + String(result.prefix(3_000))) }
        if !task.commits.isEmpty {
            lines.append(t("已提交：", "Commits: ") + list(task.commits.map { String($0.prefix(8)) }))
        }
        if !task.unclaimedChanges.isEmpty {
            lines.append(t("沒申請就改的檔案（沒有提交）：", "Changed without a claim (not committed): ") + list(task.unclaimedChanges))
        }
        if !uncommitted.isEmpty {
            lines.append(t("申請了但沒提交的改動（留在 WIP 區）：", "Claimed but not committed (left in the worktree): ") + list(uncommitted))
        }
        return lines.joined(separator: "\n")
    }

    /// A task settled: sent to the commander as its own message.
    public func taskEvent(_ task: CommandTask, uncommitted: [String]) -> String {
        t("[AI Room] 任務結束。", "[AI Room] A task ended.") + "\n" + detail(task, uncommitted: uncommitted)
    }

    public struct MemberState {
        public var member: MemberID
        public var executor: Executor
        public var usesTools: Bool
        public var running: Int
        public var queued: Int
        /// Why the member cannot take work now, or nil.
        public var unavailable: String?
        public init(member: MemberID, executor: Executor, usesTools: Bool, running: Int, queued: Int, unavailable: String?) {
            self.member = member; self.executor = executor; self.usesTools = usesTools
            self.running = running; self.queued = queued; self.unavailable = unavailable
        }
    }

    public func members(_ states: [MemberState]) -> String {
        guard !states.isEmpty else { return t("這間指揮室沒有成員。", "This room has no members.") }
        return states.map { state in
            var parts = ["\(name(state.member)) (\(state.executor.rawValue))"]
            if let why = state.unavailable { parts.append(t("現在不能派工：", "cannot take work now: ") + why) }
            else if state.running > 0 { parts.append(t("忙碌中", "busy")) }
            else { parts.append(t("有空", "free")) }
            if state.queued > 0 { parts.append(t("排隊 \(state.queued) 個", "\(state.queued) queued")) }
            parts.append(state.usesTools ? t("會自己申請和提交檔案", "claims and commits files itself")
                                         : t("派工時必須列出 files，由 AI Room 代為申請和提交", "list `files` when you dispatch: AI Room claims and commits for it"))
            return "- " + parts.joined(separator: " · ")
        }.joined(separator: "\n")
    }

    public func reason(_ reason: CommandRiskReason) -> String {
        switch reason {
        case .deletesFile: return t("會刪除檔案", "it deletes a file")
        case .largeRemoval: return t("刪掉這個檔案一半以上的行", "it removes more than half of the file's lines")
        case .sensitivePath: return t("是敏感檔（CI、git 設定或 agent 指示）", "it is a sensitive file (CI, git settings or agent instructions)")
        case .remote: return t("會動到遠端", "it touches a remote")
        case .outsideWorktree: return t("在 WIP 區之外", "it is outside the worktree")
        case .budgetExhausted: return t("預算用完了", "the budget is used up")
        }
    }
}
