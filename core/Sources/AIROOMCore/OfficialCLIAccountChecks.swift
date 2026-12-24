import Foundation

/// Before work starts: whether each official CLI is installed and signed in. Only the CLI's
/// own status command (or a sign-in file's presence) is used, never the credentials.
@MainActor
public final class OfficialCLIAccountChecks {
    /// Runs one check; it blocks, so it is called off the main actor.
    public typealias Probe = @Sendable (Executor, NativeSettings) -> OfficialCLIStatus

    private let probe: Probe

    /// Called before `statuses` changes.
    public var onChange: (() -> Void)?
    /// The last result for each CLI; `.checking` while a check runs.
    public private(set) var statuses: [Executor: OfficialCLIStatus] = [:] { willSet { onChange?() } }

    public init(probe: @escaping Probe = { OfficialCLIProbe.check(agent: $0, settings: $1) }) {
        self.probe = probe
    }

    /// Checks one CLI again unless a check is already running for it.
    public func check(_ agent: Executor, settings: NativeSettings) {
        guard statuses[agent] != .checking else { return }
        statuses[agent] = .checking
        let probe = probe
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = probe(agent, settings)
            await self?.record(outcome, for: agent)
        }
    }

    private func record(_ status: OfficialCLIStatus, for agent: Executor) {
        statuses[agent] = status
    }
}
