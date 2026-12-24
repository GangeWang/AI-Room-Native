import SwiftUI
import AppKit
import AIROOMCore
import AIROOMPresentation
import AIROOMWording

struct ProjectsView: View {
    var initialProjectID: UUID? = nil
    @ObservedObject var store: LegacyProjectStore
    @Environment(\.colorScheme) private var scheme
    private func t(_ key: String) -> String { LocalizedUI.text(key, language: store.language) }
    @State private var selectedID: UUID?
    var body: some View {
        VStack(spacing: 0) {
            ProjectStorageNotice(storage: store.storage, language: store.language)
            content
        }
    }

    private var content: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                StudioPageHeading(title: t("專案工作區"),
                    subtitle: t("先在副本執行，逐檔驗收後才能寫回原資料夾。"))
                TextField(t("專案名稱"), text: $store.projectTitleDraft)
                HStack {
                    TextField(t("原始資料夾"), text: $store.projectFolderDraft)
                    Button(t("選取")) { chooseFolder() }
                }
                WithheldFilesNotice(folder: store.projectFolderDraft)
                Button(t("建立專案")) { store.addProject() }
                    .disabled(!store.canRunProjects)
                    .buttonStyle(.studioPrimary)
                Divider()
                List(selection: $selectedID) {
                    ForEach(store.projects) { project in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(project.title).font(.headline)
                            Text(LocalizedUI.phase(project.phase, language: store.language)).font(.caption).foregroundStyle(.secondary)
                        }.tag(project.id)
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .padding(17)
            .frame(minWidth: 265, idealWidth: 295, maxWidth: 340)
            .background(StudioTheme.sidebar(scheme))
            Divider()
            if let project = store.projects.first(where: { $0.id == selectedID }) {
                ProjectDetailView(store: store, project: project)
            } else {
                StudioEmptyState(icon: "folder.badge.gearshape", title: t("選擇或建立專案"),
                                 detail: t("建立專案後，輸入需求即可在獨立副本執行。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            if selectedID == nil {
                selectedID = initialProjectID ?? store.projects.first?.id
            }
        }
        .onChange(of: initialProjectID) { _, newValue in
            if let newValue { selectedID = newValue }
        }
    }
    private func chooseFolder() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = false
        if picker.runModal() == .OK, let url = picker.url { store.projectFolderDraft = url.path }
    }
}

private struct ProjectDetailView: View {
    @ObservedObject var store: LegacyProjectStore
    private func t(_ key: String) -> String { LocalizedUI.text(key, language: store.language) }
    let project: ProjectRecord
    @State private var selectedChange: String?
    @State private var confirmWriteback = false
    @State private var composing: DiscussionInput?

    // A new draft may already contain the same text by the time SwiftUI renders the send.
    private struct DiscussionInput: Equatable {
        let target: LegacyProjectStore.DiscussionTarget
        let lastSubmission: UUID?
    }

    private var discussionInput: DiscussionInput {
        let last = store.workflow(for: project.id)?.discussion.last { $0.speaker == .user }
        return DiscussionInput(target: store.discussionTarget(for: project.id), lastSubmission: last?.id)
    }

