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
