import SwiftUI
import AIROOMCore

/// The room's shared log as the owner reads it, the approval cards waiting
/// for the owner, and a box to talk to the commander.
struct CommandRoomConversation: View {
    @ObservedObject var store: CommandRoomStore
    let room: CommandRoom
    /// Opens the delivery sheet. It lives with the room, not the card, which goes away once delivery is done.
    var handBack: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draft = ""
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, store.language) }
    private var labels: CommandRoomLabels { store.labels }
    private var ended: Bool { room.status == .stopped || room.status == .finished }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(room.entries) { entry in
                            row(entry).id(entry.id)
                        }
                        if room.entries.isEmpty {
                            Text(t("按「開始」後，AI Room 會建立 WIP 區和分支，再把目標交給指揮官。", "Press Start: AI Room makes the worktree and branch, then hands the goal to the commander."))
                                .font(.callout).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity).padding(.top, 40)
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: StudioMetrics.column, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                // Opens at the latest entry. scrollTo in onAppear alone left it mid-log
                // (seen in the installed app): lazy rows were not laid out yet.
                .defaultScrollAnchor(.bottom)
                .onAppear { scrollToEnd(proxy, animated: false) }
                .onChange(of: room.entries.count) { _, _ in scrollToEnd(proxy, animated: !reduceMotion) }
            }
            if !room.pendingApprovals.isEmpty {
                Divider()
                approvals
            }
            Divider()
            composer
        }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let last = room.entries.last?.id else { return }
        if animated { withAnimation(StudioMotion.easeOut(0.25)) { proxy.scrollTo(last, anchor: .bottom) } }
        else { proxy.scrollTo(last, anchor: .bottom) }
    }

    // MARK: Log entries

    @ViewBuilder private func row(_ entry: CommandEntry) -> some View {
        switch entry.kind {
        case .owner:
            speaker(icon: AnyView(Image(systemName: "person.crop.circle.fill").font(.title3).foregroundStyle(StudioTheme.warning)),
                    name: store.ownerName.isEmpty ? t("你", "You") : store.ownerName, entry: entry)
        case .commander:
            speaker(icon: AnyView(StudioAvatar(agent: entry.author ?? room.commander, size: 26)),
                    name: store.memberName(entry.author ?? room.commander), entry: entry, tag: t("指揮官", "Commander"))
        case .dispatch:
            event(icon: "arrow.turn.down.right", tint: StudioTheme.violet,
                  title: t("派給 \(entry.author.map(store.memberName) ?? "?")", "To \(entry.author.map(store.memberName) ?? "?")"),
                  body: entry.body)
        case .taskResult:
            let task = room.tasks.first { $0.id == entry.taskID }
            event(icon: task?.status == .done ? "checkmark.circle" : "exclamationmark.circle",
                  tint: task.map { labels.tint($0.status) } ?? StudioTheme.slate,
                  title: "\(entry.author.map(store.memberName) ?? "?") · \(task.map { labels.status($0.status) } ?? "")",
                  body: labels.body(entry, task: task), lineLimit: nil)
        case .approval:
            event(icon: "checkmark.shield", tint: StudioTheme.orange, title: nil, body: labels.body(entry))
        case .system:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle").frame(width: 26)
                Text(labels.body(entry)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func speaker(icon: AnyView, name: String, entry: CommandEntry, tag: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 10) {
            icon.frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(name).font(.caption.weight(.semibold))
                    if let tag {
                        Text(tag).font(.caption2.weight(.semibold)).foregroundStyle(StudioTheme.orange)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(StudioTheme.orange.opacity(0.12), in: Capsule())
                    }
                    Text(entry.at.formatted(date: .omitted, time: .shortened)).font(.caption2).foregroundStyle(.tertiary)
                }
                RichText(entry.body, font: .callout).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func event(icon: String, tint: Color, title: String?, body: String, lineLimit: Int? = 6) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint).frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                if let title { Text(title).font(.caption.weight(.semibold)) }
                Text(body).font(.caption).foregroundStyle(.secondary).lineLimit(lineLimit)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    // MARK: Approvals

    private var approvals: some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach(room.pendingApprovals) { approval in
                    CommandApprovalCard(store: store, room: room, approval: approval, handBack: handBack)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .frame(maxWidth: StudioMetrics.column)
            .frame(maxWidth: .infinity)
        }
        // At most about two cards tall: the conversation above stays readable.
        .frame(maxHeight: 280)
        .fixedSize(horizontal: false, vertical: room.pendingApprovals.count == 1)
    }

    // MARK: Composer

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(ended ? t("這間指揮室已結束", "This room has ended") : t("跟指揮官說…", "Tell the commander…"),
                      text: $draft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...6)
                .onSubmit(send)
                .disabled(ended)
            Button(t("送出", "Send"), action: send)
                .disabled(ended || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .frame(maxWidth: StudioMetrics.column)
        .frame(maxWidth: .infinity)
        .help(room.status == .running ? "" : t("房間沒在進行時，訊息會記在紀錄裡，繼續時一起交給指揮官。",
                                               "While the room is not running, your message is kept in the log and handed to the commander when it continues."))
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !ended else { return }
        store.send(room.id, text)
        draft = ""
    }
}

