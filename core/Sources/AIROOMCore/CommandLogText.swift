/// The app's own lines in a command room's log. They are saved in the interface language of that
/// moment, so a host can meet either one and show it in the language of now.
package enum CommandLogText: CaseIterable, Sendable {
    // Starting, pausing and stopping.
    case movedToRepositoryRoot, worktreeReady, paused, stoppedAll
    case turnFailed, turnNotSent, turnUnconfirmed, conversationEnded, cannotContinue, gitChanged
    case taskCancelled, goalReached, upgraded

    // What waits for the owner, and what the owner decided.
    case needsApproval, approvalExpired, committed, commitStopped, commitUnclear, commitRejected
    case ownerContinued, stillOutOfBudget, budgetUsedUp, keepsBranch

    // Handing the branch back: one entry, one line for each step.
    case delivered, pushed, pullRequest, compare, retired, moveWorktree, recycledGitData
    case noOrigin, noGitHubTool, deliveryStopped, keptWithChanges, keptForRetry
    case upstreamFailed, pushFailed, pullRequestFailed, retireFailed, ignoredFiles
    // Saved Windows cleanup notices. A different host may reopen this log.
    case recycleLongPath, recycleBusy, recycleDenied, recycleName, recycleUnavailable, recycleUnconfirmed
    case restoreWorktree

    // Why a task did not run. Saved as its result.
    case pathsRefused, pathsUnclear, quotaUntil, quotaUnknown, quotaSampleEmpty

    // A task's report, after its first line.
    case result, commits, unclaimed, uncommitted

    private typealias Words = (zh: String, english: String)

    /// These words are also the record of *where* an older delivery went.
    /// Never relabel an existing Explorer or Finder move as an app move.
    private var words: Words {
        switch self {
        case .movedToRepositoryRoot:
            ("指揮室要從 repo 的最上層開，已改用「%@」。", "A command room works from the top of the repository, so it uses %@.")
        case .worktreeReady:
            ("WIP 區已建立：%@，分支 %@。你 checkout 裡還沒提交的改動不會帶進來。",
             "The worktree is ready at %@, on the branch %@. Uncommitted changes in your checkout are not included.")
        case .paused:
            ("已暫停：不會開始新任務，也不會送訊息給指揮官。執行中的任務會繼續。",
             "Paused: no new task starts and the commander gets no messages. Running tasks go on.")
        case .stoppedAll:
            ("已全部中止。WIP 區裡還沒提交的改動都保留著。按「繼續」會開新的指揮官對話。",
             "Everything was stopped. Uncommitted changes stay in the worktree. Continue starts a new commander conversation.")
        case .turnFailed:
            ("指揮官這一輪失敗，本輪預算保留：%@ 房間已暫停。按「繼續」會開新的對話。",
             "The commander turn failed. This call still counts: %@ The room is paused. Continue starts a new conversation.")
        case .turnNotSent:
            ("訊息未送出，已退回本輪預算。 房間已暫停。按「繼續」會開新的對話。",
             "The message was not sent. This call was refunded. The room is paused. Continue starts a new conversation.")
        case .turnUnconfirmed:
            ("無法確認指揮官是否完成這一輪，本輪預算保留。 房間已暫停。按「繼續」會開新的對話。",
             "The commander's turn did not finish in time or was interrupted. This call still counts. The room is paused. Continue starts a new conversation.")
        case .conversationEnded:
            ("指揮官的對話結束了（%@）。按「繼續」會開新的對話。", "The commander's conversation ended (%@). Continue starts a new one.")
        case .cannotContinue: ("指揮官無法繼續 · %@", "The commander could not continue · %@")
        case .gitChanged:
            ("偵測到 AI Room 以外的 git 操作，已暫停房間：%@", "Git was changed outside AI Room, so the room is paused: %@")
        case .taskCancelled: ("任務已中止。", "The task was cancelled.")
        case .upgraded:
            ("已升級成專案「%@」，專案資料夾就是這間指揮室的 WIP 區。這間指揮室保留為紀錄。",
             "Upgraded to the project %@, whose folder is this room's worktree. This room stays as a record.")
        case .goalReached:
            ("指揮官回報目標完成，等你看過分支再決定。", "The commander reports the goal reached; the branch waits for your review.")

        case .needsApproval: ("要提交「%@」需要你核准：%@。", "Committing %@ needs your approval: %@.")
        case .approvalExpired: ("「%@」的核准已失效。請重新送出目前的改動。", "Approval for %@ expired. Submit the current change again.")
        case .committed: ("已提交「%@」（%@），已釋放檔案鎖。", "Committed %@ (%@) and released its lock.")
        case .commitStopped: ("這次提交已中止。", "This commit was stopped.")
        case .commitUnclear:
            ("現在無法確認「%@」實際通往哪裡，所以還沒有提交。請稍後再試。",
             "AI Room cannot tell right now where %@ leads, so it was not committed. Try again later.")
        case .commitRejected: ("擁有者拒絕提交 %@，改動留在 WIP 區。", "The owner rejected committing %@; the change stays in the worktree.")
        case .ownerContinued: ("擁有者讓房間繼續。", "The owner let the room continue.")
        case .stillOutOfBudget: ("預算用完，房間維持暫停。", "The budget is used up; the room stays paused.")
        case .budgetUsedUp:
            ("預算用完了（已用 %@／%@ 次），房間暫停。要繼續請先調高預算再核准。",
             "The budget is used up (%@ of %@ calls); the room is paused. Raise the budget, then approve to continue.")
        case .keepsBranch: ("擁有者先不交回分支。", "The owner is not handing the branch back for now.")

        case .delivered: ("分支 %@ 已交回你的 repo（%@）。", "The branch %@ is in your repository (%@).")
        case .pushed: ("已推送到 origin。", "Pushed to origin.")
        case .pullRequest: ("PR：%@", "Pull request: %@")
        case .compare: ("開 PR 的連結：%@", "Open a pull request: %@")
        case .retired: ("WIP 區和房間的 git 資料已移到垃圾桶。", "The worktree and the room's git data are in the Trash.")
        case .moveWorktree:
            ("分支已交回。工作樹內的路徑太長，無法安全回收。請將「%@」整個移到其他位置並確認內容完整，再重試。只會回收房間的 Git 資料。",
             "Branch handed back. A path in the worktree is too long to recycle safely. Move the entire folder “%@” elsewhere, verify its contents and retry. Only the room’s Git data will be recycled.")
        case .recycledGitData:
            ("已回收房間的 Git 資料。自行移走的工作樹未變動。", "The room’s Git data was recycled. The moved worktree was left untouched.")
        case .noOrigin: ("這個 repo 沒有 origin，分支只留在本機。", "The repository has no origin; the branch stays local.")
        case .noGitHubTool: ("找不到 gh，請用比較連結自己開 PR。", "gh was not found; open the pull request from the compare link.")
        case .deliveryStopped: ("交回已中止，WIP 區保留在原處。", "Delivery was stopped. The worktree stays in place.")
        case .keptWithChanges:
            ("WIP 區還有沒提交的改動（%@），所以保留在原處。", "The worktree has uncommitted changes (%@), so it stays where it is.")
        case .keptForRetry: ("WIP 區保留在原處，可以再次交回來重試推送。", "The worktree stays in place so delivery can retry the push.")
        case .upstreamFailed: ("已推送，但無法設定追蹤分支：%@", "Pushed, but could not set the upstream: %@")
        case .pushFailed: ("推送失敗：%@", "The push failed: %@")
        case .pullRequestFailed: ("開 PR 失敗：%@", "Opening the pull request failed: %@")
        case .retireFailed: ("WIP 區沒有移到垃圾桶：%@", "The worktree was not moved to the Trash: %@")
        case .recycleLongPath:
            ("資料夾或其中的項目路徑太長，無法確保從資源回收筒還原。已保留在「%@」。請先備份，再縮短過長的路徑後重試。",
             "A path is too long to restore safely from the Recycle Bin. The item remains at “%@”. Back it up, shorten the long path and try again.")
        case .recycleBusy:
            ("檔案正被使用，無法移到資源回收筒。已保留在「%@」。請關閉占用檔案的程式後重試。",
             "A file is in use. The item remains at “%@”. Close the program using the file and try again.")
        case .recycleDenied:
            ("權限不足，無法移到資源回收筒。已保留在「%@」。請確認存取權限後重試。",
             "Access was denied. The item remains at “%@”. Check permissions and try again.")
        case .recycleName:
            ("無法確認資源回收筒能還原原名。已保留在「%@」。請確認名稱與連結後重試。",
             "The Recycle Bin may not restore the original name. The item remains at “%@”. Check the names and links and try again.")
        case .recycleUnavailable:
            ("Windows 未能將項目移到資源回收筒。已保留在「%@」。請確認資源回收筒可用且空間足夠後重試。",
             "Windows could not recycle the item. It remains at “%@”. Check that the Recycle Bin is available and has space, then try again.")
        case .recycleUnconfirmed:
            ("無法確認回收結果。請先檢查原位置「%@」和資源回收筒，確認原件後再重試。",
             "The move could not be verified. Check the original location “%@” and the Recycle Bin before trying again.")
        case .restoreWorktree:
            ("工作樹已移到資源回收筒。請先將它還原到「%@」，再重試清理。",
             "The worktree is already in the Recycle Bin. Restore it to “%@” before retrying cleanup.")
        case .ignoredFiles:
            (CommandFailureNote.ignoredFiles.rawValue, "The worktree stays in place. Git ignores %@ local entries.%@")

        case .pathsRefused: ("這些路徑不能申請：%@", "These paths cannot be claimed: %@")
        case .pathsUnclear:
            ("現在無法確認這些路徑實際通往哪裡，所以一個檔案都沒有申請：%@。請稍後再試。",
             "AI Room cannot tell right now where these paths lead, so no file was claimed: %@. Try again later.")
        case .quotaUntil: ("額度用完了，預計 %@ 恢復。", "Out of quota until about %@.")
        case .quotaUnknown: ("額度用完了，還不知道何時恢復。", "Out of quota; the reset time is not known yet.")
        case .quotaSampleEmpty: ("最新的官方額度顯示已經用完。", "The latest official quota sample shows none left.")

        case .result: ("結果：%@", "Result: %@")
        case .commits: ("已提交：%@", "Commits: %@")
        case .unclaimed: ("沒申請就改的檔案（沒有提交）：%@", "Changed without a claim (not committed): %@")
        case .uncommitted: ("申請了但沒提交的改動（留在 WIP 區）：%@", "Claimed but not committed (left in the worktree): %@")
        }
    }

    /// Written only by Windows. Other hosts still need both translations
    /// when they open a room that used AI Room's private recycle area.
    private var appTrash: Words? {
        switch self {
        case .retired:
            ("工作樹和房間的 Git 資料已移到 AI Room 回收區。",
             "The worktree and the room’s Git data are in AI Room Trash.")
        case .recycledGitData:
            ("房間的 Git 資料已移到 AI Room 回收區。自行移走的工作樹未變動。",
             "The room’s Git data is in AI Room Trash. The moved worktree was left untouched.")
        case .retireFailed:
            ("工作樹未能移到 AI Room 回收區。%@", "The worktree could not be moved to AI Room Trash. %@")
        case .recycleLongPath:
            ("路徑太長，無法從 AI Room 回收區安全還原。已保留在「%@」。請先備份，再縮短過長的路徑後重試。",
             "A path is too long to restore safely from AI Room Trash. The item remains at “%@”. Back it up, shorten the long path and try again.")
        case .recycleBusy:
            ("檔案正被使用，無法移到 AI Room 回收區。已保留在「%@」。請關閉占用檔案的程式後重試。",
             "A file is in use. The item could not be moved to AI Room Trash and remains at “%@”. Close the program using the file and try again.")
        case .recycleDenied:
            ("權限不足，無法移到 AI Room 回收區。已保留在「%@」。請確認存取權限後重試。",
             "Access was denied. The item could not be moved to AI Room Trash and remains at “%@”. Check permissions and try again.")
        case .recycleName:
            ("無法確認 AI Room 回收區能還原原名。已保留在「%@」。請確認名稱與連結後重試。",
             "AI Room Trash may not restore the original name. The item remains at “%@”. Check the names and links and try again.")
        case .recycleUnavailable:
            ("無法移到 AI Room 回收區。已保留在「%@」。請確認磁碟可用且空間足夠後重試。",
             "The item could not be moved to AI Room Trash. It remains at “%@”. Check that the drive is available and has space, then try again.")
        case .recycleUnconfirmed:
            ("無法確認回收結果。請先檢查原位置「%@」和設定中的 AI Room 回收區，確認原件後再重試。",
             "The move could not be verified. Check the original location “%@” and AI Room Trash in Settings before trying again.")
        case .restoreWorktree:
            ("工作樹已移到 AI Room 回收區。請先到「設定」將它還原到「%@」，再重試清理。",
             "The worktree is in AI Room Trash. In Settings, restore it to “%@” before retrying cleanup.")
        default: nil
        }
    }

    package static let whyNotRun: Set<CommandLogText> = [.pathsRefused, .pathsUnclear, .quotaUntil, .quotaUnknown, .quotaSampleEmpty]

    package static func isRecycleNotice(_ text: String) -> Bool {
        guard let line = read(text)?.line else { return false }
        switch line {
        case .recycleLongPath, .recycleBusy, .recycleDenied, .recycleName, .recycleUnavailable, .recycleUnconfirmed, .restoreWorktree, .moveWorktree: return true
        default: return false
        }
    }

    package var detailCount: Int { SentenceTemplate(words.zh).detailCount }

    package func text(_ details: String..., english: Bool) -> String { text(details, english: english) }

    package func text(_ details: [String], english: Bool) -> String {
        #if os(Windows)
        text(details, english: english, usingAppTrash: true)
        #else
        text(details, english: english, usingAppTrash: false)
        #endif
    }

    package func text(_ details: [String], english: Bool, usingAppTrash: Bool) -> String {
        let pair = usingAppTrash ? appTrash ?? words : words
        return SentenceTemplate(english ? pair.english : pair.zh).text(details)
    }

    /// The details when `saved` is this whole line in either language.
    package func details(in saved: String) -> (values: [String], english: Bool, usingAppTrash: Bool)? {
        func match(_ pair: Words, app: Bool) -> ([String], Bool, Bool)? {
            if let values = SentenceTemplate(pair.zh).details(in: saved) { return (values, false, app) }
            if let values = SentenceTemplate(pair.english).details(in: saved) { return (values, true, app) }
            return nil
        }
        return match(words, app: false) ?? appTrash.flatMap { match($0, app: true) }
    }

    /// The line `saved` was written from, its details, and the language it was saved in.
    package static func read(_ saved: String) -> (line: CommandLogText, details: [String], english: Bool, usingAppTrash: Bool)? {
        for line in allCases {
            if let found = line.details(in: saved) { return (line, found.values, found.english, found.usingAppTrash) }
        }
        return nil
    }
}
