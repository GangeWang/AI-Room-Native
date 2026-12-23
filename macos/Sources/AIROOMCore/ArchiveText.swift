/// Words already written into transcripts and project history. Keep existing
/// archives and model input stable even when a host changes its interface.
package enum ArchiveText: String, Sendable {
    case owner = "你"
    case deskRunning = "執行中……若中斷，請自行確認是否已完成。"
    case deskFailed = "執行失敗／結果尚待確認"
    case taskRunning = "正在副本中執行，尚未觸碰原資料夾。"
    case taskInterrupted = "任務中斷／失敗，結果未確認"
    case inspectCopy = "請檢查工作副本，不要直接套用。"
    case reviewRunning = "審查中……"
    case reviewFailed = "審查失敗／結果不明"
    case scheduleExpired = "已超過排程寬限時間，這次跳過，不會補發。"
    case scheduleBusy = "房間忙碌，寬限時間內未能送出，這次跳過。"
    case scheduleRefused = "房間未在寬限時間內接收訊息，這次跳過。"
    case scheduleLiveRefused = "直播房間未在寬限時間內接收訊息，這次跳過。"

    package func text(in language: InterfaceLanguage) -> String {
        switch language {
        case .zhTW: return rawValue
        case .english: return english
        }
    }

    private var english: String {
        switch self {
        case .owner: "You"
        case .deskRunning: "Running… If interrupted, verify the result manually."
        case .deskFailed: "Failed / Outcome Unknown"
        case .taskRunning: "Running in the working copy. Original files are unchanged."
        case .taskInterrupted: "Task interrupted / failed; result unconfirmed"
        case .inspectCopy: "Inspect the working copy before applying changes."
        case .reviewRunning: "Reviewing…"
        case .reviewFailed: "Review failed / outcome unknown"
        case .scheduleExpired: "The grace period expired. This run was skipped."
        case .scheduleBusy: "The room was busy. The delivery window expired."
        case .scheduleRefused: "The room did not accept the message before the deadline."
        case .scheduleLiveRefused: "The live room did not accept the message before the deadline."
        }
    }

    /// These words were saved in the interface language of that moment. Recognize either one.
    package func matches(_ saved: String) -> Bool { saved == rawValue || saved == english }

    /// The error saved after these words, or nil when `saved` does not start with them.
    package func detail(in saved: String) -> String? {
        for start in [rawValue + ": ", english + ": "] where saved.hasPrefix(start) { return String(saved.dropFirst(start.count)) }
        return nil
    }
}

public extension InterfaceLanguage {
    /// Returns the historic wording for a known archive key. An unknown key
    /// belongs to the caller. Existing transcripts are never rewritten.
    func archiveText(for key: String) -> String? {
        ArchiveText(rawValue: key)?.text(in: self)
    }
}