/// An action the risk policy stopped. Budget cards carry their own budget field,
/// since approving without more budget would only stop again.
struct CommandApprovalCard: View {
    @ObservedObject var store: CommandRoomStore
    let room: CommandRoom
    let approval: CommandApproval
    var handBack: () -> Void = {}
    @Environment(\.colorScheme) private var scheme
    @State private var deciding = false
    @State private var limit = 0
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, store.language) }
    private var labels: CommandRoomLabels { store.labels }
    private var task: CommandTask? { room.tasks.first { $0.id == approval.taskID } }
    private var isBudget: Bool { approval.reason == .budgetExhausted }
    /// Pushing and opening a pull request go through the delivery sheet, where the owner sees what leaves.
    private var isHandBack: Bool {
        switch approval.action {
        case .push, .openPullRequest: return true
        default: return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: isBudget ? "gauge.with.dots.needle.100percent" : "exclamationmark.shield")
                    .foregroundStyle(StudioTheme.orange)
                Text(labels.approvalTitle(approval)).font(.callout.weight(.semibold)).lineLimit(2)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                if let task {
                    HStack(spacing: 4) {
                        StudioAvatar(agent: task.member, size: 16)
                        Text(store.memberName(task.member))
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(labels.approvalReason(approval)).font(.caption).foregroundStyle(.secondary)
            if let message = approval.message, !message.isEmpty {
                Text(message).font(.caption.monospaced()).lineLimit(4).textSelection(.enabled)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(StudioWell(), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityLabel(t("成員的說明：", "The member's note: ") + message)
            }
            HStack(spacing: 8) {
                if isBudget {
                    Text(t("新預算", "New budget")).font(.caption)
                    TextField("", value: $limit, format: .number).textFieldStyle(.roundedBorder).frame(width: 64).monospacedDigit()
                    Stepper("", value: $limit, in: 0...10_000, step: 5).labelsHidden()
                    Text(limit == 0 ? t("無上限", "No limit") : t("已用 \(room.budget.used)", "\(room.budget.used) used"))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer(minLength: 0)
                if deciding { ProgressView().controlSize(.small) }
                if isHandBack {
                    Button(t("先不要", "Not Now")) { decide(false) }
                        .disabled(deciding)
                        .help(t("指揮室繼續，分支留在 WIP 區。", "The room goes on and the branch stays in the worktree."))
                    Button(t("查看並交回…", "Review and Hand Back…")) { handBack() }
                        .buttonStyle(.studioPrimary)
                        .disabled(deciding || !store.canDeliver(room.id))
                } else {
                    Button(isBudget ? t("維持暫停", "Stay paused") : t("拒絕", "Reject")) { decide(false) }
                        .disabled(deciding)
                    Button(isBudget ? t("調高並繼續", "Raise and continue") : t("核准", "Approve")) { decide(true) }
                        .buttonStyle(.studioPrimary)
                        .disabled(deciding || isBudget && limit != 0 && limit <= room.budget.used)
                }
            }
        }
        .padding(12)
        .studioCard(radius: StudioMetrics.radiusCard, fill: StudioTheme.amber.opacity(scheme == .dark ? 0.08 : 0.1))
        .onAppear { limit = room.budget.limit == 0 ? 0 : room.budget.limit + 20 }
    }

    private func decide(_ approve: Bool) {
        deciding = true
        let budgetLimit = approve && isBudget ? limit : nil
        Task {
            await store.decide(room.id, approval: approval.id, approve: approve, budgetLimit: budgetLimit)
            deciding = false
        }
    }
}
