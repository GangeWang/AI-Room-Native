/// Why a run failed, as saved after "結果待核對" and similar lines. Only sentences the app words
/// itself are listed; a program's or a server's own message is a detail and stays verbatim.
/// Order matters: a longer template comes before a shorter one that would also fit.
package enum FailureNote: String, NoteTemplate {
    // Any program.
    case stopped = "已停止"
    case noAnswer = "沒有回覆"
    case claudeMissing = "找不到 Claude Code。請先在 Claude Desktop 開啟 Code 分頁安裝內附執行端，或在設定指定 claude 的完整執行檔路徑。"
    case deepSeekMissing = "找不到 DeepSeek Harness。請安裝 DeepSeek Harness.app，或在設定指定 dsh 的完整路徑。"
    case programMissing = "找不到可執行的 %@。可使用 ChatGPT.app / Codex.app 內附的 codex-cli，或在設定指定完整執行檔路徑。"
    case programUnknown = "此版本不支援存檔中的程式，已暫停這位成員。請更新 AI Room 或到人物卡選擇其他程式，再啟用成員。"
    case programUnsupported = "此版本不支援「%@」，已暫停這位成員。請更新 AI Room 或到人物卡選擇其他程式，再啟用成員。"
    case bodyUnsupported = "%@ 不能操控直播的身體。目前只有 Claude Code 和 Codex 可以。"
    case workFolderMissing = "工作資料夾不存在：%@"
    case projectPromptTooLong = "本次專案要求無法完整放進 30,000 字，已停止送出，請縮短內容或拆分任務。"
    case planRevisionTooLong = "已省略背景，修改要求和待辦仍無法完整放進 30,000 字。未送出，舊方案與修改要求已保留。請精簡要求，或先按原方案完成一輪再調整。"
    case invalidPrompt = "請輸入內容（最多 30,000 字）。"
    case unreadableReply = "%@ 未輸出可辨識的回覆，沒有自動重送請求。"
    case conversationLost = "先前的 CLI 對話已無法延續"
    #if os(Windows)
    case antigravityUnconfirmed = "Antigravity 已回覆，但無法確認是否接續原對話。AI Room 沒有自動重送，請先核對結果。"
    #endif
    case lineTooLong = "CLI 輸出單行過長，已停止執行"
    case programExited = "%@ 執行失敗（exit %@）：%@"
    case programFailedBecause = "%@ 執行失敗：%@"
    case programFailed = "%@ 執行失敗"
    case turnIncomplete = "%@ 沒有完成這一輪（%@）"

    // Gemini and Codex.
    case geminiSilent = "Gemini 沒有回傳文字。AI Room 無法在執行中核准操作。若需要讀檔，請附上檔案或選擇所在的工作資料夾。空回覆不會觸發自動重送。"
    case codexQuota = "Codex 額度已用完：%@"
    case codexIdle = "Codex App Server 已經 %@ 分鐘沒有任何動靜；這一輪沒有確認完成，不會自動重送"
    case codexTooLong = "Codex App Server 這一輪已經跑了 %@ 分鐘仍未結束；這一輪沒有確認完成，不會自動重送"
    case codexNoSession = "Codex 未回傳工作階段"

    // ZCode.
    case zcodeSignInUnsupported = "ZCode 的登入改用新的加密格式（ZCode 4 起金鑰放在鑰匙圈），AIROOM 目前讀不了，ZCode 成員暫時不能用。"
    case zcodeSignedOut = "ZCode 尚未登入：請先在 ZCode 桌面版登入 Z.AI。"
    case zcodeNoReply = "ZCode 沒有在 %@ 秒內回應 %@"
    case zcodeEndedDuring = "ZCode 結束了，沒有回應 %@"
    case zcodeEnded = "ZCode 已結束"
    case zcodeError = "ZCode 回報錯誤"
    case zcodeModelFailed = "ZCode 這一輪的模型請求失敗（prompt_failed）"
    case zcodeNoSession = "ZCode 沒有回傳工作階段 ID"
    case zcodeEndedBeforeReply = "ZCode 在回覆前就結束了"
    case zcodeTimedOut = "ZCode 超過一小時沒有完成"
    case zcodeReplyTooLarge = "ZCode 回傳的單筆訊息過大，請改用新話題或分批附檔。"
    case zcodeUnverifiable = "無法辨識 ZCode 續談的訊息，請確認原對話後再試。"
    case zcodeAttachmentUnreadable = "ZCode 無法讀取附件，請重新附上：%@"
    case zcodeAttachmentIncomplete = "ZCode 附件內容不完整，請重新附上：%@"
    case zcodeAttachmentFailed = "ZCode 無法讀取附件：%@。本輪未自動重送。"
    case zcodeAttachmentUnconfirmed = "無法確認 ZCode 收到附件：%@。本輪未自動重送。"

    // Attachments and PDF pages.
    case transferredAttachments = "這份資料搬移前有附件匯入尚未完成。請保留原資料，使用包含所有受影響附件的完整密碼匯出檔重新匯入。"
    case attachmentFolderRedirected = "附件資料夾是連結或不是一般資料夾。請先保留原檔，再將附件搬回資料目錄下的 attachments 資料夾。"
    case fileUnsupported = "不支援的檔案類型：%@（可附圖片、PDF 或文字檔）"
    case fileNotText = "不支援的檔案類型：%@（這位成員只收文字檔）"
    case fileTooLarge = "檔案太大：%@"
    case imageUnreadable = "無法讀取圖片：%@。檔案可能不完整或已損壞，請重新附上。"
    case imageTooManyPixels = "圖片尺寸太大：%@（最多 %@ 萬像素）。請縮小後重新附上。"
    case tooManyFiles = "每則訊息最多 %@ 個附件。"
    case filesNotAccepted = "這位成員的程式目前只收文字，無法讀取圖片或 PDF：%@。請改附文字檔，或交給 Claude、Codex、Gemini 或 GLM。"
    case pdfUnreadable = "PDF 無法開啟或繪製頁面，請檢查檔案後再試。"
    case pdfLocked = "PDF 已上鎖，請先解鎖再附上。"
    case pdfTooManyPages = "Codex 每輪最多處理 %@ 頁 PDF，請分批附上。"
    case pdfTooLarge = "PDF 或轉換後的頁面過大，請分割或壓縮後再試。"

    // Generated images.
    case imageQuota = "Codex 的圖片生成額度已用完，請等額度恢復後再試。"
    case imageFailedBecause = "Codex 沒有完成圖片生成：%@"
    case imageFailed = "Codex 沒有完成圖片生成。"
    case imageEmpty = "Codex 沒有回傳圖片內容。"
    case imageTooLarge = "生成的圖片超過 20 MB，沒有保存。"
    case imageMalformed = "生成圖片的內容格式不完整，沒有保存。"
    case imageTypeUnsupported = "回傳的不是 PNG、JPG 或 WebP 圖片，沒有保存。"
    case imageOutsideStore = "Codex 回報的圖片不在它自己的資料夾裡，沒有讀取。"

    // Work copies and private files.
    case copyUnsafeFile = "不允許符號連結、特殊檔案或不安全路徑：%@"
    case copyInsideProject = "專案與工作副本存放位置不能互相包含"
    case copyExists = "已有同一工作區，拒絕覆寫"
    case copyTooLarge = "專案超出安全複製限制：%@"
    case copyPathTooLong = "Windows 工作副本路徑超出上限 %@ 個字元，請縮短路徑後再試。檔案：%@"
    case copyMissing = "找不到工作區：%@"
    case originalChanged = "原資料夾已有異動，未寫入：%@"
    case copyUnreported = "這一輪的副本有報告沒列出的改動，沒有寫入。請駁回，讓成員重新整理：%@"
    case recoveryPending = "工作區有未完成的復原紀錄：%@"
    case undoNeedsSelection = "請先選擇要撤銷的檔案。"
    case wrongPhase = "目前狀態不允許此操作"
    case previewMissing = "（這一側沒有這個檔案：新增或已刪除）"
    case previewHidden = "（二進位或內容過長，不顯示）"
    case secretInPrompt = "偵測到疑似 API Key、Token 或私鑰。請先移除機密資訊再送出。 / Possible credential detected in prompt."
    case privatePath = "禁止存取機密檔案：%@ / Sensitive path blocked"
    case programUntrusted = "執行檔來源無法驗證，拒絕執行：%@"

    // Project plans and tasks.
    case planUnreadable = "負責人的方案不是可讀的 JSON 格式，請要求重寫。"
    case planEmpty = "方案沒有任何輪次或任務。"
    case planUnknownMember = "方案把任務交給了不在場的成員：%@"
    case planUnknownRound = "任務指向不存在的輪次：%@"
    case planTooLarge = "方案過大（最多 20 輪、60 項任務），請要求精簡。"
    case taskConflict = "和同一輪另一項任務改到同一個檔案（%@），沒有合併。按「繼續」會在最新的副本上重做這項任務。"
}
