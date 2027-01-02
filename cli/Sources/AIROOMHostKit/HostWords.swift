import AIROOMCore
import AIROOMPresentation
import AIROOMWording
import Foundation

/// The one place where the host turns what the core reports into words for the
/// owner. The sentences are the ones every host shares (AIROOMWording); what is
/// written out here is what only this host says.
struct HostWords: BilingualPresentation {
    let language: InterfaceLanguage
    private let memberName: (MemberID) -> String

    @MainActor init(_ host: WorkstationHost) {
        let archive = host.archive
        language = archive.settings.language
        memberName = { archive.memberName($0) }
    }

    /// Nil: nothing to tell. How far a run is belongs to its page, not to a notice.
    func notice(_ report: WorkstationReport) -> HostNotice? {
        func problem(_ text: String) -> HostNotice { HostNotice(text: text, isProblem: true) }
        switch report {
        case .loadFailed(let reason):
            return problem(archiveFailure(reason))
        case let .saveFailed(reason, then):
            return problem(onWindows(BackupPresentation(language: then).saveFailure(reason)))
        case .desk(let report): return desk(report)
        case .backup(let report): return HostNotice(text: backup(report), isProblem: Self.isProblem(report))
        case .member(let report): return member(report)
        case .room(let report):
            let isProblem = if case .reminder = report { false } else { true }
            return HostNotice(text: onWindows(RoomPresentation(language: language).text(report)), isProblem: isProblem)
        case .project(let report):
            return report.map {
                let text = ProjectPresentation(language: language).report($0)
                // The path can itself contain a platform phrase, including in a saved pause.
                if case .applyFailed(is WorkspaceTypeChange) = $0 { return problem(text) }
                if case .paused(let detail) = $0,
                   FailureNote.read(detail, among: [.fileToFolder, .folderToFile]) != nil { return problem(text) }
                #if os(Windows)
                // The retained path itself may contain a phrase such as “to Trash”.
                if case .movingCopiesFailed = $0 { return problem(text) }
                #endif
                if case .retainedPreparations = $0 { return problem(text) }
                return problem(onWindows(text))
            }
        case .legacyProject(let report):
            let text = ProjectPresentation(language: language).legacy(report)
            if case .applyFailed(is WorkspaceTypeChange) = report { return problem(text) }
            return problem(onWindows(text))
        case .live(let report):
            let isProblem = switch report { case .interjectionAccepted, .missingBody: false; default: true }
            return HostNotice(text: onWindows(LivePresentation(language: language, name: memberName).text(report)), isProblem: isProblem)
        case .roomProgress, .projectProgress: return nil
        }
    }

    func toast(_ notice: WorkstationNotice) -> HostToast {
        let words: (title: String, body: String) = switch notice {
        case .desk(let notice): DeskPresentation(language: language).notification(notice)
        case .room(let notice, let text):
            (RoomPresentation(language: language).title(notice), RoomPresentation(language: language).body(notice, text))
        case .project(let notice): ProjectPresentation(language: language).notification(notice)
        case .memoryProposal(let notice): MemberPresentation(language: language).notification(notice)
        case .commandRoom(let notice): notice.message
        }
        return HostToast(title: onWindows(words.title), body: onWindows(words.body))
    }

    /// The store also accepts legacy JSON. An unavailable archive does not
    /// establish a wrong key, and decoding errors can include private values.
    func archiveFailure(_ reason: any Error) -> String {
        switch reason {
        case is AttachmentRollbackError:
            return pick("無法開啟本機存檔，已停止寫入。\n", "Could not open the local archive. Saving stopped.\n") + failure(reason)
        case is DecodingError:
            return pick("已讀取本機存檔，但無法解析內容，已停止寫入。存檔可能來自較新的版本。請更新 AI Room 或從備份還原。",
                        "AI Room opened the local archive but could not read its contents. Saving stopped. A newer version may have created it. Update AI Room or restore a backup.")
        case StateProtectionError.invalidCiphertext:
            return pick("本機存檔不完整或加密格式無法辨識，已停止寫入。請保留原檔並從備份還原。",
                        "The archive is incomplete or its encryption format is unrecognized. Saving stopped. Keep the original and restore a backup.")
        case StateProtectionError.encryptionUnavailable, StateProtectionError.keychain:
            return pick("目前無法使用本機資料保護，已停止寫入。請確認使用原來的 Windows 帳戶，再重新開啟。",
                        "Local data protection is unavailable. Saving stopped. Check that you are using the original Windows account and reopen AI Room.")
        case let error as CocoaError where error.code == .fileReadNoPermission:
            return pick("沒有權限讀取本機存檔，已停止寫入。請確認帳戶能讀取資料夾和存檔，再重新開啟。",
                        "AI Room does not have permission to read the local archive. Saving stopped. Check access to the folder and file, then reopen AI Room.")
        case is CocoaError:
            return pick("無法讀取本機存檔，已停止寫入。請確認磁碟和檔案可供讀取，並保留原檔。",
                        "Could not read the local archive. Saving stopped. Check whether the drive and file are accessible and keep the original.")
        default:
            return pick("無法開啟本機存檔，已停止寫入。請保留原檔，確認存檔完整且使用原來的 Windows 帳戶，或從備份還原。",
                        "Could not open the local archive. Saving stopped. Keep the original, check the file and Windows account, or restore a backup.")
        }
    }

    func error(_ error: any Error) -> String {
        // The core has no Chinese for this one where the program is not a Mac's.
        if case NativeCLIError.executableMissing(let name) = error {
            return pick("找不到 \(name)。請檢查 PATH，或在設定指定完整路徑。", "Could not find \(name). Check PATH or set its full path in Settings.")
        }
        #if os(Windows)
        // This notice already names Windows. Do not translate a supplied file name.
        if error is WindowsCopyBudget { return failure(error) }
        #endif
        if error is WorkspaceTypeChange || error is AttachmentRollbackError { return failure(error) }
        return onWindows(failure(error))
    }

    func backup(_ report: BackupReport) -> String {
        BackupPresentation(language: language).text(report, adapting: onWindows)
    }

    static func isProblem(_ report: BackupReport) -> Bool {
        switch report {
        case .needsConfirmation, .restoreFailed, .backupFailed, .deleteFailed, .exportUnavailable, .exportFailed: true
        case .cancelled, .restored, .backedUp, .deleted, .exported: false
        }
    }

    func member(_ report: MemberReport) -> HostNotice {
        let isProblem = switch report {
        case .busy, .failure, .proposalBlocked, .proposalFailed: true
        case .imported, .nothingToPropose, .proposed: false
        }
        return HostNotice(text: onWindows(MemberPresentation(language: language).text(report)), isProblem: isProblem)
    }

    /// The shared sentences name the Mac and its Trash in a few places; the owner here has neither.
    func onWindows(_ shared: String) -> String {
        [("這台 Mac", "這台電腦"), ("this Mac", "this computer"), ("移到垃圾桶", "移到 AI Room 回收區"),
         ("to the Trash", "to AI Room Trash"), ("to Trash", "to AI Room Trash")]
            .reduce(shared) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    // This host's own refusals, said by more than one page.
    func notEditable() -> String { pick("資料現在不能修改，這次的變更沒有存。", "The data cannot be changed right now, so this was not saved.") }
    func notSaving() -> String { pick("目前沒有存檔，不能這樣做。", "Nothing is being saved now, so this cannot be done.") }
}
