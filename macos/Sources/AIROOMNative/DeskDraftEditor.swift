import AppKit
import SwiftUI

/// A desk draft must match the visible text even before the input method commits it.
/// SwiftUI's TextEditor can keep marked text out of its binding until then.
struct DeskDraftEditor: NSViewRepresentable {
    let text: String
    let edited: (String, Bool) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        let editor = DraftTextView(frame: .zero)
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
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? DraftTextView else { return }
        editor.edited = nil
        if editor.isEditable != context.environment.isEnabled { editor.isEditable = context.environment.isEnabled }
        // Never replace equal text. Doing so resets the selection and the marked range.
        if !editor.string.utf8.elementsEqual(text.utf8) {
            editor.string = text
            editor.undoManager?.removeAllActions(withTarget: editor)
        }
        editor.edited = edited
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
        (scroll.documentView as? DraftTextView)?.edited = nil
    }
}

private final class DraftTextView: NSTextView {
    var edited: ((String, Bool) -> Void)?

    override func didChangeText() {
        super.didChangeText()
        guard isEditable else { return }
        edited?(string, hasMarkedText())
    }
}
