import AppKit
import SwiftUI

/// Reports visible text and whether the input method is still composing it.
/// The caller identifies the draft. A different target starts a new undo history
/// even if the two drafts have identical text.
struct DraftEditor<Target: Equatable>: NSViewRepresentable {
    let target: Target
    let text: String
    var caretAtEndOnReplacement = false
    var protectsCommandReturn = false
    let edited: (String, Bool) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        let editor = DraftTextView<Target>(frame: .zero)
        editor.drawsBackground = false
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.font = .preferredFont(forTextStyle: .body)
        editor.textColor = .labelColor
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = editor
        if protectsCommandReturn { editor.shortcut.attach(to: editor) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? DraftTextView<Target> else { return }
        editor.edited = nil
        editor.composition = context.environment.workbenchComposition
        if editor.isEditable != context.environment.isEnabled { editor.isEditable = context.environment.isEnabled }
        editor.display(text, for: target, caretAtEnd: caretAtEndOnReplacement)
        editor.edited = edited
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
        guard let editor = scroll.documentView as? DraftTextView<Target> else { return }
        editor.edited = nil
        editor.composition?.update(editor, marked: false)
        editor.shortcut.detach(from: editor)
        editor.clearHistory()
    }
}

private final class DraftTextView<Target: Equatable>: NSTextView, CommandReturnInput {
    let shortcut = CompositionShortcut()
    var editingView: NSTextView? { self }
    var edited: ((String, Bool) -> Void)?
    weak var composition: WorkbenchComposition?

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        composition?.update(self, marked: false)
        shortcut.reset()
        return true
    }

    private var target: Target?

    override func unmarkText() {
        super.unmarkText()
        composition?.update(self, marked: hasMarkedText())
    }

    private lazy var history: UndoManager = {
        let manager = UndoManager()
        // Undo can replace the text storage before the next didChangeText callback.
        for event in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(historyChanged(_:)),
                                                   name: event, object: manager)
        }
        return manager
    }()
    override var undoManager: UndoManager? { history }

    // AppKit normally routes the Edit menu to the window's undo manager.
    @objc func undo(_ sender: Any?) {
        if isEditable && history.canUndo { history.undo() }
    }

    @objc func redo(_ sender: Any?) {
        if isEditable && history.canRedo { history.redo() }
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(undo(_:)): return isEditable && history.canUndo
        case #selector(redo(_:)): return isEditable && history.canRedo
        default: return super.validateMenuItem(menuItem)
        }
    }

    // Keep the same first responder. Only an external replacement or a different
    // input target ends composition and starts a new, editor-local undo history.
    func display(_ text: String, for next: Target, caretAtEnd: Bool) {
        guard target != next || !string.utf8.elementsEqual(text.utf8) else { return }
        shortcut.reset()
        if hasMarkedText() {
            unmarkText()
            if window?.firstResponder === self { inputContext?.discardMarkedText() }
        }
        target = next
        string = text
        setSelectedRange(NSRange(location: caretAtEnd ? text.utf16.count : 0, length: 0))
        clearHistory()
    }

    func clearHistory() {
        breakUndoCoalescing()
        history.removeAllActions()
    }

    @objc private func historyChanged(_ notification: Notification) {
        publishInput()
    }

    override func didChangeText() {
        super.didChangeText()
        publishInput()
    }

    func publishInput() {
        guard isEditable else { return }
        composition?.update(self, marked: hasMarkedText())
        edited?(string, hasMarkedText())
    }
}
