import Foundation
import AIROOMCore

@MainActor
final class ProjectQuotaWaits: FlowQuotaWaiting {
    private let archiveStore: ArchiveStore
    private let quotas: AccountQuotaStore
    private let recovery: QuotaWaitRecovery
    private let status: WorkbenchStatus
    private let notify: @MainActor (String, String) -> Void

    init(archiveStore: ArchiveStore, quotas: AccountQuotaStore, status: WorkbenchStatus,
         notify: @escaping @MainActor (String, String) -> Void) {
        self.archiveStore = archiveStore
        self.quotas = quotas
        recovery = QuotaWaitRecovery(quotas: quotas)
        self.status = status
        self.notify = notify
    }

    private var archive: SavedState {
        get { archiveStore.archive }
        set { archiveStore.archive = newValue }
    }

    private func flowIndex(_ id: UUID) -> Int? { archive.projectFlows.firstIndex { $0.id == id } }
    private func memberName(_ agent: MemberID) -> String { archive.memberName(agent) }
    private func executor(of agent: MemberID) -> Executor { archiveStore.executor(of: agent) }
    private func t(_ key: String) -> String { status.text(key, language: archive.settings.language) }
    private func persist() { archiveStore.persist() }

    func clear(_ id: UUID, refreshingAccounts: Bool = false) {
        guard let index = flowIndex(id) else { return }
        if refreshingAccounts {
            let executors = Set(archive.projectFlows[index].quotaWaits.map { executor(of: $0.agent) })
            for executor in executors { quotas.refresh(for: executor) }
        }
        archive.projectFlows[index].quotaWaits = []
    }

    /// Members who get no new task: out of quota (a wait not yet recovered, or a fresh sample at 100%).
    func unavailableMembers(_ id: UUID) -> Set<MemberID> {
        guard let index = flowIndex(id) else { return [] }
        let waits = archive.projectFlows[index].quotaWaits
        // Members on the same program share its account, so one member's wait holds them all.
        let waiting = Set(waits.filter { !$0.ready }.map { executor(of: $0.agent) })
        var out = Set(waits.filter { !$0.ready }.map(\.agent))
        out.formUnion(archive.projectFlows[index].members.filter { waiting.contains(executor(of: $0)) })
        for agent in archive.projectFlows[index].members where !out.contains(agent) && recovery.blocks(agent) {
            if !waits.contains(where: { $0.agent == agent }) {
                recordWait(id, agent: agent, stage: t("派新任務前"), message: t("最新的官方額度顯示已用完，沒有派新任務給 TA。"))
            }
            out.insert(agent)
        }
        return out
    }

    func recordWait(_ id: UUID, agent: MemberID, stage: String, message: String) {
        guard let index = flowIndex(id) else { return }
        let executor = executor(of: agent)
        let reset = recovery.reset(for: executor, message: message)
        let wait = FlowQuotaWait(agent: agent, stage: stage, resetAt: reset, message: message)
        archive.projectFlows[index].quotaWaits.removeAll { $0.agent == agent }
        archive.projectFlows[index].quotaWaits.append(wait)
        persist()
        notify(t("\(memberName(agent)) 的額度用完了"), t("專案「\(archive.projectFlows[index].title)」：TA 的工作先等著，不會自動重送。"))
        guard reset == nil else { return }
        // Ask the official quota when it resets (no prompt is sent).
        let settings = archive.settings
        Task { [weak self] in
            guard let self else { return }
            guard let reset = await self.recovery.queryReset(executor, settings: settings), let f = self.flowIndex(id),
                  let w = self.archive.projectFlows[f].quotaWaits.firstIndex(where: { $0.id == wait.id }) else { return }
            self.archive.projectFlows[f].quotaWaits[w].resetAt = reset
            self.persist()
        }
    }

    /// Tells the owner when a member's quota should be back; the work still waits for 接著做.
    func tick(now: Date = .now) {
        var changed = false
        for f in archive.projectFlows.indices {
            for w in archive.projectFlows[f].quotaWaits.indices where !archive.projectFlows[f].quotaWaits[w].ready {
                let wait = archive.projectFlows[f].quotaWaits[w]
                guard recovery.recovered(wait, checking: wait.agent, now: now) else { continue }
                archive.projectFlows[f].quotaWaits[w].ready = true
                changed = true
                notify(t("\(memberName(wait.agent)) 的額度應該恢復了"),
                       t("專案「\(archive.projectFlows[f].title)」：按「接著做」繼續，不會自動重送。"))
            }
        }
        if changed { persist() }
    }
}
