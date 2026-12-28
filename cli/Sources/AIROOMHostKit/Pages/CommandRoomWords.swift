import AIROOMCore
import AIROOMIdentity
import AIROOMWording
import Foundation

/// Words of the command rooms. What the core reports is put into words by AIROOMWording. The Mac
/// keeps the words for approvals and for a changed delivery in its views, so those are copied here.
extension HostWords {
    func commandIssue(_ issue: CommandRoomIssue) -> String { issue.displayText }
    func commandFailure(_ error: any Error) -> String { CommandLogPresentation(language: language).failure(error) }

    /// Mac: CommandRoomLabels.body(_:task:). The app's own lines follow the interface; what someone wrote stays.
    func commandLine(_ entry: CommandEntry, of task: CommandTask?) -> String {
        let log = CommandLogPresentation(language: language)
        return switch entry.kind {
        case .system, .approval: log.text(entry.body)
        case .taskResult: task.map { log.report(entry.body, of: $0) } ?? entry.body
        case .owner, .commander, .dispatch: entry.body
        }
    }

    /// Mac: NewCommandRoomSheet.commanderTitle(_:). Just the name when the member is named after its program.
    func commander(_ name: String, program: Executor) -> String {
        let program = program == .claude ? "Claude" : program.rawValue
        return name == program ? name : "\(name) · \(program)"
    }

    /// Mac: CommandRoomLabels.approvalTitle(_:).
    func commandApprovalTitle(_ approval: CommandApproval) -> String {
        switch approval.action {
        case .commit(let path, let change, _):
            change == .deleted ? pick("刪除並提交 \(path)", "Delete and commit \(path)") : pick("提交 \(path)", "Commit \(path)")
        case .spend: pick("預算用完了", "The budget is used up")
        case .touch(let path): pick("動到 \(path)", "Touch \(path)")
        case .push(let branch): pick("推送 \(branch)", "Push \(branch)")
        case .openPullRequest(let branch): pick("交回分支 \(branch)", "Hand back \(branch)")
        }
    }

    /// Mac: CommandRoomLabels.approvalReason(_:).
    func commandApprovalReason(_ approval: CommandApproval) -> String {
        switch approval.reason {
        case .deletesFile: return pick("這筆改動會刪除檔案。", "This change deletes a file.")
        case .largeRemoval:
            guard case .commit(_, _, let fraction) = approval.action else {
                return pick("這筆改動刪掉這個檔案一半以上的行。", "This change removes more than half of the file's lines.")
            }
            let percent = Int((fraction * 100).rounded())
            return pick("這筆改動刪掉這個檔案 \(percent)% 的行。", "This change removes \(percent)% of the file's lines.")
        case .sensitivePath: return pick("這是敏感檔（CI、git 設定或 agent 指示）。", "This is a sensitive file (CI, git settings or agent instructions).")
        case .remote:
            guard case .openPullRequest = approval.action else { return pick("這會動到遠端。", "This touches a remote.") }
            return pick("指揮官回報完成。看過 commit，再決定要不要把分支交回你的 repo、推送並開 PR。",
                        "The commander reports the goal reached. Look over the commits, then decide whether to hand the branch back, push it and open a pull request.")
        case .outsideWorktree: return pick("這在 WIP 區之外。", "This is outside the worktree.")
        case .budgetExhausted: return pick("房間暫停了。要繼續，先調高預算再核准。", "The room is paused. Raise the budget, then approve to continue.")
        }
    }

