import SwiftUI
import AppKit
import AIROOMCore

struct InterruptedProjectList: View {
    @ObservedObject var store: ProjectFlowStore
    @State private var projects: [InterruptedProject] = []
    @State private var problem: String?

    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, store.language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let problem { Text(problem).foregroundStyle(.secondary).font(.caption) }
            ForEach(projects) { item in
                VStack(alignment: .leading, spacing: 6) {
                    Label(t("專案刪除中斷", "Interrupted deletion"), systemImage: "exclamationmark.triangle")
                    Text(item.title).fontWeight(.semibold)
                    if let folder = item.copies {
                        Button(t("顯示副本", "Show copies")) {
                            NSWorkspace.shared.activateFileViewerSelecting([folder])
                        }
                        Button(t("復原專案與會議室", "Recover project and room")) {
                            do {
                                try store.restoreInterruptedProject(item.id)
                                refresh()
                            } catch { problem = error.localizedDescription }
                        }.disabled(!store.canDeleteFlow)
                    } else {
                        Text(t("找不到原副本。若在垃圾桶，請將這個資料夾放回原處，再重新檢查。",
                               "Original copies not found. If this folder is in the Trash, use Put Back, then check again."))
                        Text(item.id.uuidString).textSelection(.enabled).font(.caption.monospaced())
                        Button(t("重新檢查", "Check again")) { refresh() }
                    }
                }.padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .onAppear { refresh() }
        .onChange(of: store.canDeleteFlow) { _, _ in refresh() }
        .onChange(of: store.flows.map(\.id)) { _, _ in refresh() }
    }

    private func refresh() {
        do { projects = try store.interruptedProjects(); problem = nil }
        catch { projects = []; problem = error.localizedDescription }
    }
}
