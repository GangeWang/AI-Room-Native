import AIROOMCore
import AIROOMPresentation
import Foundation

package struct BackupPresentation: BilingualPresentation {
    package let language: InterfaceLanguage
    package init(language: InterfaceLanguage) { self.language = language }

    /// Stays visible independently of the latest operation's success or error.
    /// Neither a receipt path nor any attachment name belongs in this notice.
    package func attachmentRepairNotice(_ pending: AttachmentRepairs?) -> String? {
        guard let pending else {
            return pick("無法確認附件修復狀態。請保留原資料，確認檔案和讀取權限後重新開啟。",
                        "Could not check attachment repairs. Keep the original data, check the files and read permissions, then reopen the app.")
        }
        let local = pending.local ? failure(FailureNote.unpublishedAttachment.text()) : nil
        guard pending.transferred else { return local }
        let transferred = pick("搬移資料前的附件修復尚未完成，部分圖片和附件暫時無法開啟。本機備份不含附件。請保留原資料，到「設定與連接」→「資料與備份」→「從匯出檔匯入」，重新匯入含所有受影響附件的完整密碼匯出檔。",
                    "An interrupted repair left some pictures and attachments temporarily unavailable. Local backups do not include attachments. Keep the original data. Use Settings & Connections → Data & Backup → Import to reimport a complete password-protected export with all affected attachments.")
        return [local, transferred].compactMap { $0 }.joined(separator: "\n")
    }

    package func saveFailure(_ error: any Error) -> String {
        let summary = LocalizedUI.text("無法儲存本機對話紀錄", language: language)
        return "\(summary): \(failure(error))"
    }

    package func text(_ report: BackupReport, adapting: (String) -> String = { $0 }) -> String {
        // Translate platform names before adding the owner's unmodified path.
        let original = summary(report)
        // Local rollback instructions already work on each platform. The
        // owner's directory may itself contain a phrase such as "this Mac".
        switch report {
        case .restoreFailed(is AttachmentRollbackError, _), .backupFailed(is AttachmentRollbackError),
             .exportFailed(is AttachmentRollbackError): return original
        default: break
        }
        let message = adapting(original)
        guard case let .restored(.repairedAttachments(folder, _), previous, _) = report else { return message }
        let detail = previous == .english ? "The original encrypted attachments are in" : "原本的加密附件已保留在"
        return message + "\n" + detail + "\n" + folder.path
    }

    private func summary(_ report: BackupReport) -> String {
        switch report {
        case .cancelled(let copy):
            return pick("已取消。接下來的修改只留在這次開啟的 App，不會寫入；原本的資料保留在備份 \(copy.lastPathComponent)。",
                        "Cancelled. Changes from now on stay in this session and are not saved; the original data is kept in the backup \(copy.lastPathComponent).")
        case let .restored(completion, previousLanguage, paused):
            // The completion precedes adoption. The optional pause notice follows it.
            let result = BackupPresentation(language: previousLanguage).completion(completion)
            guard paused else { return result }
            return result + pick("排程與成員閒聊已暫停，需要時到「排程與直播」重新打開。",
                                 " Schedules and member chat are paused; turn them back on in Schedules & Live when needed.")
        case .needsConfirmation(let copy):
            return failure(LocalBackupError.unverifiedSafetyBackup(copy))
        case let .restoreFailed(error, previousLanguage):
            let summary = previousLanguage == .english ? "Could not replace current data" : "無法替換目前資料"
            return summary + " · " + failure(error)
        case .backedUp(let file):
            return "\(pick("備份完成", "Backup saved")): \(file.path)"
        case .backupFailed(let error):
            return "\(pick("備份失敗", "Backup failed")): \(failure(error))"
        case .deleted:
            return pick("備份已刪除。", "Backup deleted.")
        case .deleteFailed(let error):
            return pick("刪除失敗: \(failure(error))", "Could not delete the backup: \(failure(error))")
        case .exportUnavailable:
            return pick("目前無法儲存，未匯出檔案。", "Saving is unavailable. No file was exported.")
        case .exported(let file):
            return "\(pick("匯出完成", "Export saved")): \(file.path)"
        case .exportFailed(let error):
            return "\(pick("匯出失敗", "Export failed")): \(failure(error))"
        }
    }

    private func completion(_ kind: StateRestorer.Completion) -> String {
        switch kind {
        case .backup:
            pick("恢復完成，請重新核對各 CLI 登入狀態。", "Restore complete. Check the CLI sign-ins on this Mac.")
        case .portable:
            pick("匯入完成，原本的資料已先備份。請在這台 Mac 重新登入各 CLI。",
                 "Import complete; the previous data was backed up first. Sign in to each CLI on this Mac.")
        case .repairedAttachments(_, let confirmed):
            completion(confirmed ? .confirmed : .portable)
        case .confirmed:
            pick("資料替換完成，原始副本仍保存在備份清單。", "Data replaced. The raw copy is still in the backup list.")
        }
    }
}
