import Foundation

/// Member defaults reach every CLI call.
@MainActor
public enum MemberDefaults {
    public static func apply(_ state: SavedState, to runner: any CLIRunning) {
        for member in state.members {
            runner.setDefaults(member.agent, executor: member.executor, model: member.defaultModel, effort: member.defaultEffort)
        }
    }
}

/// Where a change to the owner's data goes now. The app draws its buttons and the
/// toolbar lock for these three.
public enum StorageStatus: Equatable, Sendable {
    /// Changes are saved to the encrypted file.
    case saved
    /// The file cannot be written (or must stay as it is); changes last until the app quits.
    case memoryOnly
    /// Nothing can be changed: no state has been accepted, or a restore question is waiting.
    case unavailable

    package var canEdit: Bool { self != .unavailable }
    /// A write still requires a store and can fail at the file system.
    package var canPersist: Bool { self == .saved }
}

/// Why ending this session needs the owner's confirmation.
package enum QuitConfirmation {
    package enum Reason: Equatable, Sendable {
        case memoryOnly
        /// A restore question pauses editing. Earlier in-memory edits can still be lost.
        case restoreQuestion
    }

    package static func reason(storage: StorageStatus, restoreQuestionPending: Bool) -> Reason? {
        switch storage {
        case .memoryOnly: return .memoryOnly
        case .unavailable where restoreQuestionPending: return .restoreQuestion
        case .saved, .unavailable: return nil
        }
    }
}

/// The saved state in memory and its encrypted file: loading, saving, and what a change
/// to members or released files must reach at once.
@MainActor
public final class ArchiveState: SavedStateHolding {
    /// Single callback retained for existing clients. Package observers register independently.
    public var onWillChange: (() -> Void)?

    private let changes = WillChangeObservers()

    /// Retain the returned subscription to receive changes before archive or storage updates.
    package func observeWillChange(_ body: @escaping () -> Void) -> WillChangeSubscription {
        changes.observe(body)
    }

    /// Called after the members change (and once a loaded state is accepted).
    public var onMembersChange: ((SavedState) -> Void)?

    public var archive = SavedState() {
        willSet { changes.send(legacy: onWillChange) }
        didSet {
            if archive.members != oldValue.members { applyMembers() }
            if archive.settings.releasedFiles != oldValue.settings.releasedFiles {
                ReleasedFiles.shared.replace(with: Set(archive.settings.releasedFiles.map(\.digest)))
            }
        }
    }
    /// False until a state is loaded, and whenever writing must stop (an unreadable file, a restore).
    /// Becoming true ends memory-only editing.
    public var storageAvailable = false {
        willSet { changes.send(legacy: onWillChange) }
        didSet { if storageAvailable { memoryOnly = false } }
    }
    /// True after the owner cancels replacing an unreadable state: edits stay in memory and
    /// are never written, so the unreadable file and its copy stay as they are.
    public var memoryOnly = false { willSet { changes.send(legacy: onWillChange) } }
    /// Whether the archive may be changed in memory; writing still needs `storageAvailable`.
    public var canEdit: Bool { storage.canEdit }
    /// The two flags above as one value.
    public var storage: StorageStatus {
        if storageAvailable { return .saved }
        return memoryOnly ? .memoryOnly : .unavailable
    }
    public let persistence: LocalStateStore?
    private let runner: any CLIRunning
    /// A write failure and the preference in effect when it happened.
    private let report: @MainActor (any Error, InterfaceLanguage) -> Void

    public init(persistence: LocalStateStore?, runner: any CLIRunning, report: @escaping @MainActor (any Error, InterfaceLanguage) -> Void = { _, _ in }) {
        self.persistence = persistence
        self.runner = runner
        self.report = report
    }

    /// The runner may outlive the attached host. Check its lifetime on the main actor,
    /// including callbacks that were already queued when the host went away.
    package func installCallObserver<Owner: AnyObject & Sendable>(
        whileAlive owner: Owner, now: @escaping @MainActor () -> Date = { .now }
    ) {
        runner.observer = { [weak self, weak owner] agent, event in
            Task { @MainActor [weak self, weak owner] in
                guard let self, owner != nil else { return }
                archive.calls.record(event, agent: agent, day: LocalAutomation.dayKey(now()))
            }
        }
    }

    private func applyMembers() {
        MemberDefaults.apply(archive, to: runner)
        onMembersChange?(archive)
    }

    public func loadInBackground(_ didLoad: @escaping @MainActor @Sendable (Result<SavedState, Error>) -> Void) {
        // Decrypting can block on a Keychain prompt; keep the window responsive.
        let persistence = persistence
        Task.detached(priority: .userInitiated) {
            let result: Result<SavedState, Error> = persistence.map { store in Result { try store.load() } }
                ?? .failure(WorkspaceError.missing("Application Support/AIROOMNative"))
            await didLoad(result)
        }
    }

    public func acceptLoadedState(_ loaded: SavedState) {
        archive = loaded
        applyMembers()
        storageAvailable = true
    }

    public func persist() {
        guard storage.canPersist, persistence != nil else { return }
        do { try saveArchive() }
        catch {
            report(error, archive.settings.language)
        }
    }

    public func saveArchive(_ state: SavedState? = nil) throws {
        guard storage.canPersist, let persistence else { throw CocoaError(.fileWriteNoPermission) }
        try persistence.save(state ?? archive)
    }

    public func card(_ agent: MemberID) -> MemberCard? { archive.members.first { $0.agent == agent } }

    public var enabledMemberIDs: [MemberID] { archive.members.filter(\.enabled).map(\.agent) }

    public func executor(of agent: MemberID) -> Executor { archive.executor(of: agent) }

    public func openTopicIndex(for agent: MemberID) -> Int? { archive.openTopicIndex(for: agent) }
}
