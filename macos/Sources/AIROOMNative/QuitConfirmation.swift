import AppKit
import AIROOMCore

extension QuitConfirmation {
    @MainActor
    static func reason(for workbench: WorkbenchModel) -> Reason? {
        workbench.lifecycle.host.quitReason
    }

    @MainActor
    static func ask(_ reason: Reason, language: InterfaceLanguage) -> Bool {
        alert(reason, language: language).runModal() == .alertSecondButtonReturn
    }

    @MainActor
    static func alert(_ reason: Reason, language: InterfaceLanguage) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = StudioI18n.t("要結束 AIROOM 嗎？", "Quit AIROOM?", language)
        alert.informativeText = switch reason {
        case .saveFailed:
            StudioI18n.t("上次儲存失敗，現在結束會遺失尚未儲存的修改。",
                         "The last save failed. If you quit now, your unsaved changes will be lost.", language)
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
        return alert
    }
}
