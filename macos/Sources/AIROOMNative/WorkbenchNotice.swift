import SwiftUI
import AIROOMCore

/// Keep the notice inside the window. An attached sheet can intercept Quit
/// before the app delegate gets a chance to protect unsaved work.
struct WorkbenchNotice: View {
    let message: String
    let language: InterfaceLanguage
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(StudioI18n.t("工作台提醒", "Workbench Notice", language), systemImage: "info.circle")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                // A launch notice can arrive before any control has keyboard focus.
                Button(action: dismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(StudioI18n.t("關閉", "Close", language))
                .help(StudioI18n.t("關閉", "Close", language))
            }
            ViewThatFits(in: .vertical) {
                Text(verbatim: message).fixedSize(horizontal: false, vertical: true)
                ScrollView { Text(verbatim: message).frame(maxWidth: .infinity, alignment: .leading) }
            }
            HStack {
                Spacer()
                Button(StudioI18n.t("確定", "OK", language), action: dismiss)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("workbench.notice.dismiss")
            }
        }
        .padding(24)
        .frame(maxWidth: 420)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.25), radius: 20, y: 8)
        .padding(20)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

/// Keep the saved responder outside the message-specific view. Replacing a
/// notice must not restore focus between two reports or interrupt marked text.
struct NoticeEditorFocus: NSViewRepresentable {
    weak var deferredEditor: NSView?
    let mayRestore: @MainActor () -> Bool

    final class Anchor: NSView {
        weak var source: NSView?
        weak var owner: NSWindow?
        var selection: NSRange?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            owner = window
            guard let editor = window.firstResponder as? NSTextView,
                  !editor.hasMarkedText() else { return }
            // A shared field editor may belong to another field after dismissal.
            source = editor.isFieldEditor ? editor.delegate as? NSTextField : editor
            selection = editor.selectedRange()
            window.makeFirstResponder(nil)
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.source = deferredEditor
        return anchor
    }
    func updateNSView(_ view: Anchor, context: Context) {}
    func makeCoordinator() -> @MainActor () -> Bool { mayRestore }

    static func dismantleNSView(_ view: Anchor, coordinator: @escaping @MainActor () -> Bool) {
        guard let window = view.owner, let source = view.source else { return }
        let selection = view.selection
        // Allow SwiftUI to re-enable the underlying input first.
        DispatchQueue.main.async { [weak window, weak source] in
            guard let window, let source, source.window === window, window.isVisible,
                  !source.isHiddenOrHasHiddenAncestor, window.attachedSheet == nil,
                  window.firstResponder === window || window.firstResponder == nil,
                  coordinator() else { return }
            if let editor = source as? NSTextView, editor.isEditable, !editor.hasMarkedText() {
                window.makeFirstResponder(editor)
            } else if let field = source as? NSTextField, field.isEnabled, field.isEditable,
                      window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView,
                      let selection, NSMaxRange(selection) <= editor.string.utf16.count {
                editor.setSelectedRange(selection)
            }
        }
    }
}
