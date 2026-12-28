/// Pieces of the records a project posts in its meeting room: the plan, the start of a round,
/// reports, rulings and the owner's decisions. Members read these records as context.
package enum ProjectCard: String, NoteTemplate {
    case plan = "【方案 · 第 %@ 版】"
    case scope = "範圍：%@"
    case deliverables = "交付：%@"
    case acceptance = "驗收標準：%@"
    case size = "%@ 輪，%@ 項任務"

    case started = "【開工 · %@】確認方案第 %@ 版，%@。"
    case startNote = "\n附言：%@"
    case roundReport = "【%@ · 輪次匯報】\n\n%@"
    case accepted = "【驗收 · %@】通過，已寫回專案資料夾。"
    case acceptedKeepingFiles = "【驗收 · %@】通過。\n%@"
    case rejected = "【驗收 · %@】駁回：%@"

    case ruling = "【裁定 · %@】%@"
    case judge = "（負責人 %@ 裁定）"
    case forAuthor = "- 支持作者：%@"
    case forReview = "- 維持複核：%@"
    case rulingReason = "  理由：%@"

    case completed = "【整段工作總結】\n\n%@"
}
