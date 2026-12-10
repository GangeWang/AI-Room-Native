import Foundation

@MainActor
public final class CommandQuotaWaits {
    private let state: any SavedStateHolding
    private let recovery: QuotaWaitRecovery
    private let notify: @MainActor (String, String) -> Void

    public init(state: any SavedStateHolding, quotas: AccountQuotas, notify: @escaping @MainActor (String, String) -> Void) {
        self.state = state
        recovery = QuotaWaitRecovery(quotas: quotas)
        self.notify = notify
    }

    private func executorOf(_ agent: MemberID) -> Executor {
        archive.members.first { $0.agent == agent }?.executor ?? agent.builtInExecutor ?? .claude
    }
    private var archive: SavedState {
        get { state.archive }
        set { state.archive = newValue }
    }

    private func t(_ zh: String, _ en: String) -> String { archive.settings.language == .english ? en : zh }

    private func executor(of wait: FlowQuotaWait) -> Executor {
        wait.executor ?? executorOf(wait.agent)
    }

    private func matchingWait(for member: MemberID) -> (index: Int, recovered: Bool)? {
        let executor = executorOf(member)
        guard let index = archive.commandQuotaWaits.firstIndex(where: { self.executor(of: $0) == executor }) else { return nil }
        return (index, recovery.recovered(archive.commandQuotaWaits[index], checking: member))
    }

    /// Returns the current quota block without changing waits or writing the archive.
    /// Members on the same executor share an account. The read-only regression
    /// test uses this entry point, and future views can use it for display.
    /// Dispatch and the member-list tool use `refreshAvailability` to clear recovered waits.
    public func unavailable(_ member: MemberID) -> String? {
        blockingReason(for: member, wait: matchingWait(for: member))
    }

    /// Dispatch checks also clear the recovered wait, using the same first match as a lookup.
    public func refreshAvailability(_ member: MemberID) -> String? {
        let wait = matchingWait(for: member)
        if let wait, wait.recovered {
            archive.commandQuotaWaits.remove(at: wait.index)
            state.persist()
        }
        return blockingReason(for: member, wait: wait)
    }

    private func blockingReason(for member: MemberID, wait: (index: Int, recovered: Bool)?) -> String? {
        if let wait, !wait.recovered {
            if let reset = archive.commandQuotaWaits[wait.index].resetAt {
                return t("額度用完了，預計 \(reset.formatted(date: .omitted, time: .shortened)) 恢復。",
                         "Out of quota until about \(reset.formatted(date: .omitted, time: .shortened)).")
            }
            return t("額度用完了，還不知道何時恢復。", "Out of quota; the reset time is not known yet.")
        }
        guard recovery.blocks(member) else { return nil }
        return t("最新的官方額度顯示已經用完。", "The latest official quota sample shows none left.")
    }

    public func record(_ member: MemberID, executor: Executor, message: String) {
        let reset = recovery.reset(for: executor, message: message)
        let wait = FlowQuotaWait(agent: member, stage: t("指揮室", "Command room"), resetAt: reset, message: message, executor: executor)
        archive.commandQuotaWaits.removeAll { self.executor(of: $0) == executor }
        archive.commandQuotaWaits.append(wait)
        state.persist()
        notify(t("\(archive.memberName(member)) 的額度用完了", "\(archive.memberName(member)) is out of quota"),
               t("指揮室裡 TA 的工作先停下，不會自動重送。", "Its command room work stops here; nothing is re-sent by itself."))
        guard reset == nil else { return }
        let settings = archive.settings
        Task { [weak self] in
            guard let self else { return }
            guard let reset = await self.recovery.queryReset(executor, settings: settings),
                  let index = self.archive.commandQuotaWaits.firstIndex(where: { $0.id == wait.id }) else { return }
            self.archive.commandQuotaWaits[index].resetAt = reset
            self.state.persist()
        }
    }
}
