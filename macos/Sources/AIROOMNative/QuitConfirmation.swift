import AppKit
import AIROOMCore

enum QuitConfirmation {
    /// Why quitting now would lose work.
    enum Reason: Equatable {
        /// Edits are kept in memory only and are never written.
        case memoryOnly
        /// A restore question is waiting. Editing is paused, so storage reads as unavailable,
        /// but edits made in memory before the restore was started are still only in memory.
        case restoreQuestion
    }

    static func reason(storage: StorageStatus, restoreQuestionPending: Bool) -> Reason? {
        switch storage {
        case .memoryOnly: return .memoryOnly
        case .unavailable where restoreQuestionPending: return .restoreQuestion
        case .saved, .unavailable: return nil
        }
    }

    @MainActor
    static func reason(for workbench: WorkbenchModel) -> Reason? {
        reason(storage: workbench.storage, restoreQuestionPending: workbench.unverifiedSafetyCopy != nil)
    }

    @MainActor
    static func ask(_ reason: Reason, language: InterfaceLanguage) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = StudioI18n.t("要結束 AIROOM 嗎？", "Quit AIROOM?", language)
        alert.informativeText = switch reason {
        case .memoryOnly:
            StudioI18n.t("目前的修改只在記憶體中，結束後會遺失。",
                         "Your changes are only in memory and will be lost if you quit.", language)
        case .restoreQuestion:
            StudioI18n.t("還原還在等你決定。現在結束不會覆蓋任何資料，但這次開啟後只留在記憶體中的修改會遺失。",
                         "A restore is still waiting for your decision. Quitting now replaces nothing, but changes kept only in memory during this session will be lost.",
                         language)
        }
        let cancel = alert.addButton(withTitle: StudioI18n.t("取消", "Cancel", language))
        cancel.keyEquivalent = "\u{1b}"
        let quit = alert.addButton(withTitle: StudioI18n.t("結束", "Quit", language))
        quit.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
