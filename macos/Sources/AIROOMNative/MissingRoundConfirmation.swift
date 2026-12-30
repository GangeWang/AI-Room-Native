import AIROOMCore
import AIROOMWording
import AppKit

@MainActor
enum MissingRoundConfirmation {
    static func ask(_ question: MissingRoundCopy, _ language: InterfaceLanguage) -> MissingRoundCopy.Choice? {
        choice(for: alert(question, language).runModal())
    }

    static func choice(for response: NSApplication.ModalResponse) -> MissingRoundCopy.Choice? {
        switch response {
        case .alertSecondButtonReturn: .repeatTasks
        case .alertThirdButtonReturn: .useCurrentFolder
        default: nil
        }
    }

    static func alert(_ question: MissingRoundCopy, _ language: InterfaceLanguage) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = StudioI18n.t("要重跑這一輪的任務嗎？", "Run the tasks in this round again?", language)
        alert.informativeText = MissingRoundPresentation(language: language).message(question)
        let cancel = alert.addButton(withTitle: StudioI18n.t("取消", "Cancel", language))
        alert.addButton(withTitle: StudioI18n.t("重跑本輪任務", "Run tasks again", language))
        alert.addButton(withTitle: StudioI18n.t("沿用目前資料夾", "Use current folder", language))
        // Return may still be repeating from the editor that opened this
        // dialog. Require an explicit choice, with Escape to cancel.
        alert.window.defaultButtonCell = nil
        cancel.keyEquivalent = "\u{1b}"
        return alert
    }
}
