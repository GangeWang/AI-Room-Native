import SwiftUI
import AppKit
import AIROOMCore
import AIROOMWording

struct InterruptedProjectList: View {
    @ObservedObject var store: ProjectFlowStore
    @State private var projects: [InterruptedProject] = []
    @State private var confirmingRemoval: InterruptedProject?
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
                            } catch {
                                refresh()
                                problem = ProjectPresentation(language: store.language).failure(error)
                            }
                        }.disabled(!store.canDeleteFlow)
                    } else {
                        if item.canDismiss {
                            Text(t("找不到原副本。若在垃圾桶，請將這個資料夾放回原處，再重新檢查。",
                                   "Original copies not found. If this folder is in the Trash, use Put Back, then check again."))
                        } else {
                            Text(t("無法確認原副本。請檢查資料夾和讀取權限，再重新檢查。",
                                   "Could not verify the original copies. Check the folder and read permissions, then try again."))
                        }
                        Text(item.id.uuidString).textSelection(.enabled).font(.caption.monospaced())
                        Button(t("重新檢查", "Check again")) { refresh() }
                        if item.canDismiss {
                            Button(t("不復原，移除這筆紀錄…", "Discard recovery record…"), role: .destructive) {
                                confirmingRemoval = item
                            }.disabled(!store.canDeleteFlow)
                        }
                    }
                }.padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .onAppear { refresh() }
        .onChange(of: store.canDeleteFlow) { _, canDelete in
            // A job may have started during confirmation. Keep the reason visible until retry is possible.
            refresh(clearProblem: canDelete)
        }
        .onChange(of: store.flows.map(\.id)) { _, _ in refresh() }
        .alert(t("移除這筆復原紀錄？", "Discard this recovery record?"),
               isPresented: Binding(get: { confirmingRemoval != nil }, set: { if !$0 { confirmingRemoval = nil } }),
               presenting: confirmingRemoval) { item in
            Button(t("移除紀錄", "Discard record"), role: .destructive) {
                do {
                    try store.dismissInterruptedProject(item)
                    refresh()
                } catch ProjectDismissalError.projectRunning {
                    refresh()
                    problem = t("專案執行中，請稍後再試。", "A project is running. Try again later.")
                } catch {
                    refresh()
                    if (error as? CocoaError)?.code == .fileReadUnknown {
                        problem = t("紀錄或副本狀態已改變，請重新檢查。", "The record or copies changed. Check again.")
                    } else {
                        problem = t("無法移除紀錄。", "Could not discard the record.") + " " + ProjectPresentation(language: store.language).failure(error)
                    }
                }
            }.disabled(!store.canDeleteFlow)
            Button(t("取消", "Cancel"), role: .cancel) {}
        } message: { item in
            Text(t("移除後就無法再用這筆紀錄復原「\(item.title)」及其會議室。所有資料夾和垃圾桶內容都會保留。",
                   "You will no longer be able to recover “\(item.title)” and its room from this record. All folders and Trash contents will be kept.")
                 + "\n\n" + item.id.uuidString)
        }
    }

    private func refresh(clearProblem: Bool = true) {
        do {
            projects = try store.interruptedProjects()
            if clearProblem { problem = nil }
        } catch { projects = []; problem = ProjectPresentation(language: store.language).failure(error) }
    }
}
