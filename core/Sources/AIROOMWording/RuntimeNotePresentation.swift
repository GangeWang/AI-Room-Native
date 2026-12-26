import AIROOMCore

/// The Chinese of sentences the app saves in English. A program's own output stays as it is.
package enum RuntimeNotePresentation {
    package static func chinese(_ note: RuntimeNote, _ d: [String]) -> String? {
        switch note {
        case .appRestarted: return "因 App 重新啟動而中斷"
        case .executionInterrupted: return "執行中斷"
        case .replyInterrupted: return reason(d[0]).map { "\($0)，先前的結果沒有確認。" }
        case .projectInterrupted: return reason(d[0]).map { "\($0)，結果不明。請先檢查工作副本再重試。" }

        case .codexNoThread: return "Codex App Server 沒有回傳對話 ID"
        case .codexSandboxMissing: return "Codex 沒有使用 AI Room 要求的沙箱，所以沒有送出。請先在 Codex 裡開啟 Windows 沙箱，再試一次。"
        case .codexReplyTooLarge: return "Codex 的輸出超過 1 MB"
        case .codexTurnEnded: return "Codex 這一輪已結束：\(d[0])"
        case .codexPollingFailed: return "無法等待 Codex App Server 的輸出"
        case .codexReadFailed: return "無法讀取 Codex App Server 的輸出"
        case .codexEventTooLarge: return "Codex App Server 的單筆事件超過 \(d[0]) MB"
        case .codexUnconfirmed: return "Codex App Server 已結束，這一輪沒有確認完成。\(d[0])"
        case .codexServerError: return "Codex App Server：\(d[0] == "error" ? "發生錯誤" : d[0])"
        case .programExited: return "CLI 在回應前就結束了"
        case .programTimedOut: return "CLI 逾時"
        case .bodySocketPathTooLong: return "身體程式的連線路徑太長"
        case .bodySocketUnavailable: return "無法建立身體程式的連線"
        #if os(Windows)
        case .bodyMuteUnsupported: return "無法確認這個 airoom-body 能關閉語音。請改用此版本 AI Room 隨附的身體工具。"
        #endif

        case .keychainFailed: return "鑰匙圈錯誤：\(d[0])。沒有以明文寫入資料。"
        case .stateUnreadable: return "加密的存檔無法解讀或驗證。"
        case .encryptionUnavailable: return "無法使用裝置加密。沒有以明文寫入資料。"

        case .intelOnly: return "不支援只有 Intel 版的執行檔，請安裝 Apple Silicon（arm64）版本：\(d[0])"
        case .architectureUnverified: return "無法確認執行檔的架構：\(d[0])"
        case .inputTimedOut: return "代理程式沒有在時限內收下訊息。"
        case .inputClosed: return "無法寫入代理程式：\(d[0])"
        }
    }

    /// Only the two reasons the app writes. Another one belongs to whoever wrote it.
    private static func reason(_ saved: String) -> String? {
        [RuntimeNote.appRestarted, .executionInterrupted].first { $0.rawValue == saved }.flatMap { chinese($0, []) }
    }
}
