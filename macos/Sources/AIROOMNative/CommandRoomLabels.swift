import SwiftUI
import AIROOMCore

/// The words and colours the command room's screens use for its saved states.
struct CommandRoomLabels: BilingualPresentation {
    let language: InterfaceLanguage
    let name: (MemberID) -> String
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, language) }

    func status(_ room: CommandRoom) -> String {
        switch room.status {
        case .preparing: return room.branch.isEmpty ? t("還沒開始", "Not started") : t("準備中", "Preparing")
        case .running: return t("進行中", "Running")
        case .paused: return t("已暫停", "Paused")
        case .finished: return t("已完成", "Finished")
        case .stopped: return t("已結束", "Ended")
        }
    }

    func tint(_ status: CommandRoomStatus) -> Color {
        switch status {
        case .preparing: return StudioTheme.slate
        case .running: return StudioTheme.violet
        case .paused: return StudioTheme.warning
        case .finished: return StudioTheme.moss
        case .stopped: return StudioTheme.slate
        }
    }

    func status(_ status: CommandTaskStatus) -> String {
        switch status {
        case .queued: return t("排隊中", "Queued")
        case .running: return t("執行中", "Running")
        case .waitingQuota: return t("等額度", "Waiting for quota")
        case .done: return t("完成", "Done")
        case .failed: return t("失敗", "Failed")
        case .cancelled: return t("已中止", "Cancelled")
        case .interrupted: return t("已中斷", "Interrupted")
        }
    }

    func tint(_ status: CommandTaskStatus) -> Color {
        switch status {
        case .queued, .cancelled: return StudioTheme.slate
        case .running: return StudioTheme.violet
        case .waitingQuota, .interrupted: return StudioTheme.warning
        case .done: return StudioTheme.moss
        case .failed: return .red
        }
    }

    /// A task that did not finish holds the reason instead of the member's report.
    func result(_ task: CommandTask) -> String { task.status == .done ? task.result : failure(task.result) }

    /// Log lines are written in the interface language, except for the error a program reported.
    func body(_ entry: CommandEntry, task: CommandTask? = nil) -> String {
        switch entry.kind {
        case .taskResult:
            guard let task, !task.result.isEmpty, let error = entry.body.range(of: task.result, options: .backwards) else { return entry.body }
            return entry.body.replacingCharacters(in: error, with: result(task))
        case .system:
            guard let mark = entry.body.range(of: " · ") else { return entry.body }
            return entry.body[..<mark.upperBound] + failure(String(entry.body[mark.upperBound...]))
        case .owner, .commander, .dispatch, .approval: return entry.body
        }
    }

    /// "Used 3 of 20 calls", or "3 calls (no limit)".
    func budget(_ budget: CommandBudget) -> String {
        budget.isUnlimited
            ? t("已用 \(budget.used) 次（無上限）", "\(budget.used) calls (no limit)")
            : t("已用 \(budget.used)／\(budget.limit) 次", "\(budget.used) of \(budget.limit) calls")
    }

    /// What the card asks the owner to allow.
    func approvalTitle(_ approval: CommandApproval) -> String {
        switch approval.action {
        case .commit(let path, let change, _):
            return change == .deleted ? t("刪除並提交 \(path)", "Delete and commit \(path)") : t("提交 \(path)", "Commit \(path)")
        case .spend: return t("預算用完了", "The budget is used up")
        case .touch(let path): return t("動到 \(path)", "Touch \(path)")
        case .push(let branch): return t("推送 \(branch)", "Push \(branch)")
        case .openPullRequest(let branch): return t("交回分支 \(branch)", "Hand back \(branch)")
        }
    }

    /// Why it stopped, in the owner's words.
    func approvalReason(_ approval: CommandApproval) -> String {
        switch approval.reason {
        case .deletesFile: return t("這筆改動會刪除檔案。", "This change deletes a file.")
        case .largeRemoval:
            if case .commit(_, _, let fraction) = approval.action {
                return t("這筆改動刪掉這個檔案 \(Int((fraction * 100).rounded()))% 的行。",
                         "This change removes \(Int((fraction * 100).rounded()))% of the file's lines.")
            }
            return t("這筆改動刪掉這個檔案一半以上的行。", "This change removes more than half of the file's lines.")
        case .sensitivePath: return t("這是敏感檔（CI、git 設定或 agent 指示）。", "This is a sensitive file (CI, git settings or agent instructions).")
        case .remote:
            if case .openPullRequest = approval.action {
                return t("指揮官回報完成。看過 commit，再決定要不要把分支交回你的 repo、推送並開 PR。",
                         "The commander reports the goal reached. Look over the commits, then decide whether to hand the branch back, push it and open a pull request.")
            }
            return t("這會動到遠端。", "This touches a remote.")
        case .outsideWorktree: return t("這在 WIP 區之外。", "This is outside the worktree.")
        case .budgetExhausted: return t("房間暫停了。要繼續，先調高預算再核准。", "The room is paused. Raise the budget, then approve to continue.")
        }
    }

    func decision(_ approval: CommandApproval) -> String? {
        switch approval.decision {
        case .approved: return t("已核准", "Approved")
        case .rejected: return t("已拒絕", "Rejected")
        case .expired: return t("已失效", "Expired")
        case nil: return nil
        }
    }

    func tint(_ decision: CommandApprovalDecision?) -> Color {
        switch decision {
        case .approved: return StudioTheme.moss
        case .rejected: return .red
        case .expired, nil: return StudioTheme.slate
        }
    }
}
