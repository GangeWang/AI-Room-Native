import AIROOMFiles
import Foundation

/// Personal folders are edited in place. Other folders are edited in a per-topic
/// copy and written back only on request.
public final class DeskWorkspace {
    public let root: URL
    public let staging: WorkspaceStaging
    private let copies: WorkspaceCopies
    /// A storage operation needs the current location and last turn, not
    /// the conversation archive, history, prompts or attachment data.
    struct RecycleOwner {
        let id: UUID
        let agent: MemberID
        let workFolder: String
        let lastMessage: UUID?
    }

    private let trashSnapshot: (URL) throws -> URL
    #if os(Windows)
    /// Resolve once, before the first of a copy and its undo point moves.
    var prepareRecycle: ((RecycleOwner, Bool) -> (URL) throws -> URL)?
    #endif
    private let checkTrash: ((URL) throws -> Void)?
    private var runningPersonalRounds: Set<UUID> = []

    private func moveFor(_ owner: RecycleOwner?, explicitDiscard: Bool = false) -> (URL) throws -> URL {
        #if os(Windows)
        if let owner, let prepareRecycle { return prepareRecycle(owner, explicitDiscard) }
        #endif
        return trashSnapshot
    }

    public struct DiscardResult: Equatable, Sendable {
        public let trashedSnapshots: [URL]
        public let remainingSnapshots: [URL]
        /// Empty siblings with a reservation but no recorded file identity.
        public internal(set) var retainedPreparations: [URL] = []
        #if os(Windows)
        /// A move the shell could not verify is reported, never listed as retained.
        package var refusals: [URL: RecycleFailure] = [:]
        #endif

        var hasReport: Bool {
            #if os(Windows)
            if !refusals.isEmpty { return true }
            #endif
            return !trashedSnapshots.isEmpty || !remainingSnapshots.isEmpty || !retainedPreparations.isEmpty
        }
    }

    public struct RecoveryNotice: Equatable {
        public enum Action: Equatable { case recover, inspectLegacyWriteBack, inspectLegacyUndo, inspectUnavailable }
        public let journal: URL
        public let action: Action
        fileprivate let revision: DeskRecovery.JournalRevision?
        public var canFinishManually: Bool { action != .recover && revision != nil }
    }

    public convenience init(root: URL) throws {
        #if os(Windows)
        let bin = SystemTrash()
        try self.init(root: root, copies: WorkspaceCopies(), checkTrash: bin.checkForRecycle, trashSnapshot: bin.move)
        #else
        try self.init(root: root, trashSnapshot: SystemTrash().move)
        #endif
    }

    /// A host may provide its own reversible move. Return the destination only after success.
    public convenience init(root: URL, trashSnapshot: @escaping (URL) throws -> URL) throws {
        try self.init(root: root, copies: WorkspaceCopies(), trashSnapshot: trashSnapshot)
    }

    init(root: URL, copies: WorkspaceCopies, checkTrash: ((URL) throws -> Void)? = nil,
         trashSnapshot: @escaping (URL) throws -> URL) throws {
        self.root = root.standardizedFileURL
        self.checkTrash = checkTrash
        self.trashSnapshot = trashSnapshot
        try Self.requirePrivateDirectory(self.root)
        try Self.requirePrivateDirectory(self.root.appendingPathComponent("copies", isDirectory: true))
        try copies.create(self.root, privateRoot: true)
        let managed = try copies.managingPrivateCopies(under: self.root, containers: ["copies", "rounds"])
        #if os(Windows)
        self.copies = managed.keepingFileDates()
        #else
        self.copies = managed
        #endif
        staging = try WorkspaceStaging(storage: self.root.appendingPathComponent("copies", isDirectory: true), copies: managed, shortNames: true)
    }

    public func personalFolder(_ agent: MemberID) throws -> URL {
        // An imported member id must not lead elsewhere through a Windows separator or device.
        guard PathRules.current == .posix || PathRules.windows.isPlainName(agent.handle) else { throw WorkspaceError.unsafeFile(agent.handle) }
        let members = root.appendingPathComponent("members", isDirectory: true)
        let member = members.appendingPathComponent(agent.handle, isDirectory: true)
        let folder = member.appendingPathComponent("home", isDirectory: true)
        for directory in [root, members, member, folder] { try Self.requirePrivateDirectory(directory) }
        try copies.create(folder)
        return folder
    }

