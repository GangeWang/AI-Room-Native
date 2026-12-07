import Combine
import AIROOMCore

@MainActor
final class AccountQuotaStore: ObservableObject {
    @Published private(set) var samples: [Executor: AccountQuota] = [:]
    @Published private(set) var refreshing: Set<Executor> = []

    private let archiveStore: ArchiveStore
    private let reader: any AccountQuotaReading

    init(archiveStore: ArchiveStore, reader: any AccountQuotaReading) {
        self.archiveStore = archiveStore
        self.reader = reader
    }

    func quota(of agent: MemberID) -> AccountQuota? {
        samples[archiveStore.executor(of: agent)]
    }

    func refresh(for executor: Executor) {
        guard !refreshing.contains(executor) else { return }
        refreshing.insert(executor)
        let settings = archiveStore.archive.settings
        Task { [weak self] in
            guard let self else { return }
            let latest = await reader.query(agent: executor, settings: settings)
            // The CLI path can change while a manually requested probe is running.
            if archiveStore.archive.settings.configuredPath(for: executor) == settings.configuredPath(for: executor) {
                samples[executor] = latest
            }
            refreshing.remove(executor)
        }
    }

    /// Quota recovery records the sample and also needs its reset time for the waiting project.
    func queryForRecovery(_ executor: Executor, settings: NativeSettings) async -> AccountQuota {
        let latest = await reader.query(agent: executor, settings: settings)
        samples[executor] = latest
        return latest
    }
}
