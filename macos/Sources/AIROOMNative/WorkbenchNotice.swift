import SwiftUI
import AIROOMCore

/// Disabling a text editor ends its marked text. Record the input event
/// synchronously, before a save failure from the same edit can present UI.
@MainActor
final class WorkbenchComposition: ObservableObject {
    private var active: ObjectIdentifier?
    var isActive: Bool { active != nil }

    func update(_ owner: NSView, marked: Bool) {
        let id = ObjectIdentifier(owner)
        if marked {
            guard active != id else { return }
            active = id
        } else {
            guard active == id else { return }
            active = nil
        }
        // Field editors may resign while SwiftUI is dismantling a page.
        DispatchQueue.main.async { [weak self] in self?.objectWillChange.send() }
    }
}

private enum WorkbenchCompositionKey: EnvironmentKey {
    static let defaultValue: WorkbenchComposition? = nil
}

extension EnvironmentValues {
    var workbenchComposition: WorkbenchComposition? {
        get { self[WorkbenchCompositionKey.self] }
        set { self[WorkbenchCompositionKey.self] = newValue }
    }
}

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
        .background(ReleaseNoticeEditor())
    }
}

/// A disabled text view can still consume the first Return. Act only on the
/// presenting window, and never force an input method to commit marked text.
private struct ReleaseNoticeEditor: NSViewRepresentable {
    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let editor = window.firstResponder as? NSTextView,
                  !editor.hasMarkedText() else { return }
            window.makeFirstResponder(nil)
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {}
}
