import AIROOMCore
import AIROOMPresentation

/// Both desktop clients see the same ordered rows. The host retains the
/// actual files; identifiers returned by a client refer only to these rows.
package struct RoundLimitPresentation: BilingualPresentation {
    package let language: InterfaceLanguage
    package init(language: InterfaceLanguage) { self.language = language }

    package struct Panel: Encodable {
        package let title, message, backup: String
        package let choices: [String]
        package let uncertain: Bool
        package let primary: String
        package let secondary: String?
        package let cancel: String
    }

    package func panel(_ review: RoundLimitReview) -> Panel {
        let uncertain = review.uncertain
        let title = uncertain ? pick("中斷的變更要保留嗎？", "Keep the interrupted changes?")
                              : pick("縮減本輪副本", "Reduce this round’s working copy")
        let size = pick("目前 \(review.fileCount) 個檔案、\(review.bytes) 位元組。上限 \(review.fileLimit) 個、\(review.byteLimit) 位元組。",
                        "Current copy: \(review.fileCount) files, \(review.bytes) bytes. Limits: \(review.fileLimit) files, \(review.byteLimit) bytes.")
        let detail = uncertain
            ? pick("合入會超限，無法確認下列變更屬於誰。已另存備份。保留會沿用目前內容，退回會將下列檔案還原到任務開始前。兩種選擇都保留任務，等待補充要求。",
                   "The merge exceeds a limit. Ownership of these changes is uncertain. A backup is ready. Keep leaves the files as they are. Undo restores their state before the task. The task is kept for revised instructions.")
            : pick("勾選要另存的變更。備份完成後，新增檔將移出本輪，變大的檔案將還原到本輪開始時的內容。未選項目不動。",
                   "Select changes to set aside. After backup, selected additions leave the copy and enlarged files revert to their state at the start of the round. Other files stay unchanged.")
        let location = pick("驗收前不會修改原專案。備份位置與檔名對照表（files.json）", "The original stays unchanged until acceptance. Backup and file index (files.json)")
        let rows = review.items.map { item -> String in
            let missing = pick("無", "absent")
            let old = item.current.map { "\($0) B" } ?? missing
            let new = item.replacement.map { "\($0) B" } ?? missing
            return "\(String(reflecting: item.path))   \(old) → \(new)"
        }
        return Panel(title: title, message: [size, detail, location].joined(separator: "\n"), backup: review.backup.path,
                     choices: rows, uncertain: uncertain, primary: uncertain ? pick("保留目前內容", "Keep current files") : pick("另存並縮減", "Back up and reduce"),
                     secondary: uncertain ? pick("退回列出的變更", "Undo listed changes") : nil, cancel: pick("取消", "Cancel"))
    }
}
