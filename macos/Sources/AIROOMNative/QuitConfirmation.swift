import AppKit
import AIROOMCore

enum QuitConfirmation {
    static func isRequired(for storage: StorageStatus) -> Bool {
        switch storage {
        case .memoryOnly: return true
        case .saved, .unavailable: return false
        }
    }

    @MainActor
    static func ask(language: InterfaceLanguage) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = StudioI18n.t("要結束 AIROOM 嗎？", "Quit AIROOM?", language)
        alert.informativeText = StudioI18n.t(
            "目前的修改只在記憶體中，結束後會遺失。", "Your changes are only in memory and will be lost if you quit.", language)
        let cancel = alert.addButton(withTitle: StudioI18n.t("取消", "Cancel", language))
        cancel.keyEquivalent = "\u{1b}"
        let quit = alert.addButton(withTitle: StudioI18n.t("結束", "Quit", language))
        quit.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
