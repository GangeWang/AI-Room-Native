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
        // Omit both fields on the original keep/undo and reduction prompts.
        package var conflicted, canUseRound: Bool?
    }

    package func panel(_ review: RoundLimitReview) -> Panel {
        let size = pick("目前 \(review.fileCount) 個檔案、\(review.bytes) 位元組。上限 \(review.fileLimit) 個、\(review.byteLimit) 位元組。",
                        "Current copy: \(review.fileCount) files, \(review.bytes) bytes. Limits: \(review.fileLimit) files, \(review.byteLimit) bytes.")
        let location = pick("驗收前不會修改原專案。備份位置與檔名對照表（files.json）", "The original stays unchanged until acceptance. Backup and file index (files.json)")
        let cancel = pick("取消", "Cancel")
        if review.conflicted {
            let scope = pick("合入會超限，三個版本都已備份。選擇只套用到標示「衝突」的整組檔案。",
                             "The merge would exceed a limit. All versions are backed up. Choose once for all files marked “Conflict”.")
            let capacity = review.canUseRound
                ? pick("選本輪版本，衝突的提案會另存備份。", "Using this round’s version sets the conflicting proposal aside in the backup.")
                : pick("本輪版本會讓任務副本超限，已另存備份。仍可用提案續做。",
                       "This round’s version would exceed the task limit. It stays in the backup. You can still use the proposal.")
            let round = review.fileProtection
                ? pick("檔案標記或權限不相容，無法將本輪版本複製到任務。",
                       "File metadata or permissions prevent copying the round version into this task.")
                : capacity
            let proposal = review.canUseProposal ? pick("選提案版本，草稿要等成員再合入才會變更本輪。",
                                "The proposal stays a draft. This round won’t change until a member merges it.")
                : pick("請先核對備份及檔案保護，取消後可重試。", "Check the backup and file protections, then cancel and retry.")
            let next = pick("相同的變更與未合入的草稿都會保留。可能還要縮減副本或補充指示。",
                            "Matching changes and unmerged drafts stay. You may need to reduce the copy or add instructions.")
            return Panel(title: pick("要用哪個版本續做？", "Which version should the task use?"),
                         message: [size, scope, round, proposal, next, location].joined(separator: "\n"),
                         backup: review.backup.path, choices: review.items.map(conflictRow), uncertain: true,
                         primary: pick("以本輪版本續做", "Use round version"), secondary: review.canUseProposal ? pick("以提案版本續做", "Use proposal") : nil,
                         cancel: cancel, conflicted: true, canUseRound: review.canUseRound)
        }
        let uncertain = review.uncertain
        let title = uncertain ? pick("中斷的變更要保留嗎？", "Keep the interrupted changes?")
                              : pick("縮減本輪副本", "Reduce this round’s working copy")
        let detail = uncertain
            ? pick("合入會超限，無法確認下列變更屬於誰。已另存備份。保留會沿用目前內容，退回會將下列檔案還原到任務開始前。兩種選擇都保留任務，等待補充要求。",
                   "The merge exceeds a limit. Ownership of these changes is uncertain. A backup is ready. Keep leaves the files as they are. Undo restores their state before the task. The task is kept for revised instructions.")
            : pick("勾選要另存的變更。備份完成後，新增檔將移出本輪，變大的檔案將還原到本輪開始時的內容。未選項目不動。",
                   "Select changes to set aside. After backup, selected additions leave the copy and enlarged files revert to their state at the start of the round. Other files stay unchanged.")
        let rows = review.items.map { item -> String in
            "\(String(reflecting: item.path))   \(length(item.current)) → \(length(item.replacement))"
        }
        return Panel(title: title, message: [size, detail, location].joined(separator: "\n"), backup: review.backup.path,
                     choices: rows, uncertain: uncertain, primary: uncertain ? pick("保留目前內容", "Keep current files") : pick("另存並縮減", "Back up and reduce"),
                     secondary: uncertain ? pick("退回列出的變更", "Undo listed changes") : nil, cancel: cancel)
    }

    private func length(_ bytes: Int64?) -> String {
        bytes.map { "\($0) B" } ?? pick("無", "absent")
    }

    private func conflictRow(_ item: RoundLimitReview.Item) -> String {
        let mark = item.conflict ? pick("衝突", "Conflict") : pick("本輪與提案相同", "Round matches proposal")
        let proposal = length(item.conflict ? item.proposed : item.current)
        let values = pick("本輪 \(length(item.current))   任務起點 \(length(item.replacement))   提案 \(proposal)",
                          "Round \(length(item.current))   Task start \(length(item.replacement))   Proposal \(proposal)")
        return "[\(mark)] \(String(reflecting: item.path))   \(values)"
    }
}
