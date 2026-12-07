import SwiftUI
import AIROOMCore

/// Cards the owner (or the room's end) already decided, newest first. The
/// conversation only shows cards still waiting, so this is where a decision stays visible.
struct CommandApprovalHistory: View {
    let labels: CommandRoomLabels
    let approvals: [CommandApproval]
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, labels.language) }

    private var decided: [CommandApproval] {
        approvals.filter { $0.decision != nil }
            .sorted { ($0.decidedAt ?? $0.requestedAt) > ($1.decidedAt ?? $1.requestedAt) }
    }

    var body: some View {
        if !decided.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(t("核准紀錄", "Approvals")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text("\(decided.count)").font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                }
                .accessibilityElement(children: .combine)
                ForEach(decided) { approval in
                    row(approval)
                }
            }
        }
    }

    private func row(_ approval: CommandApproval) -> some View {
        let decision = labels.decision(approval) ?? ""
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(labels.approvalTitle(approval)).font(.caption).lineLimit(2)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                StudioStatusBadge(text: decision, tint: labels.tint(approval.decision))
            }
            if let at = approval.decidedAt {
                Text(at.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StudioWell(), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
