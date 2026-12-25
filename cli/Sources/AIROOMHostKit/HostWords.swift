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
            return problem(pick("無法解密本機資料，已停止寫入：\(error(reason))", "Could not decrypt local data. Saving stopped: \(error(reason))"))
        case let .saveFailed(reason, then):
            return problem(onWindows(BackupPresentation(language: then).saveFailure(reason)))
        case .desk(let report): return desk(report)
        case .backup(let report): return HostNotice(text: backup(report), isProblem: Self.isProblem(report))
        case .member(let report): return member(report)
        case .room(let report):
            let isProblem = if case .reminder = report { false } else { true }
            return HostNotice(text: onWindows(RoomPresentation(language: language).text(report)), isProblem: isProblem)
        case .project(let report): return report.map { problem(onWindows(ProjectPresentation(language: language).report($0))) }
        case .legacyProject(let report): return problem(onWindows(ProjectPresentation(language: language).legacy(report)))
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

    func error(_ error: any Error) -> String {
        // The core has no Chinese for this one where the program is not a Mac's.
        if case NativeCLIError.executableMissing(let name) = error {
            return pick("找不到 \(name)。請檢查 PATH，或在設定指定完整路徑。", "Could not find \(name). Check PATH or set its full path in Settings.")
        }
        return onWindows(failure(error))
    }

    func backup(_ report: BackupReport) -> String { onWindows(BackupPresentation(language: language).text(report)) }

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
        [("這台 Mac", "這台電腦"), ("this Mac", "this computer"), ("移到垃圾桶", "移到資源回收筒"),
         ("to the Trash", "to the Recycle Bin"), ("to Trash", "to the Recycle Bin")]
            .reduce(shared) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    // This host's own refusals, said by more than one page.
    func notEditable() -> String { pick("資料現在不能修改，這次的變更沒有存。", "The data cannot be changed right now, so this was not saved.") }
    func notSaving() -> String { pick("目前沒有存檔，不能這樣做。", "Nothing is being saved now, so this cannot be done.") }
}