    @ViewBuilder private var discussionEditor: some View {
        let input = discussionInput
        let target = input.target
        DraftEditor(target: input, text: store[draft: target]) { text, marked in
            guard input == discussionInput, store.canEdit else { return }
            composing = marked ? input : nil
            if !store[draft: target].utf8.elementsEqual(text.utf8) { store[draft: target] = text }
        }
        .onChange(of: input) { composing = nil }
        .disabled(!store.canEdit)
        .accessibilityLabel(StudioI18n.t("討論需求", "Discussion draft", store.language))
        .frame(height: 70).padding(6)
        .overlay(alignment: .topLeading) {
            if store[draft: target].isEmpty && composing != input {
                Text(StudioI18n.t("輸入想討論的需求…", "Describe what you’d like to discuss…", store.language))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 11).padding(.vertical, 6)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .studioCard(radius: StudioMetrics.radiusControl)
        Button(StudioI18n.t("請 Claude 和 Codex 討論需求", "Ask Claude and Codex to discuss it", store.language)) {
            guard input == discussionInput, composing != input else { return }
            store.discussProject(target)
        }
        .disabled(composing == input || !store.canRunProjects || store.projectBusy || store[draft: target].isEmpty)
    }

    private var task: Binding<String> {
        Binding(get: { store.projects.first(where: { $0.id == project.id })?.task ?? "" },
                set: { store.updateProjectTask(id: project.id, task: $0) })
    }

    private var canEditTask: Bool {
        guard store.canEdit, project.phase == .draft else { return false }
        let step = store.workflow(for: project.id)?.step
        return step == nil || step == .discussion
    }
    private var changes: [FileChange] { (try? store.projectChanges(id: project.id)) ?? [] }
    private func stepTitle(_ step: TeamProjectStep) -> String {
        ProjectLabels(language: store.language).legacyStep(step)
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(project.title).font(.title.bold())
                if let workflow = store.workflow(for: project.id) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 6) {
                            ForEach(TeamProjectStep.allCases, id: \.self) { step in
                                Text(stepTitle(step)).font(.caption2.weight(.medium))
                                    .padding(.horizontal, 9).padding(.vertical, 6)
                                    .background(step == workflow.step ? Color.orange.opacity(0.22) : Color.secondary.opacity(0.08), in: Capsule())
                            }
                        }
                        Text(StudioI18n.t("目前階段：", "Current step: ", store.language) + stepTitle(workflow.step)).font(.headline)
                        if workflow.step == .discussion {
                            discussionEditor
                            ForEach(workflow.discussion.suffix(12)) { entry in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(entry.displayedSpeaker(language: store.language)).font(.subheadline.weight(.semibold))
                                    Text(entry.displayedBody(language: store.language)).font(.body).textSelection(.enabled)
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .studioCard()
                            }
                            HStack {
                                Text(StudioI18n.t("討論足夠後選負責人：", "When the discussion is done, choose a lead:", store.language))
                                ForEach(workflow.participants) { agent in
                                    Button(agent.shortName) { store.chooseWorkflowLeader(id: project.id, agent: agent) }
                                        .disabled(!store.canRunProjects || store.projectBusy)
                                }
                            }
                        } else if workflow.step == .leader {
                            Text(StudioI18n.t("負責人：", "Lead: ", store.language) + (workflow.leader?.shortName ?? StudioI18n.t("未選擇", "not chosen", store.language)))
                            Button(StudioI18n.t("由負責人擬定可驗收方案", "Ask the lead for a plan", store.language)) { store.generateWorkflowProposal(id: project.id) }
                                .buttonStyle(.studioPrimary).disabled(!store.canRunProjects || store.projectBusy)
                        } else if workflow.step == .proposal {
                            Text(StudioI18n.t("工作方案（請確認後才允許執行）", "Plan (nothing runs until you approve it)", store.language)).font(.headline)
                            Text(workflow.proposal).textSelection(.enabled)
                            Button(StudioI18n.t("核准方案並在副本執行", "Approve and run in a copy", store.language)) { store.approveWorkflowAndRun(id: project.id) }
                                .buttonStyle(.studioPrimary).disabled(!store.canRunProjects || store.projectBusy)
                            if workflow.reviewRejected { Text(StudioI18n.t("上一輪被駁回，請重新檢查方案。", "The last round was rejected. Check the plan again.", store.language))
                                .foregroundStyle(.orange).font(.caption) }
                        } else if workflow.step == .execution {
                            Text(StudioI18n.t("已核准方案；Codex 在獨立副本執行中。", "Plan approved. Codex is working in a separate copy.", store.language))
                                .font(.caption).foregroundStyle(.secondary)
                            if project.phase == .failed {
                                Button(StudioI18n.t("重新在副本執行本輪任務", "Run this round again in a copy", store.language)) { store.startProject(id: project.id) }
                                    .disabled(!store.canRunProjects || store.projectBusy)
                            }
                        } else if workflow.step == .review {
                            Text(StudioI18n.t("執行完畢；必須逐檔檢查，由你決定驗收或駁回。", "The run is finished. Check each file, then accept or reject it.", store.language))
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Label(StudioI18n.t("專案已驗收完成", "The project is accepted", store.language), systemImage: "checkmark.seal")
                                .foregroundStyle(.green)
                        }
                    }
                }
                StudioPhasePill(phase: project.phase, language: store.language)
                LabeledContent(t("原始路徑"), value: project.originalFolder)
                    .textSelection(.enabled)
                LabeledContent(t("狀態"), value: LocalizedUI.phase(project.phase, language: store.language))
                Text(t("工作需求")).font(.headline)
                StoredTextEditor(record: project.id, generation: { store.restoreGeneration }, text: task)
                    .frame(height: 120)
                    .padding(6)
                    .background(StudioWell(), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .disabled(!canEditTask)
                HStack {
                    if store.workflow(for: project.id) == nil && (project.phase == .draft || project.phase == .rejected || project.phase == .failed) {
                        Button(t("在獨立副本執行（Codex）")) { store.startProject(id: project.id) }
                            .buttonStyle(.studioPrimary)
                            .disabled(!store.canRunProjects || store.projectBusy)
                    }
                    if project.phase == .executing {
                        ProgressView().controlSize(.small)
                        Button(t("中止"), role: .destructive) { store.stopProject() }
                    }
                    if project.phase == .reviewing {
                        Button(t("確認套用到原資料夾")) { confirmWriteback = true }
                            .buttonStyle(.studioPrimary)
                            .disabled(!store.canRunProjects || store.projectBusy)
                        Button(t("請 Claude 進行唯讀審查")) { store.reviewProjectWithClaude(id: project.id) }
                            .disabled(!store.canRunProjects || store.projectBusy)
                        Button(t("駁回這次修改")) { store.rejectProject(id: project.id) }
                            .disabled(!store.canRunProjects || store.projectBusy)
                    }
                }
                Text(t("注意：這是工作副本與人工驗收機制，不是 macOS 系統沙箱。Codex CLI 仍以本機使用者權限啟動；不要用於不可信任的任務。"))
                    .font(.caption).foregroundStyle(.orange)
                if !project.report.isEmpty {
                    Divider()
                    Text(t("執行報告")).font(.headline)
                    Text(ProjectPresentation(language: store.language).legacyReport(project)).textSelection(.enabled)
                }
                if let review = project.reviewNotes, !review.isEmpty {
                    Divider()
                    Text(t("審查意見")).font(.headline)
                    Text(ProjectPresentation(language: store.language).legacyReview(review)).textSelection(.enabled)
                }
                if store.projectBusy && project.phase == .reviewing {
                    Button(t("中止"), role: .destructive) { store.stopProject() }
                }
                if project.phase == .reviewing || project.phase == .accepted || project.phase == .rejected {
                    Divider()
                    Text("\(t("檔案變更")) (\(changes.count))").font(.headline)
                    ForEach(changes) { item in
                        HStack {
                            Text(LocalizedUI.change(item.kind, language: store.language)).font(.caption.monospaced()).foregroundStyle(.secondary)
                            Button(item.path) { selectedChange = item.path }
                                .buttonStyle(.plain)
                                .foregroundStyle(.tint)
                            Spacer()
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .alert(t("確認寫回原始專案？"), isPresented: $confirmWriteback) {
            Button(t("取消"), role: .cancel) { }
            Button(t("核准寫回")) { store.acceptProject(id: project.id) }
                .disabled(!store.canRunProjects)
        } message: {
            Text(t("只有差異檢查中列出的檔案會寫入。若原始檔案已改變，系統將拒絕寫回。請先檢查每個變更。"))
        }
        .sheet(item: Binding(
            get: { selectedChange.map { SelectedFile(path: $0) } },
            set: { selectedChange = $0?.path }
        )) { item in
            FilePreviewView(store: store, projectID: project.id, path: item.path)
                .frame(minWidth: 850, minHeight: 560)
        }
    }
}

private struct SelectedFile: Identifiable {
    let path: String
    var id: String { path }
}

private struct FilePreviewView: View {
    @ObservedObject var store: LegacyProjectStore
    private func t(_ key: String) -> String { LocalizedUI.text(key, language: store.language) }
    @Environment(\.dismiss) private var dismiss
    let projectID: UUID
    let path: String
    var body: some View {
        let pair = try? store.projectPreview(id: projectID, path: path)
        VStack {
            HStack {
                Text("\(t("變更審查")): \(path)").font(.headline)
                Spacer()
                Button(t("關閉")) { dismiss() }
            }
            HStack {
                VStack(alignment: .leading) {
                    Text(t("修改前")).bold()
                    ScrollView { Text(pair.map { ProjectPresentation(language: store.language).preview($0.before) } ?? t("無法讀取")).font(.system(.body, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                }.frame(maxWidth: .infinity)
                Divider()
                VStack(alignment: .leading) {
                    Text(t("修改後")).bold()
                    ScrollView { Text(pair.map { ProjectPresentation(language: store.language).preview($0.after) } ?? t("無法讀取")).font(.system(.body, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                }.frame(maxWidth: .infinity)
            }
        }.padding()
    }
}
