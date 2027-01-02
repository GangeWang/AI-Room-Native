import AIROOMCore
import AppKit

@MainActor
enum ProjectDeletionConfirmation {
    static func request(_ flow: ProjectFlow, in store: ProjectFlowStore,
                        present: @MainActor (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }) {
        // A context menu and a modal alert can each outlive the record shown.
        func current() -> Bool { store.flows.contains(flow) && store.canDeleteFlow(flow.id) }
        guard current() else { return }
        let prompt = alert(title: flow.title, notice: store.deletionNotice(flow.id), language: store.language)
        guard present(prompt) == .alertSecondButtonReturn, current() else { return }
        store.deleteFlow(flow.id)
    }

    static func alert(title: String, notice: String, language: InterfaceLanguage) -> NSAlert {
        func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, language) }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = t("刪除「\(title)」的紀錄？", "Delete the record of “\(title)”?")
        alert.informativeText = t("副本會移到垃圾桶，原始資料夾不受影響。",
                                  "Its copies go to the Trash. The original folder stays untouched.")
        let cancel = alert.addButton(withTitle: t("取消", "Cancel"))
        alert.addButton(withTitle: t("刪除", "Delete")).hasDestructiveAction = true
        alert.window.defaultButtonCell = nil
        cancel.keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = cancel
        if !notice.isEmpty {
            let scroll = NSTextView.scrollableTextView()
            scroll.frame = NSRect(x: 0, y: 0, width: 440, height: 185)
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            if let text = scroll.documentView as? NSTextView {
                text.isEditable = false
                text.isSelectable = true
                text.font = .systemFont(ofSize: NSFont.systemFontSize)
                text.textContainer?.lineBreakMode = .byCharWrapping
                text.string = notice
            }
            alert.accessoryView = scroll
        }
        return alert
    }
}
