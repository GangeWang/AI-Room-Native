import AIROOMCore

/// Everything whose change can show on a page. The engines each have one slot
/// for a listener; here all of them lead to the same place.
@MainActor
struct HostWatch {
    private let stop: @MainActor () -> Void

    init(_ host: WorkstationHost, changed: @escaping @MainActor () -> Void) {
        stop = host.observeWillChange { changed() }
        host.quotas.onChange = { changed() }
        host.cliAccounts.onChange = { changed() }
        host.modelCatalogs.onChange = { changed() }
        host.live.onChange = { changed() }
        host.commands.onChange = { changed() }
        host.memberLife.onProposingChange = { _ in changed() }
        host.desk.engine.onDeskWillChange = { changed() }
        host.projectFlow.onLeadRulingsChange = { _ in changed() }
    }

    func cancel() { stop() }
}
