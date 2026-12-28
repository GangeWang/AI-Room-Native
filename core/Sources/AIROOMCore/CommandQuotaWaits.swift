import Foundation

@MainActor
public final class CommandQuotaWaits: SavedStateBacked {
    let state: any SavedStateHolding
    private let recovery: QuotaWaitRecovery
    private let notify: @MainActor (CommandNotice) -> Void

    public init(state: any SavedStateHolding, quotas: AccountQuotas, notify: @escaping @MainActor (CommandNotice) -> Void) {
        self.state = state
        recovery = QuotaWaitRecovery(quotas: quotas)
        self.notify = notify
    }

    private func line(_ text: CommandLogText, _ details: String...) -> String {
        text.text(details, english: archive.settings.language == .english)
    }

    private func executor(of wait: FlowQuotaWait) -> Executor {
        wait.executor ?? executor(of: wait.agent)
    }

    private func matchingWait(for member: MemberID) -> (index: Int, recovered: Bool)? {
        let executor = executor(of: member)
        // Two unknown program names do not imply a shared account.
        guard executor != .unavailable else { return nil }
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
                return line(.quotaUntil, reset.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: Calendar.current.timeZone)))
            }
            return line(.quotaUnknown)
        }
        guard recovery.blocks(member) else { return nil }
        return line(.quotaSampleEmpty)
    }

    public func record(_ member: MemberID, executor: Executor, message: String) {
        guard executor != .unavailable else { return }
        let reset = recovery.reset(for: executor, message: message)
        let wait = FlowQuotaWait(agent: member, stage: AppName.commandRoom.text(in: archive.settings.language), resetAt: reset, message: message, executor: executor)
        archive.commandQuotaWaits.removeAll { self.executor(of: $0) == executor }
        archive.commandQuotaWaits.append(wait)
        state.persist()
        notify(CommandNotice(kind: .quotaExhausted(member: archive.memberName(member)), language: archive.settings.language))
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