    /// Mac: CommandRoomDeliverySheet.previewChanges(from:to:).
    func commandChanges(from previous: CommandDeliveryPlan, to current: CommandDeliveryPlan) -> String {
        var lines = [pick("交回內容已更新，請查看後再次確認。", "Delivery details changed. Review them and confirm again.")]
        let known = Set(previous.commits.map(\.hash))
        let added = current.commits.filter { !known.contains($0.hash) }
        if !added.isEmpty {
            let summary = added.prefix(4).map { "\($0.hash.prefix(8)) \($0.subject)" }.joined(separator: "、")
            lines.append(pick("新增 \(added.count) 個 commit（\(summary)）", "\(added.count) new commits (\(summary))"))
        } else if previous.commits != current.commits || previous.head != current.head {
            lines.append(pick("分支上的 commit 已變更。", "The commits on the branch changed."))
        }
        if previous.pushDestinations != current.pushDestinations {
            lines.append(pick("推送目的地已變更，請重新選擇是否推送。", "Push destinations changed. Choose again whether to push."))
        } else if previous.canOpenPullRequest != current.canOpenPullRequest {
            lines.append(pick("開 PR 的可用狀態已變更。", "Pull request availability changed."))
        }
        if previous.gitDataOnly != current.gitDataOnly {
            lines.append(pick("工作樹的位置已變更，請重新確認回收範圍。", "The worktree location changed. Check what will be recycled."))
        }
        if previous.uncommitted != current.uncommitted || previous.ignored != current.ignored {
            lines.append(pick("WIP 區的本機檔案狀態已變更。", "Local files in the worktree changed."))
        }
        if previous.localBranchHead != current.localBranchHead {
            lines.append(pick("本機 repo 裡的同名分支有變更。", "The branch of the same name in the local repository changed."))
        } else if previous.keptBy != current.keptBy {
            lines.append(pick("保留交回內容的本機分支有變更，請重新確認。", "The local branch keeping the delivered commit changed. Review it again."))
        }
        return lines.joined(separator: "\n")
    }

    /// Only seen when the page was a moment behind; it does not offer what cannot be done.
    func commandRefusal(_ why: CommandRoomDoor.Refusal) -> String {
        switch why {
        case .closed: pick("資料現在不能修改。", "The data cannot be changed right now.")
        case .noSuchRoom: pick("找不到這間指揮室。", "This command room was not found.")
        case .ended: pick("這間指揮室已結束。", "This room has ended.")
        case .busy: pick("這件事正在處理，請等它結束。", "This is already being worked on. Wait until it is done.")
        case .notChanged: pick("沒有改成功，請看一下指揮室現在的狀態。", "This was not changed. Look at the room's current state.")
        case .noFolder: pick("請先選專案資料夾。", "Choose a project folder first.")
        case .noSuchFolder: pick("找不到這個資料夾，請填完整路徑。", "This folder was not found. Enter its full path.")
        case .noGoal: pick("請先寫下目標。", "Write the goal first.")
        case .noMembers: pick("請重新選參加的成員，有人已經不在了。", "Choose the members again. Someone is no longer there.")
        case .cannotCommand: pick("這位成員不能當指揮官。", "This member cannot be the commander.")
        case .alreadyRunning: pick("這間指揮室已經在進行。", "This room is already running.")
        case .alreadyStarting: pick("這間指揮室正在開始。", "This room is already starting.")
        case .notStarted: pick("指揮室沒有開始工作，目前是暫停的。", "The room did not start working and is paused.")
        case .notRunning: pick("這間指揮室沒有在進行。", "This room is not running.")
        case .nothingToStop: pick("沒有正在進行的工作可以中止。", "There is no work to stop.")
        case .nothingToSay: pick("還沒有要送出的內容。", "There is nothing to send yet.")
        case .notSent: pick("訊息沒有送出。", "The message was not sent.")
        case .noQuestion: pick("這個資料夾現在不用初始化。", "This folder does not need to be initialised now.")
        case .alreadyDecided: pick("這張核准卡已經處理過了。", "This request was already decided.")
        case .approvalChanged: pick("這張核准卡的內容變了，請再看一次。", "What this card asks for has changed. Look at it again.")
        case .budgetTooLow: pick("新預算要比已經用掉的次數多。", "The new budget has to be more than what was used.")
        case .needsReview: pick("交回分支要先看過內容再決定。", "Look over the branch before you hand it back.")
        case .notDecided: pick("沒有核准成功，請看指揮室的紀錄。", "The approval did not go through. See the room's log.")
        case .nothingToDeliver: pick("這間指揮室現在沒有可以交回的分支。", "This room has no branch to hand back right now.")
        case .reviewChanged: pick("要交回的內容已經不是這一份，請重新查看。", "What would be handed back is no longer this. Review it again.")
        case .noRemote: pick("這個 repo 沒有 origin，不能推送。", "This repository has no origin to push to.")
        case .noPullRequest: pick("現在不能開 PR。", "A pull request cannot be opened right now.")
        case .noTitle: pick("請先填 PR 標題。", "Enter a title for the pull request first.")
        case .cannotUpgrade: pick("這間指揮室現在不能升級成專案。", "This room cannot become a project right now.")
        }
    }
}
