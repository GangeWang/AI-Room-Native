import Combine
import AIROOMCore

@MainActor
final class AccountQuotaStore: ObservableObject {
    let accounts: AccountQuotas

    init(archiveStore: ArchiveStore, reader: any AccountQuotaReading) {
        accounts = AccountQuotas(state: archiveStore.state, reader: reader)
        accounts.onChange = { [weak self] in self?.objectWillChange.send() }
    }

    var samples: [Executor: AccountQuota] { accounts.samples }
    var refreshing: Set<Executor> { accounts.refreshing }

    func quota(of agent: MemberID) -> AccountQuota? { accounts.quota(of: agent) }
    func refresh(for executor: Executor) { accounts.refresh(for: executor) }

    /// Quota recovery records the sample and also needs its reset time for the waiting project.
    func queryForRecovery(_ executor: Executor, settings: NativeSettings) async -> AccountQuota {
        await accounts.queryForRecovery(executor, settings: settings)
    }
}
