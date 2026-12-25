import SwiftUI
import AIROOMCore
import AIROOMWording

/// One command room: the goal, branch, budget and controls on top; the
/// conversation and approval cards on the left; the task board on the right.
struct CommandRoomDetail: View {
    @ObservedObject var store: CommandRoomStore
    let room: CommandRoom
    @Environment(\.colorScheme) private var scheme
    @State private var starting = false
    @State private var confirmEnd = false
    @State private var editingBudget = false
    @State private var budgetDraft = 0
    @State private var goalExpanded = false
    @State private var delivering = false
    @State private var confirmUpgrade = false
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, store.language) }
    private var labels: CommandRoomLabels { store.labels }
    private var open: Bool { store.isOpen(room.id) }
    private var ended: Bool { room.status == .stopped || room.status == .finished }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            HStack(spacing: 0) {
                CommandRoomConversation(store: store, room: room) { delivering = true }
                    .frame(maxWidth: .infinity)
                Divider()
                CommandRoomBoard(store: store, room: room)
                    .frame(width: 320)
                    .background(StudioTheme.surface(scheme).opacity(0.35))
            }
        }
        .confirmationDialog(t("結束這間指揮室？", "End this command room?"), isPresented: $confirmEnd) {
            Button(t("結束", "End"), role: .destructive) { store.end(room.id) }
        } message: {
            Text(t("指揮官和所有任務都會停下，之後不能再繼續。分支 \(room.branch) 和 WIP 區都留在原處，不會刪除。",
                   "The commander and every task stop, and the room cannot be continued. The branch \(room.branch) and the worktree stay where they are."))
        }
        .confirmationDialog(t("升級成專案？", "Upgrade to a project?"), isPresented: $confirmUpgrade) {
            Button(t("升級", "Upgrade")) { Task { await store.upgradeToProject(room.id) } }
        } message: {
            Text(t("這間指揮室會結束並留作紀錄。新專案用它的 WIP 區當資料夾，成員是指揮官和房裡的成員，從討論開始走專案的步驟。",
                   "This room ends and stays as a record. The new project uses its worktree as the folder, with the commander and the room's members, and starts from the discussion."))
        }
        .sheet(isPresented: $delivering) { CommandRoomDeliverySheet(store: store, room: room) }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Text(NamePresentation(language: store.language).commandRoom(room.title)).font(StudioType.sectionTitle).lineLimit(1)
                StudioStatusBadge(text: labels.status(room), tint: labels.tint(room.status))
                Spacer(minLength: 12)
                controls
            }
            Button { goalExpanded.toggle() } label: {
                Text(room.goal)
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(goalExpanded ? nil : 2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(goalExpanded ? t("收起目標", "Collapse the goal") : t("展開完整目標", "Show the whole goal"))
            .accessibilityLabel(t("目標：", "Goal: ") + room.goal)
            HStack(spacing: 16) {
                Label(store.memberName(room.commander), systemImage: "person.crop.circle.badge.checkmark")
                    .help(t("指揮官", "Commander"))
                if !room.branch.isEmpty {
                    Label(room.branch, systemImage: "arrow.triangle.branch")
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .help(t("這間指揮室的分支", "This room's branch"))
                }
                budgetButton
                Spacer(minLength: 0)
            }
            .font(.caption).foregroundStyle(.secondary)
            .lineLimit(1)
            if let outcome = room.delivery {
                CommandDeliveryBanner(language: store.language, outcome: outcome)
            }
            if room.project != nil {
                Label(t("已升級成專案，到「專案」繼續。", "Upgraded to a project: carry on in Projects."), systemImage: "folder.badge.gearshape")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = store.lastError {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { store.clearError() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help(t("關閉", "Dismiss"))
                        .accessibilityLabel(t("關閉錯誤訊息", "Dismiss the error"))
                }
                .padding(10)
                .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: StudioMetrics.radiusControl, style: .continuous))
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            if !ended {
                if room.status == .running && open {
                    Button { store.pause(room.id) } label: { Label(t("暫停", "Pause"), systemImage: "pause.fill") }
                        .help(t("不開始新任務，也不送訊息給指揮官；執行中的任務會做完。", "No new task starts and the commander gets no messages; running tasks finish."))
                } else {
                    Button {
                        starting = true
                        Task { await store.start(room.id); starting = false }
                    } label: {
                        Label(room.branch.isEmpty ? t("開始", "Start") : t("繼續", "Continue"), systemImage: "play.fill")
                    }
                    .buttonStyle(.studioPrimary)
                    .disabled(starting || store.isInitializing(room.id) || room.status == .preparing && !room.branch.isEmpty)
                    .help(open ? t("讓房間繼續派工。", "Let the room hand out work again.")
                               : t("開一段新的指揮官對話，附上目前的紀錄和任務摘要。", "Starts a new commander conversation with a summary of the log and tasks."))
                }
                if starting { ProgressView().controlSize(.small) }
                if store.hasWorkToStop(room.id) {
                    Button(role: .destructive) { store.stop(room.id) } label: { Label(t("中止", "Stop"), systemImage: "stop.fill") }
                        .help(t("停下指揮官和所有任務，釋放所有鎖。沒提交的改動留在 WIP 區。", "Stops the commander and every task and releases every lock. Uncommitted changes stay in the worktree."))
                }
            }
            Menu {
                Button(t("交回分支…", "Hand Back the Branch…")) { delivering = true }
                    .disabled(!store.canDeliver(room.id))
                Button(t("升級成專案…", "Upgrade to a Project…")) { confirmUpgrade = true }
                    .disabled(!store.canUpgrade(room.id))
                if !ended {
                    Divider()
                    Button(t("結束這間指揮室…", "End This Room…"), role: .destructive) { confirmEnd = true }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(t("更多", "More"))
            .accessibilityLabel(t("更多動作", "More actions"))
        }
    }

    private var budgetButton: some View {
        Button {
            budgetDraft = room.budget.limit
            editingBudget = true
        } label: {
            Label(labels.budget(room.budget), systemImage: "gauge.with.dots.needle.33percent")
                .monospacedDigit()
        }
        .buttonStyle(.borderless)
        .disabled(ended)
        .help(t("調整預算", "Change the budget"))
        .popover(isPresented: $editingBudget, arrowEdge: .bottom) {
            BudgetEditor(language: store.language, used: room.budget.used, limit: $budgetDraft) {
                store.setBudget(room.id, limit: budgetDraft)
                editingBudget = false
            }
        }
    }
}

/// The budget's limit, 0 for none. Lowering it below what is used pauses the room at its next call.
struct BudgetEditor: View {
    let language: InterfaceLanguage
    let used: Int
    @Binding var limit: Int
    var onApply: () -> Void
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(t("預算", "Budget")).font(.headline)
            HStack(spacing: 8) {
                TextField("", value: $limit, format: .number).textFieldStyle(.roundedBorder).frame(width: 72).monospacedDigit()
                Stepper("", value: $limit, in: 0...10_000, step: 5).labelsHidden()
                Text(limit == 0 ? t("無上限", "No limit") : t("次呼叫", "calls")).foregroundStyle(.secondary)
            }
            Text(t("已用 \(used) 次。指揮官每收到一則訊息、每開始一個任務，各算一次。", "\(used) used. Each message to the commander and each task start counts once."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(t("套用", "Apply"), action: onApply)
                    .buttonStyle(.studioPrimary)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14).frame(width: 280)
    }
}
