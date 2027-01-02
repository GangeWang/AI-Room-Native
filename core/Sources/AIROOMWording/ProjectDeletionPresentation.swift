import AIROOMCore
import Foundation

/// A deletion only removes the project's record and working copies. Report
/// file lengths, which can differ from allocated or reclaimable disk space.
package struct ProjectDeletionPresentation: BilingualPresentation {
    package let language: InterfaceLanguage
    package init(language: InterfaceLanguage) { self.language = language }

    package func notice(_ result: ProjectRetainedBackups) -> String {
        guard !result.backups.isEmpty else {
            return result.hasUnknown
                ? pick("無法完整核對此專案的復原備份與檔案大小。如有備份，刪除後仍保留在 round-recovery。",
                       "Could not verify this project’s recovery backups or their size. Any backups will remain in round-recovery after deletion.")
                : ""
        }

        var lines = [pick("刪除後仍會保留下列復原備份。", "These recovery backups will remain after deletion.")]
        if result.hasUnknown {
            lines.append(pick("部分項目無法核對，清單可能不完整。", "Some entries could not be verified. The list may be incomplete."))
        }
        if !result.hasUnknown, let total = totalBytes(result.backups) {
            lines.append(pick("檔案合計 \(size(total))。", "Total file size is \(size(total))."))
        } else {
            lines.append(pick("無法確認檔案總大小。", "Total file size is unknown."))
        }
        for item in result.backups {
            var details = item.bytes.map(size) ?? pick("檔案大小不明", "File size unknown")
            if !item.complete {
                details += pick(" · 無法確認備份是否完成", " · Backup may be incomplete")
            }
            #if os(Windows)
            let path = item.location.path.replacingOccurrences(of: "/", with: "\\")
            #else
            let path = item.location.path
            #endif
            lines.append("\n\(path)\n\(details)")
        }
        return lines.joined(separator: "\n")
    }

    private func size(_ bytes: Int64) -> String {
        pick("\(bytes) 位元組", bytes == 1 ? "1 byte" : "\(bytes) bytes")
    }

    private func totalBytes(_ backups: [ProjectRetainedBackups.Backup]) -> Int64? {
        var total: Int64 = 0
        for backup in backups {
            guard let bytes = backup.bytes else { return nil }
            let added = total.addingReportingOverflow(bytes)
            guard !added.overflow else { return nil }
            total = added.partialValue
        }
        return total
    }
}
