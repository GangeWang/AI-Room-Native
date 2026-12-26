import Foundation

@MainActor
public protocol StoppableWork: AnyObject {
    var isRunning: Bool { get }
    func stop()
}

public enum Workstation {
    @MainActor public static func stopAll(desk: any StoppableWork, lounge: any StoppableWork,
                                         roundtable: any StoppableWork, legacy: any StoppableWork,
                                         project: any StoppableWork, live: any StoppableWork,
                                         finishCommands: () -> Void) {
        // Evaluate the next flag only after earlier cancellations have taken effect.
        for work in [desk, lounge, roundtable, legacy, project, live] where work.isRunning {
            work.stop()
        }
        // Pending command starts, completions and saves need flushing even between calls.
        finishCommands()
    }

    public static func canRestore(loaded: Bool, hasStore: Bool, running: Bool,
                                  obsShowInProgress: Bool, proposingMemory: Bool) -> Bool {
        loaded && hasStore && !running && !obsShowInProgress && !proposingMemory
    }

    public static func usage(_ executor: Executor, day: String?, in archive: SavedState) -> CallUsage {
        archive.members.filter { $0.executor == executor }
            .map { archive.calls.usage($0.agent, day: day) }.reduce(CallUsage(), +)
    }

    public static func releasedFiles(_ files: [ReleasedFile], updating file: WithheldFile,
                                     in folder: String, released: Bool) -> [ReleasedFile]? {
        guard file.reason.releasable, let digest = file.digest else { return nil }
        var result = files.filter { $0.digest != digest }
        if released { result.append(ReleasedFile(folder: folder, path: file.path, digest: digest)) }
        return result
    }

    public struct Attention {
        private let eligible: [AttentionItem]
        private let dismissed: [String: String]
        public let visible: [AttentionItem]
        public var ignoredCount: Int { eligible.count - visible.count }

        public init(state: SavedState, cli: [Executor: OfficialCLIStatus], ruling: [UUID: MemberID], projectRunning: Bool = true) {
            self.init(items: AttentionBuilder.items(state: state, cli: cli, projectRunning: projectRunning),
                      dismissed: state.attentionDismissals, ruling: ruling)
        }

        init(items: [AttentionItem], dismissed: [String: String], ruling: [UUID: MemberID]) {
            let pending = Set(ruling.keys.map { "flow-dispute-\($0)" })
            eligible = items.filter { !pending.contains($0.id) }
            self.dismissed = dismissed
            visible = AttentionBuilder.visible(eligible, dismissed: dismissed)
        }

        public func dismissing(_ item: AttentionItem) -> [String: String] {
            AttentionBuilder.dismissing(item, among: eligible, dismissed: dismissed)
        }

        /// Recompute eligible reminders when the user acts, even if the displayed list is older.
        @MainActor
        package static func ignore(_ item: AttentionItem, in state: any SavedStateHolding,
                                   cli: [Executor: OfficialCLIStatus], ruling: [UUID: MemberID]) {
            guard state.canEdit else { return }
            // What was ignored stays ignored while a running project hides it.
            let current = Attention(state: state.archive, cli: cli, ruling: ruling, projectRunning: false)
            state.archive.attentionDismissals = current.dismissing(item)
            state.persist()
        }

        @MainActor
        package static func showIgnored(in state: any SavedStateHolding) {
            guard state.canEdit else { return }
            state.archive.attentionDismissals = [:]
            state.persist()
        }
    }
}