    /// The user can select a project living below a junction. Inside our own
    /// private storage, however, each existing container must be a real folder.
    /// Check parents before children. A missing path may be created or recovered.
    private static func requirePrivateDirectory(_ directory: URL) throws {
        #if os(Windows)
        if let entry = try TransactionFiles().entry(at: directory), entry.kind != .directory {
            throw WorkspaceError.unsafeFile(directory.path)
        }
        #endif
    }

    private func checkTopicPaths(_ topic: UUID) throws {
        #if os(Windows)
        let stage = try WorkspacePaths.resolve(staging.storage, topic)
        let round = try WorkspacePaths.resolve(root.appendingPathComponent("rounds", isDirectory: true), topic)
        let written = round.appendingPathComponent("written", isDirectory: true)
        for directory in [root, stage.deletingLastPathComponent(), stage,
                          staging.workingDirectory(topic), staging.baselineDirectory(topic),
                          round.deletingLastPathComponent(), round, written,
                          round.appendingPathComponent("work", isDirectory: true),
                          round.appendingPathComponent("baseline", isDirectory: true),
                          round.appendingPathComponent("personal-after", isDirectory: true)] {
            try Self.requirePrivateDirectory(directory)
        }
        for file in [stage.appendingPathComponent("write-back.json"), round.appendingPathComponent("undo.json"),
                     written.appendingPathComponent("paths.json"), round.appendingPathComponent("written-paths.json")] {
            if let entry = try TransactionFiles().entry(at: file), entry.kind == .other {
                throw WorkspaceError.unsafeFile(file.path)
            }
        }
        #endif
    }

    func existingCopy(topic: UUID) throws -> URL? {
        try checkTopicPaths(topic)
        let work = staging.workingDirectory(topic)
        return copies.exists(work) ? work : nil
    }

    public func hasCopy(topic: UUID) -> Bool { (try? existingCopy(topic: topic)) != nil }

    func preview(topic: UUID, file: String) throws -> (before: String, after: String) {
        try checkTopicPaths(topic)
        return try staging.preview(id: topic, file: file)
    }

    public func hasCompleteCopy(topic: UUID) -> Bool {
        (try? checkTopicPaths(topic)) != nil && staging.isComplete(topic)
    }

    public func workingFolder(topic: UUID, agent: MemberID, original: String) throws -> URL {
        guard !original.isEmpty else { return try personalFolder(agent) }
        try checkTopicPaths(topic)
        if staging.isComplete(topic) { return staging.workingDirectory(topic) }
        #if os(Windows)
        // A partial discard may already have moved the copy aside. Even a
        // direct rebuild (before beginRound) must not revive its undo point.
        return try staging.prepareChecked(id: topic, source: URL(fileURLWithPath: original), beforeReplacing: {
            let round = roundDirectory(topic)
            if isRegularDirectory(round.appendingPathComponent("baseline")) {
                try checkJournal(topic)
                try retainRound(round)
            }
        })
        #else
        return try staging.prepare(id: topic, source: URL(fileURLWithPath: original))
        #endif
    }

    /// Empty only when the topic has no copy at all. A copy that lacks one of its folders cannot be compared, so it throws.
    public func changes(topic: UUID) throws -> [FileChange] {
        try checkTopicPaths(topic)
        guard exists(staging.stageDirectory(topic)) else { return [] }
        try staging.requireFinished(topic)
        return try WorkspaceStaging.compare(staging.inventory(staging.baselineDirectory(topic)),
                                            staging.inventory(staging.workingDirectory(topic)), checkPermissions: true)
    }

    func roundDirectory(_ topic: UUID) -> URL {
        WorkspacePaths.folder(root.appendingPathComponent("rounds", isDirectory: true), topic)
    }

    private func undoReceipt(_ topic: UUID) -> URL {
        #if os(Windows)
        // If renaming the containing folder later fails, the existing
        // inactive marker also makes this receipt discoverable for retry.
        roundDirectory(topic).appendingPathComponent("retained")
        #else
        roundDirectory(topic).appendingPathComponent("undone.json")
        #endif
    }

