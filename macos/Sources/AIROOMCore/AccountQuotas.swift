import Foundation

/// The latest official quota sample for each program's account, read on request.
@MainActor
public final class AccountQuotas {
    private let state: any SavedStateHolding
    private let reader: any AccountQuotaReading

    /// Called before `samples` or `refreshing` changes.
    public var onChange: (() -> Void)?
    public private(set) var samples: [Executor: AccountQuota] = [:] { willSet { onChange?() } }
    public private(set) var refreshing: Set<Executor> = [] { willSet { onChange?() } }

    public init(state: any SavedStateHolding, reader: any AccountQuotaReading) {
        self.state = state
        self.reader = reader
    }

    private func executor(of agent: MemberID) -> Executor {
        state.archive.members.first { $0.agent == agent }?.executor ?? agent.builtInExecutor ?? .claude
    }

    public func quota(of agent: MemberID) -> AccountQuota? {
        samples[executor(of: agent)]
    }

    public func refresh(for executor: Executor) {
        guard !refreshing.contains(executor) else { return }
        refreshing.insert(executor)
        let settings = state.archive.settings
        Task { [weak self] in
            guard let self else { return }
            let latest = await reader.query(agent: executor, settings: settings)
            // The CLI path can change while a manually requested probe is running.
            if state.archive.settings.configuredPath(for: executor) == settings.configuredPath(for: executor) {
                samples[executor] = latest
            }
            refreshing.remove(executor)
        }
    }

    /// Quota recovery records the sample and also needs its reset time for the waiting project.
    public func queryForRecovery(_ executor: Executor, settings: NativeSettings) async -> AccountQuota {
        let latest = await reader.query(agent: executor, settings: settings)
        samples[executor] = latest
        return latest
    }
}

/// Reads quota samples for waits: whether a member is blocked, and when a wait should be over.
@MainActor
public struct QuotaWaitRecovery {
    public let quotas: AccountQuotas

    public init(quotas: AccountQuotas) { self.quotas = quotas }

    public func blocks(_ member: MemberID) -> Bool {
        QuotaSignal.blocks(quotas.quota(of: member))
    }

    public func recovered(_ wait: FlowQuotaWait, checking member: MemberID, now: Date = .now) -> Bool {
        QuotaSignal.recovered(wait, quota: quotas.quota(of: member), now: now)
    }

    public func reset(for executor: Executor, message: String) -> Date? {
        QuotaSignal.resetHint(message) ?? QuotaSignal.resetAt(quotas.samples[executor])
    }

    public func queryReset(_ executor: Executor, settings: NativeSettings) async -> Date? {
        let latest = await quotas.queryForRecovery(executor, settings: settings)
        return QuotaSignal.resetAt(latest)
    }
}
