import AppKit
import SwiftUI

/// Keep the host's single-line input separate from the two audience fields.
/// AppKit shares the field editor, so look it up on the control for each event.
struct LiveHostField: NSViewRepresentable {
    let placeholder: String
    let shortcut: CompositionShortcut
    @Binding var text: String
    @Binding var composing: Bool
    let submit: () -> Void

    func makeNSView(context: Context) -> Field {
        let field = Field(shortcut: shortcut)
        field.bezelStyle = .roundedBezel
        field.usesSingleLineMode = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = field
        field.shortcut.attach(to: field)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        field.composition = context.environment.workbenchComposition
        field.placeholderString = placeholder
        if field.isEnabled != context.environment.isEnabled { field.isEnabled = context.environment.isEnabled }
        field.edited = { value, marked in
            if composing != marked { composing = marked }
            if !text.utf8.elementsEqual(value.utf8) { text = value }
        }
        field.submit = submit
        if field.editingView?.hasMarkedText() != true, !field.stringValue.utf8.elementsEqual(text.utf8) {
            field.shortcut.reset()
            field.stringValue = text
        }
    }

    static func dismantleNSView(_ field: Field, coordinator: ()) {
        field.composition?.update(field, marked: false)
        field.shortcut.detach(from: field)
        field.delegate = nil
        field.edited = nil
        field.submit = nil
    }

    final class Field: NSTextField, NSTextFieldDelegate, CommandReturnInput {
        weak var composition: WorkbenchComposition?
        let shortcut: CompositionShortcut
        var editingView: NSTextView? { currentEditor() as? NSTextView }
        var edited: ((String, Bool) -> Void)?
        var submit: (() -> Void)?

        init(shortcut: CompositionShortcut) {
            self.shortcut = shortcut
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { return nil }

        func publishInput() {
            guard let editor = editingView else { return }
            composition?.update(self, marked: editor.hasMarkedText())
            edited?(editor.string, editor.hasMarkedText())
        }

        func controlTextDidChange(_ notification: Notification) { publishInput() }

        func controlTextDidEndEditing(_ notification: Notification) {
            composition?.update(self, marked: false)
            shortcut.reset()
            edited?(stringValue, false)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard command == #selector(NSResponder.insertNewline(_:)) else { return false }
            guard !textView.hasMarkedText() else { return true }
            publishInput()
            submit?()
            return true
        }
    }
}
