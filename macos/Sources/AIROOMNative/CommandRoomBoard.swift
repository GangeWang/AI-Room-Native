import SwiftUI
import AIROOMCore

/// The task board: one card per dispatch, open work first.
struct CommandRoomBoard: View {
    @ObservedObject var store: CommandRoomStore
    let room: CommandRoom
    @State private var expanded: Set<UUID> = []
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, store.language) }

    private var open: [CommandTask] { room.tasks.filter { !$0.status.isFinished } }
    private var finished: [CommandTask] {
        room.tasks.filter(\.status.isFinished).sorted { ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if room.tasks.isEmpty && !room.approvals.contains(where: { $0.decision != nil }) {
                    VStack(spacing: 8) {
                        Image(systemName: "rectangle.stack").font(.title2).foregroundStyle(.secondary)
                        Text(t("還沒有任務", "No tasks yet")).font(.callout.weight(.semibold))
                        Text(t("指揮官派工後，每個任務會在這裡出現一張卡。", "Each task the commander hands out shows up here as a card."))
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).padding(.top, 60)
                } else {
                    section(t("進行中", "Open"), tasks: open)
                    section(t("已結束", "Finished"), tasks: finished)
                    CommandApprovalHistory(labels: store.labels, approvals: room.approvals)
                }
            }
            .padding(14)
        }
    }

    @ViewBuilder private func section(_ title: String, tasks: [CommandTask]) -> some View {
        if !tasks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text("\(tasks.count)").font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                }
                .accessibilityElement(children: .combine)
                ForEach(tasks) { task in
                    CommandTaskCard(store: store, room: room, task: task, expanded: expanded.contains(task.id)) {
                        if expanded.contains(task.id) { expanded.remove(task.id) } else { expanded.insert(task.id) }
                    }
                }
            }
        }
    }
}

struct CommandTaskCard: View {
    @ObservedObject var store: CommandRoomStore
    let room: CommandRoom
    let task: CommandTask
    let expanded: Bool
    var onToggle: () -> Void
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, store.language) }
    private var labels: CommandRoomLabels { store.labels }

    var body: some View {
        let held = store.heldFiles(room.id, task: task.id)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                StudioAvatar(agent: task.member, size: 20, running: task.status == .running)
                Text(store.memberName(task.member)).font(.caption.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 4)
                StudioStatusBadge(text: labels.status(task.status), tint: labels.tint(task.status))
            }
            Text(task.instruction).font(.caption).lineLimit(expanded ? nil : 3)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if !held.isEmpty {
                files(held, icon: "lock.fill", tint: StudioTheme.violet, label: t("持有的鎖", "Holding"))
            } else if !task.declaredFiles.isEmpty && !task.status.isFinished {
                files(task.declaredFiles, icon: "doc", tint: .secondary, label: t("預計改動", "Expects to change"))
            }
            if !task.commits.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "checkmark.seal").foregroundStyle(StudioTheme.moss)
                    Text(task.commits.map { String($0.prefix(7)) }.joined(separator: " "))
                        .font(.caption2.monospaced()).textSelection(.enabled).lineLimit(expanded ? nil : 1)
                }
                .font(.caption2)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(t("已提交 \(task.commits.count) 筆", "\(task.commits.count) commits"))
            }
            if !task.unclaimedChanges.isEmpty {
                // A flag and words, not colour alone.
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(t("沒申請就改了：", "Changed without a claim: ") + task.unclaimedChanges.joined(separator: t("、", ", ")))
                        .lineLimit(expanded ? nil : 2).textSelection(.enabled)
                }
                .font(.caption2)
            }
            if expanded, !task.result.isEmpty {
                Divider()
                RichText(labels.result(task), font: .caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if !task.result.isEmpty || task.instruction.count > 140 {
                Button(expanded ? t("收起", "Less") : t("看完整內容", "More"), action: onToggle)
                    .buttonStyle(.borderless).font(.caption2)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StudioWell(), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func files(_ paths: [String], icon: String, tint: some ShapeStyle, label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(paths.joined(separator: "、")).font(.caption2.monospaced()).lineLimit(expanded ? nil : 2)
                .textSelection(.enabled)
        }
        .font(.caption2)
        .help(label)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label + "：" + paths.joined(separator: ", "))
    }
}
