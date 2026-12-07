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

    func summary(_ entry: CommandEntry) -> String {
        if entry.kind == .owner { return CommandPrompt.owner(entry.body, english: english) }
        return "\(entry.author.map(name) ?? "AI Room"): \(entry.body)"
    }

    /// Used in the delivery preview and the saved result. The plan retains all entries for comparison.
    public static func ignoredWorktreeNotice(_ paths: [String], english: Bool) -> String {
        let heading = english
            ? "The worktree stays in place. Git ignores \(paths.count) local entries."
            : "Git 忽略了 \(paths.count) 筆本機項目，WIP 區會保留在原處。"
        let listed = paths.prefix(8)
        let remainder = paths.count > listed.count ? ["…"] : []
        return ([heading] + listed + remainder).joined(separator: "\n")
    }

    func delivery(_ outcome: CommandDeliveryOutcome) -> String {
        var lines = [t("分支 \(outcome.branch) 已交回你的 repo（\(outcome.head.prefix(8))）。", "The branch \(outcome.branch) is in your repository (\(outcome.head.prefix(8))).")]
        if outcome.pushed { lines.append(t("已推送到 origin。", "Pushed to origin.")) }
        if let url = outcome.pullRequestURL { lines.append(t("PR：", "Pull request: ") + url) }
        else if let url = outcome.compareURL { lines.append(t("開 PR 的連結：", "Open a pull request: ") + url) }
        if outcome.retired { lines.append(t("WIP 區和房間的 git 資料已移到垃圾桶。", "The worktree and the room's git data are in the Trash.")) }
        return (lines + outcome.problems).joined(separator: "\n")
    }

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
