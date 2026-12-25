import AIROOMCore
import AIROOMWording
import Foundation

/// Formats reports using the current archive language, including after an import.
/// Engines may outlive a window. Presentation targets must not keep the model alive.
@MainActor
final class WorkbenchPresentation {
    private let archive: ArchiveStore
    private let status: WorkbenchStatus
    private let post: @MainActor (String, String) -> Void
    weak var lounge: LoungeStore?
    weak var projects: ProjectFlowStore?
    weak var model: WorkbenchModel?

    init(_ archive: ArchiveStore, status: WorkbenchStatus,
         notify: @escaping @MainActor (String, String) -> Void) {
        self.archive = archive
        self.status = status
        post = notify
    }

    var outlets: WorkstationOutlets {
        var result = WorkstationOutlets(report: report, notify: notify)
        result.selectProject = { [self] in projects?.selectedFlowID = $0 }
        result.beforeOpening = { [self] in model?.checkForUpdates(manual: false, now: $0) }
        result.resetEditors = { [self] in
            if let model { WorkbenchRestoreHost(model: model).resetEditors() }
        }
        return result
    }

    private var language: InterfaceLanguage { archive.archive.settings.language }

    func report(_ event: WorkstationReport) {
        switch event {
        case .loadFailed(let error):
            status.message = language == .english
                ? "Could not decrypt local data. Saving stopped: \(BackupPresentation(language: language).failure(error))"
                : "無法解密本機資料，已停止寫入：\(BackupPresentation(language: language).failure(error))"
        case .saveFailed(let error, let language):
            status.message = BackupPresentation(language: language).saveFailure(error)
        case .desk(let value):
            status.message = DeskPresentation(language: language).text(value)
        case .backup(let value):
            status.message = BackupPresentation(language: language).text(value)
        case .member(let value):
            status.message = MemberPresentation(language: language).text(value)
        case .room(let value):
            status.message = RoomPresentation(language: language).text(value)
        case .roomProgress(let value):
            lounge?.progress = value
        case .project(let value):
            status.message = value.map(ProjectPresentation(language: language).report)
        case .projectProgress(let value):
            projects?.showProgress(value)
        case .legacyProject(let value):
            status.message = ProjectPresentation(language: language).legacy(value)
        case .live(let value):
            status.message = LivePresentation(language: language, name: archive.archive.memberName).text(value)
        }
    }

    func notify(_ event: WorkstationNotice) {
        let message: (title: String, body: String)
        switch event {
        case .desk(let value): message = DeskPresentation(language: language).notification(value)
        case .room(let value, let text):
            let room = RoomPresentation(language: language)
            message = (room.title(value), room.body(value, text))
        case .project(let value): message = ProjectPresentation(language: language).notification(value)
        case .memoryProposal(let value): message = MemberPresentation(language: language).notification(value)
        case .commandRoom(let value): message = value.message
        }
        post(message.title, message.body)
    }
}
