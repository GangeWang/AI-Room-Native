import Foundation

/// Member defaults reach every CLI call.
@MainActor
public enum MemberDefaults {
    public static func apply(_ state: SavedState, to runner: any CLIRunning) {
        for member in state.members {
            runner.setDefaults(member.agent, executorName: member.executorName, model: member.defaultModel, effort: member.defaultEffort)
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
public enum QuitConfirmation {
    public enum Reason: Equatable, Sendable {
        case memoryOnly
        /// Editing and further saves are allowed, but the last write failed.
        case saveFailed
        /// A restore question pauses editing. Earlier in-memory edits can still be lost.
        case restoreQuestion
    }

    public static func reason(storage: StorageStatus, restoreQuestionPending: Bool) -> Reason? {
        switch storage {
        case .memoryOnly: return .memoryOnly
        case .unavailable where restoreQuestionPending: return .restoreQuestion
        case .saved, .unavailable: return nil
        }
    }
}

/// Only hosts which expose an attachment warning need to rescan receipts.
@MainActor
protocol AttachmentRepairTracking: AnyObject {
    var pendingAttachmentRepair: AttachmentRepairs? { get }
    func refreshAttachmentRepair(using store: LocalStateStore)
}

extension SavedStateHolding {
    /// Call after publication and in-memory adoption. The store's lock has
    /// been released, so a synchronous observer can safely inspect the files.
    func afterMaterialTransaction(rollbackFailed: Bool = false) {
        guard let observer = self as? any AttachmentRepairTracking,
              rollbackFailed || observer.pendingAttachmentRepair?.local != false,
              let persistence else { return }
        observer.refreshAttachmentRepair(using: persistence)
    }
}

/// The saved state in memory and its encrypted file: loading, saving, and what a change
/// to members or released files must reach at once.
@MainActor
public final class ArchiveState: SavedStateHolding, AttachmentRepairTracking {
    private let changes = WillChangeObservers()

    /// Retain the returned subscription to receive changes before archive or storage updates.
    public func observeWillChange(_ body: @escaping () -> Void) -> WillChangeSubscription {
        changes.observe(body)
    }

    /// Called after the members change (and once a loaded state is accepted).
    public var onMembersChange: ((SavedState) -> Void)?

    public var archive = SavedState() {
        willSet { changes.send() }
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
        willSet { changes.send() }
        didSet { if storageAvailable { memoryOnly = false } }
    }
    /// True after the owner cancels replacing an unreadable state: edits stay in memory and
    /// are never written, so the unreadable file and its copy stay as they are.
    public var memoryOnly = false { willSet { changes.send() } }
    /// Whether the archive may be changed in memory; writing still needs `storageAvailable`.
    public var canEdit: Bool { storage.canEdit }
    /// The two flags above as one value.
    public var storage: StorageStatus {
        if storageAvailable { return .saved }
        return memoryOnly ? .memoryOnly : .unavailable
    }
    public let persistence: LocalStateStore?
    /// Nil means inspection failed. Do not report a clean archive in that case.
    package private(set) var pendingAttachmentRepair: AttachmentRepairs? = AttachmentRepairs() {
        willSet { if newValue != pendingAttachmentRepair { changes.send() } }
    }

    private var checkingRepairs = false

    func refreshAttachmentRepair(using store: LocalStateStore) {
        guard !checkingRepairs else { return }
        checkingRepairs = true
        defer { checkingRepairs = false }
        pendingAttachmentRepair = try? store.pendingAttachmentRepairs(waiting: false)
    }
    /// Independent of write eligibility. Only a successful write of the live
    /// archive (or accepting a new archive) makes it safe to forget this failure.
    public private(set) var lastSaveFailed = false {
        willSet { if newValue != lastSaveFailed { changes.send() } }
    }
    /// A later confirmed write may fail while an earlier edit is waiting.
    /// Completing the older edit cannot then clear the newer failure.
    private var latestWrite = UUID()
    var writesPending: Bool { persistence?.writes.isBusy == true }

    package func quitReason(restoreQuestionPending: Bool) -> QuitConfirmation.Reason? {
        if let reason = QuitConfirmation.reason(storage: storage, restoreQuestionPending: restoreQuestionPending) {
            return reason
        }
        return lastSaveFailed || writesPending ? .saveFailed : nil
    }

    /// One write per quit request. A failed timer save already copied the draft
    /// into the live archive, so retry it even without another keystroke.
    package func saveBeforeQuit(_ drafts: ChatDraftBook, commandsPending: Bool = false, retryFailure: Bool = true) {
        guard storageAvailable, drafts.flushPending() || commandsPending || (retryFailure && lastSaveFailed) else { return }
        // After a successful load the live archive may be the only readable copy.
        // Use the ordinary write path. Quit confirmation handles a failed attempt.
        enqueueSave(verifying: false, reportFailure: false)
    }

    /// Backup, export and restore must see a damaged primary before any forced write.
    func saveBeforeCopy() {
        enqueueSave(verifying: true)
    }

    /// The attached host must execute through the same instance that records usage.
    package let runner: any CLIRunning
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
            let pending = persistence.map { try? $0.pendingAttachmentRepairs() } ?? AttachmentRepairs()
            await MainActor.run {
                self.pendingAttachmentRepair = pending
                didLoad(result)
            }
        }
    }

    public func acceptLoadedState(_ loaded: SavedState) {
        archive = loaded
        lastSaveFailed = false
        applyMembers()
        storageAvailable = true
    }

    public func persist() { enqueueSave(verifying: false) }

    private func enqueueSave(verifying: Bool, reportFailure: Bool = true) {
        guard storage.canPersist, let persistence else { return }
        let snapshot = archive, revision = UUID()
        latestWrite = revision
        persistence.writes.submit { [self] in
            guard storage.canPersist else { throw CocoaError(.fileWriteNoPermission) }
            try persistence.save(snapshot, waiting: false, verifying: verifying)
            if latestWrite == revision { lastSaveFailed = false }
        } onFailure: { [self] error in
            // A backup between this failure and a later queued edit must
            // rescue the snapshot it saw, not copy the stale disk revision.
            lastSaveFailed = true
            if reportFailure { report(error, snapshot.settings.language) }
        }
    }

    public func persistConfirmed() -> Bool {
        guard storage.canPersist, persistence != nil else { return false }
        do {
            try saveArchive()
            return true
        } catch {
            report(error, archive.settings.language)
            return false
        }
    }

    public func saveArchive(_ state: SavedState? = nil) throws {
        guard storage.canPersist, let persistence else { throw CocoaError(.fileWriteNoPermission) }
        // A transaction can write a candidate before adopting it. A rejected
        // candidate is not a failed save of the current edits.
        if let state {
            try persistence.saveCandidate(state)
            return
        }
        latestWrite = UUID()
        do {
            try persistence.saveCandidate(archive)
            lastSaveFailed = false
        } catch {
            lastSaveFailed = true
            throw error
        }
    }

    public func card(_ agent: MemberID) -> MemberCard? { archive.members.first { $0.agent == agent } }

    public var enabledMemberIDs: [MemberID] { archive.members.filter(\.enabled).map(\.agent) }

    public func executor(of agent: MemberID) -> Executor { archive.executor(of: agent) }

    public func openTopicIndex(for agent: MemberID) -> Int? { archive.openTopicIndex(for: agent) }
}
