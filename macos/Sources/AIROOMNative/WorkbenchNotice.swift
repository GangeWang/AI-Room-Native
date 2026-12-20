import SwiftUI
import AIROOMCore

/// Keep the notice inside the window. A native alert sheet can intercept Quit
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
