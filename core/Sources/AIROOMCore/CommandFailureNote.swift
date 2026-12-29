/// Why a command room could not go on, as saved in its log and in a task's result.
package enum CommandFailureNote: String, NoteTemplate {
    // The room's worktree.
    case noCommits = "「%@」是 git repo，但還沒有任何 commit，無法開分支。請先提交一次。"
    case outsideWorktree = "「%@」不在這間指揮室的 WIP 區裡。"
    case nothingToCommit = "「%@」沒有可以提交的改動。"
    case uncommittedChanges = "WIP 區還有沒提交的改動：%@"
    /// The count, then the listed paths, each on its own line.
    case ignoredFiles = "Git 忽略了 %@ 筆本機項目，WIP 區會保留在原處。%@"
    case worktreeLinkChanged = "「%@」的 .git 指標被改過，已停止在這裡執行 git。"
    case headMoved = "房間分支被 AI Room 以外的操作移動了（應為 %@，實際是 %@），已停止提交。"
    case branchExists = "你的 repo 已經有「%@」這個分支，沒有覆蓋。"
    case notRepositoryRoot = "「%@」不是 repo 的最上層資料夾，指揮室要從 repo 的最上層開。"
    case invalidWithheldPath = "無法排除無效的敏感檔路徑「%@」，已停止建立初始提交。"
    case withheldPathStaged = "Git 暫存區內有應排除的敏感檔，已停止建立初始提交。"
    case temporaryCodexWorkspace = "Codex 工作者不能使用暫存資料夾內的指揮室路徑「%@」。"
    case gitDirectoryTooLong = "工作路徑「%@」太長，Windows 上的 Git 可能誤判檔案已刪除。已停止操作，請先備份，再改用較短的路徑重試。"
    case gitFailed = "git 失敗：%@"

    // Starting the room and handing its branch back.
    case notRepository = "「%@」不是 git repo。請先讓 AI Room 初始化它，再開指揮室。"
    case commanderUnsupported = "%@ 的執行程式不能當指揮官。指揮官目前只能是 Claude Code 或 Codex 成員。"
    case toolsMissing = "找不到指揮室的工具程式 airoom-command，請重新安裝 AI Room。"
    case nothingToDeliver = "這間指揮室的分支上還沒有任何 commit，沒有東西可以交回。"
    case notStarted = "這間指揮室還沒開始，沒有分支可以交回。"
    case planChanged = "交回內容已有變更，請重新查看後再確認。"
    case localCopyUnverified = "無法確認本機分支仍保留交回的 commit「%@」，已停止清理。請先確認本機分支包含這個 commit，再重試。"
    case busy = "這間指揮室正在準備交回，請稍候。"

    // Worded by AIROOMGit and AIROOMTransport, which cannot import this module.
    // SavedErrorTemplateTests compares each of them with the error that says it.
    case gitTimedOut = "git %@ 沒有在時限內結束，已中止。"
    case socketPathTooLong = "本機連線的路徑太長：%@"
    case socketUnavailable = "無法在 %@ 建立本機連線。"
}