    private func retainedRound(_ topic: UUID) -> URL {
        let round = roundDirectory(topic)
        var name = "retained-\(topic)-\(UUID())"
        #if os(Windows)
        if WorkspacePaths.short(round.lastPathComponent) {
            name = "keep-\(round.lastPathComponent)-\(UUID().uuidString.suffix(12))"
        }
        #endif
        return round.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)
    }

    private func exists(_ url: URL) -> Bool { copies.exists(url) }

    public func recoveryJournal(topic: UUID) -> URL? {
        guard (try? checkTopicPaths(topic)) != nil else { return nil }
        return existingJournal(topic)
    }

    private func existingJournal(_ topic: UUID) -> URL? {
        [roundDirectory(topic).appendingPathComponent("undo.json"),
         staging.stageDirectory(topic).appendingPathComponent("write-back.json")].first(where: exists)
    }

    public func recoveryNotice(topic: UUID, agent: MemberID, original: String) -> RecoveryNotice? {
        guard let journal = recoveryJournal(topic: topic) else { return nil }
        guard let snapshot = try? DeskRecovery.journalSnapshot(journal) else {
            return RecoveryNotice(journal: journal, action: .inspectUnavailable, revision: nil)
        }
        let transaction = try? recovery(for: journal, topic: topic, agent: agent, original: original)
        return RecoveryNotice(journal: journal, action: transaction?.availableAction(snapshot.data) ?? .inspectUnavailable,
                              revision: snapshot.revision)
    }

    private func checkJournal(_ topic: UUID) throws {
        try checkTopicPaths(topic)
        if let journal = existingJournal(topic) { throw WorkspaceError.recoveryRequired(journal.path) }
    }

    public func recover(topic: UUID, agent: MemberID, original: String) throws -> DiscardResult {
        try recover(topic: topic, agent: agent, original: original, owner: nil)
    }

    func recover(topic: UUID, agent: MemberID, original: String, owner: RecycleOwner?) throws -> DiscardResult {
        guard let journal = recoveryJournal(topic: topic) else { throw WorkspaceError.invalidPhase }
        let recovery = try recovery(for: journal, topic: topic, agent: agent, original: original)
        return try recovery.recover(trash: moveFor(owner))
    }

    public func finishManualRecovery(topic: UUID, agent: MemberID, original: String,
                                     notice: RecoveryNotice) throws -> DiscardResult {
        try finishManualRecovery(topic: topic, agent: agent, original: original, notice: notice, owner: nil)
    }

    func finishManualRecovery(topic: UUID, agent: MemberID, original: String,
                              notice: RecoveryNotice, owner: RecycleOwner?) throws -> DiscardResult {
        guard notice.canFinishManually, let revision = notice.revision, !runningPersonalRounds.contains(topic) else {
            throw WorkspaceError.invalidPhase
        }
        try checkTopicPaths(topic)
        guard let current = recoveryNotice(topic: topic, agent: agent, original: original) else {
            return DiscardResult(trashedSnapshots: [], remainingSnapshots: [])
        }
        guard current == notice else { throw WorkspaceError.recoveryRequired(current.journal.path) }

        let directory = current.journal.deletingLastPathComponent()
        let isWriteBack = current.journal.lastPathComponent == "write-back.json"
        try requirePrivateRecoveryDirectory(directory, under: isWriteBack ? "copies" : "rounds", topic: topic)

        let stage = staging.stageDirectory(topic)
        var incompleteStage: URL?
        if !original.isEmpty, exists(stage),
           isWriteBack || !exists(stage.appendingPathComponent("write-back.json")),
           !hasCompleteCopy(topic: topic) {
            // An incomplete copy cannot start another round. Save it intact so the next round can rebuild from disk.
            try requirePrivateRecoveryDirectory(stage, under: "copies", topic: topic)
            incompleteStage = stage
        }
        if !original.isEmpty {
            let source = URL(fileURLWithPath: original).resolvingSymlinksInPath()
            for folder in [directory, incompleteStage].compactMap({ $0 }) {
                guard !copies.overlaps(source, folder.resolvingSymlinksInPath()) else {
                    throw WorkspaceError.unsafeFile(source.path)
                }
            }
        }
        return try DeskRecovery.archiveManualRecovery(journal: current.journal, revision: revision, incompleteStage: incompleteStage,
                                                      copies: copies, trash: moveFor(owner))
    }

    private func requirePrivateRecoveryDirectory(_ directory: URL, under parent: String, topic: UUID) throws {
        let expected = WorkspacePaths.folder(root.resolvingSymlinksInPath().appendingPathComponent(parent), topic)
        guard isRegularDirectory(directory), directory.resolvingSymlinksInPath().path == expected.path else {
            throw WorkspaceError.unsafeFile(directory.path)
        }
    }

    private func isRegularDirectory(_ directory: URL) -> Bool {
        (try? copies.snapshots.isPlainDirectory(directory)) == true
    }

    private func recovery(for journal: URL, topic: UUID, agent: MemberID?, original: String) throws -> DeskRecovery {
        if original.isEmpty {
            guard let agent, journal.lastPathComponent == "undo.json" else { throw WorkspaceError.unsafeFile(journal.path) }
            return DeskRecovery(folder: try personalFolder(agent), journal: journal, targets: [:], copies: copies)
        }
        let folder = try staging.validatedWriteFolder(URL(fileURLWithPath: original))
        var targets: [DeskRecovery.Target: URL] = [.baseline: staging.baselineDirectory(topic)]
        if journal.lastPathComponent == "write-back.json" {
            targets[.written] = roundDirectory(topic).appendingPathComponent("written", isDirectory: true)
            #if os(Windows)
            targets[.work] = staging.workingDirectory(topic)
            #endif
        } else {
            targets[.work] = staging.workingDirectory(topic)
        }
        return DeskRecovery(folder: folder, journal: journal, targets: targets, copies: copies)
    }

    /// An unrecyclable snapshot can remain at its original path until the
    /// next turn archives it. It must not attach to a rebuilt task copy.
    private func isActive(_ round: URL) throws -> Bool {
        #if os(Windows)
        let marker = round.appendingPathComponent("retained")
        if let entry = try TransactionFiles().entry(at: marker) {
            guard entry.kind == .regular else { throw WorkspaceError.unsafeFile(marker.path) }
            return false
        }
        return true
        #else
        return true
        #endif
    }

    #if os(Windows)
    private func retainRound(_ round: URL) throws {
        if try isActive(round) {
            try TransactionFiles().writeNew(Data(), to: round.appendingPathComponent("retained"))
        }
    }
    #endif

    public func canUndo(topic: UUID) -> Bool {
        let round = roundDirectory(topic)
        guard (try? checkJournal(topic)) != nil, (try? isActive(round)) == true,
              !exists(undoReceipt(topic)),
              !exists(round.appendingPathComponent("applied.json")),
              isRegularDirectory(round.appendingPathComponent("work")) else { return false }
        if isRegularDirectory(round.appendingPathComponent("baseline")) { return hasCompleteCopy(topic: topic) }
        return isRegularDirectory(round.appendingPathComponent("personal-after"))
    }

    /// Keep the previous snapshot if preparation fails. Retain legacy snapshots
    /// with ambiguous write-back information for manual recovery.
    public func beginRound(topic: UUID, agent: MemberID, original: String) throws {
        _ = try beginRound(topic: topic, agent: agent, original: original, commit: {})
    }

    /// Keep the previous undo point until the owner’s request is durable.
    /// A failed commit rolls back the snapshot replacement as well.
    func beginRound(topic: UUID, agent: MemberID, original: String, commit: () throws -> Void) throws -> URL {
        try checkJournal(topic)
        try recoverInterruptedRound(topic: topic, agent: agent, original: original)
        #if os(Windows)
        _ = try WorkspacePaths.resolve(root.appendingPathComponent("rounds", isDirectory: true), topic, reserve: true)
        let work = try workingFolder(topic: topic, agent: agent, original: original)
        #endif
        let round = roundDirectory(topic)
        let parent = round.deletingLastPathComponent()
        // A rebuilt copy must never make snapshots from an older copy eligible again.
        if exists(round), !canUndo(topic: topic) {
            try copies.move(round, to: retainedRound(topic))
        }
        let pending = parent.appendingPathComponent("pending-\(UUID().uuidString)")
        try copies.create(pending)
        defer { try? copies.remove(pending) }
        #if !os(Windows)
        let work = try workingFolder(topic: topic, agent: agent, original: original)
        #endif
        try copies.copy(work, to: pending.appendingPathComponent("work"))
        if !original.isEmpty {
            try copies.copy(staging.baselineDirectory(topic), to: pending.appendingPathComponent("baseline"))
        }
        try WorkspaceStaging.replaceSnapshots([(round, pending)], copies: copies, commit: commit)
        if original.isEmpty { runningPersonalRounds.insert(topic) }
        return work
    }

    /// The completed turn is the reference for a later conflict check on the shared home.
    public func finishRound(topic: UUID, agent: MemberID, original: String) throws {
        guard original.isEmpty else { return }
        defer { runningPersonalRounds.remove(topic) }
        try checkTopicPaths(topic)
        let round = roundDirectory(topic)
        guard try isActive(round), exists(round.appendingPathComponent("work")) else { throw WorkspaceError.invalidPhase }
        try WorkspaceStaging.replaceSnapshots([(round.appendingPathComponent("personal-after"), try personalFolder(agent))], copies: copies)
    }

    /// A fresh DeskWorkspace can complete the snapshot left by a previous process.
    public func recoverInterruptedRound(topic: UUID, agent: MemberID, original: String) throws {
        guard original.isEmpty, !runningPersonalRounds.contains(topic) else { return }
        try checkTopicPaths(topic)
        guard existingJournal(topic) == nil, !exists(undoReceipt(topic)) else { return }
        let round = roundDirectory(topic)
        guard try isActive(round), exists(round.appendingPathComponent("work")), !exists(round.appendingPathComponent("personal-after")),
              !exists(round.appendingPathComponent("baseline")) else { return }
        // The after snapshot may include edits made while AI Room was closed.
        try copies.snapshots.write(Data(), to: round.appendingPathComponent("interrupted-personal"), atomic: true)
        try finishRound(topic: topic, agent: agent, original: original)
    }

    public func interruptedUndoChanges(topic: UUID) throws -> [FileChange]? {
        let round = roundDirectory(topic)
        guard canUndo(topic: topic), exists(round.appendingPathComponent("interrupted-personal")) else { return nil }
        let before = try snapshotFiles(round.appendingPathComponent("work"))
        let after = try snapshotFiles(round.appendingPathComponent("personal-after"))
        return try WorkspaceStaging.compare(before, after, checkPermissions: true)
    }

    @discardableResult
    public func apply(topic: UUID, original: String) throws -> [FileChange] {
        try apply(topic: topic, original: original, review: nil)
    }

    @discardableResult
    func apply(topic: UUID, original: String, review: DeletionReview?) throws -> [FileChange] {
        try checkJournal(topic)
        try staging.requireFinished(topic)
        let round = roundDirectory(topic)
        if exists(round.appendingPathComponent("applied.json")) {
            throw WorkspaceError.recoveryRequired(round.path)
        }
        let work = staging.workingDirectory(topic), baseline = staging.baselineDirectory(topic)
        // Only inspect the owner when a stale empty folder needs disambiguation.
        func destination() throws -> WorkspaceDirectory {
            let folder = try staging.validatedWriteFolder(URL(fileURLWithPath: original))
            return try WorkspaceDirectory(folder, copies: copies)
        }
        let (before, after) = try WorkspaceWriteInputs.read(staging, from: baseline, to: work, destination: destination())
        let changes = try WorkspaceStaging.compare(before, after, checkPermissions: true)
        guard !changes.isEmpty else {
            #if os(Windows)
            if review?.confirming == true { throw WorkspaceError.invalidPhase }
            #endif
            return []
        }
        let requested = changes.map { WorkspaceDirectory.Edit(path: $0.path, before: before[$0.path], after: after[$0.path]) }
        let journal = staging.stageDirectory(topic).appendingPathComponent("write-back.json")
        let transaction = try recovery(for: journal, topic: topic, agent: nil, original: original)
        let versions = try canUndo(topic: topic) ? DeskWrittenVersions(round: round, baseline: baseline, copies: copies) : nil
        #if os(Windows)
        let plan = try DeletionPlan(requested, for: topic, work: work, destination: URL(fileURLWithPath: original).standardizedFileURL,
                                    review: review, copies: copies, previous: versions)
        let edits = plan.writes
        let absent = plan.absent, kept = plan.kept
        #else
        let edits = requested
        let absent: Set<String> = [], kept: Set<String> = []
        #endif
        let record = try transaction.prepare(edits, preservePermissions: true) { installed, folder in
            var next: [DeskRecovery.Target: URL] = [.baseline: work]
            #if os(Windows)
            if !plan.kept.isEmpty {
                // Undo the proposed deletions in both private copies. Never
                // rewrite the owner's protected file or import new user data.
                let retained = folder.appendingPathComponent("retained-work", isDirectory: true)
                try copies.copy(work, to: retained)
                for path in plan.kept {
                    guard let previous = before[path] else { throw WorkspaceError.invalidPhase }
                    let file = retained.appendingPathComponent(path)
                    try copies.create(file.deletingLastPathComponent())
                    try copies.copy(previous, to: file)
                }
                next = [.baseline: retained, .work: retained]
            }
            #endif
            next[.written] = try versions?.updating(installed, in: folder, absent: absent, kept: kept)
            return next
        }
        try transaction.apply(record)
        #if os(Windows)
        return changes.filter { !plan.absent.contains($0.path) && !plan.kept.contains($0.path) }
        #else
        return changes
        #endif
    }

    public func undoRound(topic: UUID, agent: MemberID, original: String, reviewedPaths: Set<String>? = nil) throws {
        _ = try undoReportingCleanup(topic: topic, agent: agent, original: original, reviewedPaths: reviewedPaths)
    }

    /// Returns the location of a retired snapshot if its cleanup needs attention.
    /// Only a failure of the restore or its durable commit throws.
    func undoReportingCleanup(topic: UUID, agent: MemberID, original: String, reviewedPaths: Set<String>? = nil) throws -> URL? {
        try checkJournal(topic)
        try recoverInterruptedRound(topic: topic, agent: agent, original: original)
        guard canUndo(topic: topic) else { throw WorkspaceError.invalidPhase }
        let round = roundDirectory(topic)
        let work = round.appendingPathComponent("work")
        let journal = round.appendingPathComponent("undo.json")
        let transaction = try recovery(for: journal, topic: topic, agent: agent, original: original)
        let record: DeskRecovery.Record
        if original.isEmpty {
            let before = try snapshotFiles(work)
            let after = try snapshotFiles(round.appendingPathComponent("personal-after"))
            var changes = try WorkspaceStaging.compare(before, after, checkPermissions: true)
            if !changes.isEmpty, exists(round.appendingPathComponent("interrupted-personal")) {
                guard let reviewedPaths, !reviewedPaths.isEmpty, reviewedPaths.isSubset(of: Set(changes.map(\.path))) else {
                    throw WorkspaceError.interruptedUndoRequiresReview
                }
                changes = changes.filter { reviewedPaths.contains($0.path) }
            }
            let edits = changes.map {
                WorkspaceDirectory.Edit(path: $0.path, before: after[$0.path], after: before[$0.path], checkPermissions: true)
            }
            record = try transaction.prepare(edits, preservePermissions: false) { _, _ in [:] }
        } else {
            let baseline = round.appendingPathComponent("baseline")
            let versions = try DeskWrittenVersions(round: round, baseline: staging.baselineDirectory(topic), copies: copies)
            let edits = versions.paths.sorted().compactMap { path -> WorkspaceDirectory.Edit? in
                guard versions.current[path] != nil || versions.originals[path] != nil else { return nil }
                var edit = WorkspaceDirectory.Edit(path: path, before: versions.current[path], after: versions.originals[path],
                                                   checkPermissions: versions.hasExactPermissions)
                #if os(Windows)
                edit.addedDownload = versions.addedDownloads[path]
                #endif
                return edit
            }
            record = try transaction.prepare(edits, preservePermissions: false) { _, _ in [.work: work, .baseline: baseline] }
        }
        try transaction.apply(record, completingUndoAt: undoReceipt(topic))
        // The receipt must outlive an undoable snapshot, even if cleanup
        // fails halfway. Move it out of the active location first.
        let retired = retainedRound(topic)
        do {
            do { try copies.move(round, to: retired) }
            catch {
                #if os(Windows)
                // A sharing reader can allow unlink but block a folder
                // rename. Remove the required work tree before the marker.
                guard copies.permitsSharedDeletion(round) else { throw error }
                try copies.remove(work)
                try copies.remove(round)
                return nil
                #else
                throw error
                #endif
            }
        }
        catch { return round }
        do { try copies.remove(retired) }
        catch { return retired }
        return nil
    }

    private func snapshotFiles(_ folder: URL) throws -> [String: URL] {
        try workspaceIO { try copies.snapshots.files(in: folder) }
    }

    /// Whether a topic with `workFolder` ("" = the personal folder) already works in `folder`, also through a link.
    func isCurrentFolder(_ folder: String, workFolder: String, agent: MemberID) -> Bool {
        if folder == workFolder { return true }
        guard !folder.isEmpty,
              let current = workFolder.isEmpty ? try? personalFolder(agent) : URL(fileURLWithPath: workFolder) else { return false }
        return URL(fileURLWithPath: folder).resolvingSymlinksInPath().path == current.resolvingSymlinksInPath().path
    }

    /// A new original has to exist and stay clear of the copies and snapshots that leaving the current folder clears.
    func checkOriginal(_ folder: String) throws {
        let source = try staging.validatedWriteFolder(URL(fileURLWithPath: folder))
        let rounds = root.resolvingSymlinksInPath().appendingPathComponent("rounds", isDirectory: true)
        guard !copies.overlaps(source.resolvingSymlinksInPath(), rounds) else { throw WorkspaceError.unsafeFile(source.path) }
    }

    enum FolderExit {
        /// The copy holds changes the owner has not applied or discarded. Nothing was touched.
        case unappliedChanges
        case cleared(DiscardResult)
        /// The copy could not be compared and may hold changes, so all of it went to the Trash.
        /// After a failure the snapshots are still in place and the topic has to keep its folder.
        case copyTrashed(URL, DiscardResult, failure: (any Error)?)
    }

    /// Clears the topic's copy and snapshots because it moves to another folder. Unlike `discard`, the owner has
    /// not agreed to lose anything. `changesListed`: the owner has seen unapplied changes, so a copy that can no
    /// longer be compared stays as well.
    func leaveFolder(topic: UUID, changesListed: Bool, owner: RecycleOwner? = nil) throws -> FolderExit {
        try checkJournal(topic)
        let stage = staging.stageDirectory(topic)
        guard exists(stage) else { return .cleared(try discard(topic: topic, owner: owner, explicitDiscard: false)) }
        if hasCompleteCopy(topic: topic), let changes = try? changes(topic: topic) {
            guard changes.isEmpty else { return .unappliedChanges }
            #if os(Windows)
            // A verified clean stage may contain ignored build output with
            // names the shell cannot restore. Use normal staging cleanup only
            // in this branch. Unknown or unapplied changes never enter it.
            let retained = try retainedSnapshots(topic)
            try checkRecycling(topic, includeStage: false)
            let move = moveFor(owner)
            try removingCopy(topic) { try staging.discard(id: topic) }
            return .cleared(try clearSnapshots(topic, retained: retained, move: move))
            #else
            return .cleared(try discard(topic: topic))
            #endif
        }
        if changesListed { return .unappliedChanges }
        let retained = try retainedSnapshots(topic)
        #if os(Windows)
        try checkRecycling(topic)
        #endif
        let move = moveFor(owner)
        let copy = try move(stage)
        // From here on the copy is no longer in its place: the caller needs its location even if the rest fails.
        do {
            return .copyTrashed(copy, try clearSnapshots(topic, retained: retained, move: move), failure: nil)
        } catch {
            return .copyTrashed(copy, DiscardResult(trashedSnapshots: [], remainingSnapshots: []), failure: error)
        }
    }

    @discardableResult
    public func discard(topic: UUID) throws -> DiscardResult {
        try discard(topic: topic, owner: nil)
    }

    func discard(topic: UUID, owner: RecycleOwner?, explicitDiscard: Bool = true) throws -> DiscardResult {
        try checkJournal(topic)
        let retained = try retainedSnapshots(topic)
        let move = moveFor(owner, explicitDiscard: explicitDiscard)
        #if os(Windows)
        // A shell refusal can occur even after preflight. Keep undo intact
        // until the copy has actually been moved.
        try checkRecycling(topic)
        let stage = staging.stageDirectory(topic)
        if try TransactionFiles().entry(at: stage) != nil {
            try checkJournal(topic)
            _ = try move(stage)
        }
        return try clearSnapshots(topic, retained: retained, move: move)
        #else
        try staging.discard(id: topic)
        return try clearSnapshots(topic, retained: retained, move: move)
        #endif
    }

    #if os(Windows)
    package struct BusyCopy: Error { package let path: String }

    /// A clean stage can go directly through removal. A refusal
    /// while the same copy is open needs a retry, not another deletion choice.
    private func removingCopy(_ topic: UUID, _ remove: () throws -> Void) throws {
        let stage = staging.stageDirectory(topic)
        let files = TransactionFiles()
        let original = try files.entry(at: stage)
        do { try remove() }
        catch {
            if let original, files.hasSharingConflict(at: stage, matching: original) {
                throw BusyCopy(path: PathRules.windows.native(stage.path))
            }
            throw error
        }
    }

    private func checkRecycling(_ topic: UUID, includeStage: Bool = true) throws {
        try staging.requireNoWriteBack(topic)
        guard let checkTrash else { return }
        // Check the current copy before clearing any undo point.
        // An older retained snapshot is never a prerequisite for moving it.
        let stage = staging.stageDirectory(topic)
        if includeStage, try TransactionFiles().entry(at: stage) != nil { try checkTrash(stage) }
        let round = roundDirectory(topic)
        guard try TransactionFiles().entry(at: round) != nil, try isActive(round) else { return }
        do { try checkTrash(round) }
        catch let failure as RecycleFailure where failure.canRetainSnapshot(at: round) {
            // Keep this undo point intact until the copy has actually gone.
        }
    }
    #endif

    private func retainedSnapshots(_ topic: UUID) throws -> [URL] {
        let directory = roundDirectory(topic).deletingLastPathComponent()
        let prefix = "retained-\(topic.uuidString)-"
        let entries = exists(directory) ? try copies.snapshots.entries(in: directory) : []
        #if os(Windows)
        let short = "keep-\(roundDirectory(topic).lastPathComponent)-"
        #endif
        return entries.filter {
            #if os(Windows)
            if $0.lastPathComponent.hasPrefix(short) { return WorkspaceRecyclePolicy.retained($0.lastPathComponent) }
            #endif
            return $0.lastPathComponent.hasPrefix(prefix)
                && UUID(uuidString: String($0.lastPathComponent.dropFirst(prefix.count))) != nil
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func clearSnapshots(_ topic: UUID, retained: [URL], move: (URL) throws -> URL) throws -> DiscardResult {
        let round = roundDirectory(topic)
        var trashed: [URL] = [], remaining: [URL] = []
        #if os(Windows)
        let files = TransactionFiles()
        var refusals: [URL: RecycleFailure] = [:]
        if let identity = try files.entry(at: round) {
            do { _ = try move(round) }
            catch let failure as RecycleFailure {
                guard identity.kind == .directory, try files.entry(at: round) == identity else { throw failure }
                if try isActive(round) {
                    guard failure.canRetainSnapshot(at: round),
                          try files.entry(at: staging.stageDirectory(topic)) == nil else { throw failure }
                    try retainRound(round)
                }
                refusals[round] = failure
                if failure.reason != .unconfirmed { remaining.append(round) }
            }
        }
        #else
        // Do not let a partially removed receipt revive a consumed undo point.
        if exists(undoReceipt(topic)) {
            let retired = retainedRound(topic)
            try copies.move(round, to: retired)
            try copies.remove(retired)
        } else if exists(round) { try copies.remove(round) }
        #endif
        for snapshot in retained {
            do { trashed.append(try move(snapshot)) }
            catch {
                #if os(Windows)
                if let refusal = error as? RecycleFailure {
                    refusals[snapshot] = refusal
                    if refusal.reason == .unconfirmed { continue }
                }
                #endif
                remaining.append(snapshot)
            }
        }
        var result = DiscardResult(trashedSnapshots: trashed, remainingSnapshots: remaining)
        #if os(Windows)
        result.refusals = refusals
        #endif
        return result
    }
}
