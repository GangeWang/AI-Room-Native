import AIROOMCore
import AIROOMPresentation

/// Both desktop hosts describe the same choice. File names come only from
/// the saved report, never from a new scan of unrelated user files.
package struct MissingRoundPresentation: BilingualPresentation {
    package let language: InterfaceLanguage
    package init(language: InterfaceLanguage) { self.language = language }

    package func message(_ question: MissingRoundCopy) -> String {
        let paths = question.files
        let names = paths.prefix(5).map { name in
            name.count > 120 ? String(name.prefix(119)) + "…" : name
        }
        var lines = [
            pick("找不到這一輪的工作副本，無法確認以下修改是否已寫入專案。",
                 "The working copy for this round is missing. These edits could not be verified in the project folder."),
            question.folder,
            ""
        ] + names
        if paths.count > names.count {
            lines.append(pick("另有 \(paths.count - names.count) 個檔案", "\(paths.count - names.count) more files"))
        }
        lines.append("")
        lines.append(pick("重跑會在新副本重新執行本輪任務。若已確認成果都在，請選「沿用目前資料夾」，已完成的任務會保留。",
                          "Run this round again in a fresh copy. If you have verified the edits, choose “Use current folder” to keep completed tasks."))
        return lines.joined(separator: "\n")
    }
}
