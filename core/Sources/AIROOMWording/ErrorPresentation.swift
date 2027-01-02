import AIROOMCore
import Foundation

/// An error that reaches the screen directly. One that was saved, or passed on as text, is
/// recognized by its sentence instead (FailurePresentation).
package struct ErrorPresentation: BilingualPresentation {
    package let language: InterfaceLanguage
    package init(language: InterfaceLanguage) { self.language = language }

    package func text(_ error: any Error) -> String {
        switch error {
        #if os(Windows)
        case let error as RecycleFailure: error.message(english: language == .english)
        case let error as WindowsUndoRefusal: originalKept(error)
        #endif
        case ArchiveWriteError.busy:
            pick("資料仍在寫入或使用中。請先保留目前的修改，等寫入完成後再試。",
                 "The data is being saved or used elsewhere. Keep your edits and try again when saving finishes.")
        case ArchiveWriteError.timedOut:
            pick("等待附件資料夾的時間過長。請保持 AI Room 開啟，等其他程式完成讀寫後再試。",
                 "Timed out waiting for the attachment folder. Keep AI Room open and try again once other apps finish using it.")
        case ArchiveWriteError.interrupted:
            pick("寫入時有其他操作正在使用資料，無法確認寫入成功。請保留目前的修改，確認檔案後再試。",
                 "Another operation was using the data during the write. Keep your edits and check the files before trying again.")
        case let error as AttachmentRollbackError: attachmentRollback(error)
        case let error as LocalBackupError: backup(error)
        case let error as PortableExportError: export(error)
        case let error as RosterError: roster(error)
        case let error as MemoryLimitError: memory(error)
        case let error as MemoryImportError: memory(error)
        case let error as DesktopAppHandoff.LinkError: link(error)
        case let error as WorkflowError: workflow(error)
        default: failure(error.localizedDescription)
        }
    }

    /// Only the direct error has verified blocking files. A general repair
    /// notice or an unreadable receipt must never advise moving a file.
    private func attachmentRollback(_ error: AttachmentRollbackError) -> String {
        guard !error.blockedPaths.isEmpty else { return failure(error.localizedDescription) }
        let steps = pick(
            """
            下列位置有 AI Room 無法辨識的檔案，已原樣保留。附件撤回完成前，無法從本機備份還原。
            1. 結束 AI Room 和使用這些檔案的程式。先備份包含 attachments 的整個資料夾，確認寫入權限和可用空間。
            2. 在同一磁碟的 AI Room 資料夾外建立空資料夾，只將下列檔案移到那裡保留。不要刪除或覆寫，其他檔案請留在原處。
            3. 重新開啟 AI Room。程式會嘗試放回原本的加密附件，成功後可再從本機備份還原。本機備份不含附件。若附件仍損壞，請重新匯入包含這些附件的完整密碼匯出檔。
            若檔案已變動或無法確認，請保留現場並尋求協助。
            """,
            """
            AI Room left the unrecognized files listed below untouched. Restoring a local backup is blocked until attachment rollback finishes.
            1. Quit AI Room and close other apps using these files. Back up the entire data folder. Check write permissions and free space.
            2. Create an empty folder on the same drive outside the AI Room data folder. Move only the listed files there for safekeeping. Do not delete, overwrite or move any other files.
            3. Reopen AI Room. It will try to put back the original encrypted attachments. Once that succeeds, you can restore a local backup. Local backups do not include attachments. If attachments are still damaged, reimport a complete password-protected export containing them.
            If the files have changed or you are unsure, leave everything in place and seek assistance.
            """)
        return steps + "\n\n" + error.blockedPaths.joined(separator: "\n")
    }

    #if os(Windows)
    package func deletionReason(_ error: WindowsUndoRefusal) -> String {
        switch error.reason {
        case .streams: pick("撤銷時無法還原檔案的附加資料流。", "Undo cannot restore this file’s additional data streams.")
        case .customAccess: pick("撤銷時無法還原檔案的自訂權限。", "Undo cannot restore this file’s custom permissions.")
        case .links: pick("這個檔案有多個硬連結，撤銷時無法還原它們的關聯。", "Undo cannot restore the relationship between hard links.")
        case .attributes: pick("撤銷時無法還原檔案的特殊屬性。", "Undo cannot restore this file’s special attributes.")
        case .inspection: pick("無法完整檢查檔案屬性與權限。", "File attributes and permissions could not be verified.")
        }
    }

    private func originalKept(_ error: WindowsUndoRefusal) -> String {
        let reason = deletionReason(error)
        return reason + pick("已保留原檔「\(error.path)」。請先備份完整檔案，再決定是否自行刪除。",
                             " The original remains at \(error.path). Make a complete backup before deciding whether to delete it yourself.")
    }
    #endif

    private func backup(_ error: LocalBackupError) -> String {
        #if os(Windows)
        // Format this typed error here. A caller may be preserving a literal
        // path in the rest of the report, including words such as "this Mac".
        if case .externalBackupTooLarge(let limit) = error {
            return pick("外部備份超過 \(limit) MiB。若為這台電腦建立的備份，請從本機備份清單開啟。",
                        "This external backup is over \(limit) MiB. If it was made on this computer, open it from the local backup list.")
        }
        #endif
        guard language == .english else {
            return switch error {
            case .couldNotPreserveCurrentState(let reason): LocalBackupError.couldNotPreserveCurrentState(failure(reason)).localizedDescription
            case .unreadableCurrentState(let reason): LocalBackupError.unreadableCurrentState(failure(reason)).localizedDescription
            default: error.localizedDescription
            }
        }
        return switch error {
        case .externalBackupTooLarge(let limit): "This external backup is over \(limit) MiB. If it was made on this Mac, open it from the local backup list."
        case .invalidBackupFile(let name): "Could not read the backup file: \(name)"
        case .redirectedBackupFolder: "The backups folder is a link or a special item. Keep the originals and put the backups in a regular folder named “backups” inside the data folder."
        case .couldNotPreserveCurrentState(let reason): "Could not make a safety backup before restoring. The current data was kept: \(failure(reason))"
        case .unreadableCurrentState(let reason): "Could not read the current save, so no backup was made: \(failure(reason))"
        case .unverifiedSafetyBackup(let file): "Could not read the current save. An unverified copy was kept at \(file.path)"
        }
    }

    private func export(_ error: PortableExportError) -> String {
        switch error {
        case .wrongPasswordOrDamaged: pick("密碼不對，或檔案已損壞、被改過。目前的資料沒有任何改變。", "Wrong password, or the file is damaged or was altered. Nothing was changed.")
        case .notAnExport: pick("這不是 AIROOM 的匯出檔。", "This file is not an AIROOM export.")
        case .unsupportedVersion: pick("這個匯出檔來自較新的 AIROOM，請先更新。", "This export comes from a newer AIROOM. Update first.")
        case .tooLarge: pick("匯出檔太大，無法開啟。", "The export is too large to open.")
        case .passwordTooShort(let n): pick("密碼至少要 \(n) 個字。", "The password needs at least \(n) characters.")
        case .cryptoUnavailable: pick("這台電腦無法使用密碼加密。", "Password encryption isn't available here.")
        }
    }

    private func roster(_ error: RosterError) -> String {
        guard language == .english else { return error.localizedDescription }
        return switch error {
        case .builtIn: "The two built-in members can't be removed. Hide the card or turn off Enable member instead."
        case .unknown: "Couldn't find this member."
        case .inProject(let title): "This member is still in the project “\(title)”. Finish it or give the work to someone else first."
        }
    }

    private func memory(_ error: MemoryLimitError) -> String {
        guard language == .english else { return error.localizedDescription }
        return switch error {
        case .tooMany: "Up to \(MemberLife.entriesMax) long-term memories."
        case .entryTooLong: "Each long-term memory can have up to \(MemberLife.entryLimit) characters."
        case .activeTooLong: "The enabled long-term memories are over \(MemberLife.activeLimit) characters in total. Shorten or turn off some of them."
        }
    }

    private func memory(_ error: MemoryImportError) -> String {
        guard language == .english else { return error.localizedDescription }
        return switch error {
        case .unreadable: "The memory file is too large or can't be read."
        case .notFound: "Couldn't find this memory."
        }
    }

    private func link(_ error: DesktopAppHandoff.LinkError) -> String {
        switch error {
        case .noSessionLink(let name): pick(error.localizedDescription, "\(name) has no link for a new session. Open its app instead.")
        case .invalidDirectory(let path): pick("請先選取存在的本機工作資料夾：\(path)", "Choose an existing local folder first: \(path)")
        }
    }

    /// These carry no wording of their own; the system would only show a type name and a number.
    private func workflow(_ error: WorkflowError) -> String {
        switch error {
        case .invalidTransition: pick("目前階段不能進行這個動作。", "This is not available at this stage.")
        case .missingLeader: pick("請先選擇負責人。", "Choose a lead first.")
        case .emptyProposal: pick("負責人沒有寫出方案，請再試一次。", "The lead returned an empty plan. Try again.")
        case .missingReview: pick("還沒有審查結果。", "There is no review result yet.")
        }
    }
}
