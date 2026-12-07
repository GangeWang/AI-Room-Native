import Foundation
import AIROOMCore

@MainActor
struct QuotaWaitRecovery {
    let quotas: AccountQuotaStore

    func blocks(_ member: MemberID) -> Bool {
        QuotaSignal.blocks(quotas.quota(of: member))
    }

    func recovered(_ wait: FlowQuotaWait, checking member: MemberID, now: Date = .now) -> Bool {
        QuotaSignal.recovered(wait, quota: quotas.quota(of: member), now: now)
    }

    func reset(for executor: Executor, message: String) -> Date? {
        QuotaSignal.resetHint(message) ?? QuotaSignal.resetAt(quotas.samples[executor])
    }

    func queryReset(_ executor: Executor, settings: NativeSettings) async -> Date? {
        let latest = await quotas.queryForRecovery(executor, settings: settings)
        return QuotaSignal.resetAt(latest)
    }
}
