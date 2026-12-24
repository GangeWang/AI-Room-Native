/// What the app itself says in rooms, live shows and schedule history. Always saved in Chinese:
/// existing archives hold these exact sentences, so changing one needs a migration.
package enum SystemNote: String, NoteTemplate {
    // Why a discussion waits (LoungeState.reason).
    case chatPaused = "這段聊天已經聊了一陣子，先停下來等你。說句話或按「繼續聊」就會接著聊。"
    case memberUnfinished = "%@ 這次沒有完成回覆，已暫停，沒有自動重送。檢查連線或額度後可按「繼續」。"
    case discussionStopped = "你已停止討論。"
    case nothingToAdd = "這一輪大家都沒有要補充的，等你說話。"
    case handRaised = "有人舉手了，請點名誰補充。"
    case meetingEnded = "會議紀要已整理，會議結束。"

    // Centered lines in a transcript.
    case everyonePassed = "大家都沒有要補充的，這段聊天自然停下了。"
    case everyoneAgreed = "大家都同意先聊到這裡，本次討論已自然結束。"
    case discussionEnded = "本次討論已自然結束。"
    case summaryCarried = "已帶入上一個話題的摘要，成員不用從頭了解。"
    case contextCompressed = "已壓縮上下文：之後成員會從摘要繼續，原本的訊息都保留。"
    case showStarted = "直播模式開始：%@。逐輪人工可停止；關閉程式後不會自動續播。"
    case showEnded = "直播結束：已完成 %@ 輪。需要時可再次手動開始。"

    // Placeholders while a member works.
    case thinking = "正在想……"
    case preparingMinutes = "正在整理會議紀要……"
    case preparingToSpeak = "準備發言……"
    case drawing = "正在畫圖……"

    // Replies that stopped or failed. The last detail is the error as it was reported.
    case replyStopped = "已停止，這則回覆沒有轉交。"
    case replyDiscarded = "已停止；這則回覆沒有轉交。"
    case showStopped = "直播停止；本輪結果未轉交。"
    case replyUnconfirmed = "結果待核對: %@"
    case showReplyUnconfirmed = "直播回覆未確認：%@"
    case imageUnfinished = "圖片沒有完成，沒有自動重送：%@"
    case projectReplyFailed = "未完成：%@"

    // Lines the app writes in a member's or the owner's name.
    case imageDone = "畫好了。"
    case changesUndone = "— 已撤銷這一輪的檔案變更 —"
    case compareVersions = "請大家審議：對照各版本和問題清單，說明你認為哪一份最好、為什麼，以及採用前還要修正什麼。"
    case weighFindings = "請大家審議問題清單：哪些問題最重要、哪些可以接受，以及建議的處理順序。"

    // Schedule history.
    case schedulesPaused = "排程已全部暫停，這次跳過。"
    case scheduleRoomMissing = "找不到原本的聊天室，沒有送出。"
    case scheduleSent = "已送到「%@」。"
    case scheduleReminded = "已提醒。"

    // The lead's note on a disputed review.
    case leadOutOfQuota = "負責人 %@ 的額度用完了，沒有裁定。"
    case leadUnfinished = "負責人 %@ 沒有完成裁定：%@"
    case leadUnreadable = "負責人 %@ 的裁定讀不出來，請你裁定。"
    case leadForAuthor = "%@（負責人）傾向支持作者：%@"
    case leadForReview = "%@（負責人）傾向維持複核：%@"
    case leadUnsure = "%@（負責人）無法確定：%@"
}
