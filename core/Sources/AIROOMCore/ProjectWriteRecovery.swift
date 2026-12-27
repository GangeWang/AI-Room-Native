import AIROOMFiles
import Foundation

/// A confirmation is good only for the journal the owner saw.
public struct ProjectWriteNotice: Equatable, Sendable {
    public let projectID: UUID
    public let roundNumber: Int?
    public let journal: URL
    public let paths: [String]
    public let canRecover: Bool
    /// Manual confirmation can finish the interrupted receipt without writing any project files.
    public let canRecordCompletedWrite: Bool
    public var canFinishManually: Bool { revision != nil }
    fileprivate let revision: DeskRecovery.JournalRevision?
    fileprivate let destination: String
}

/// Only a round's write to the owner's folder needs a decision. Interrupted merges inside
/// tasks are resumed by the task runner. Neither inspecting nor declining creates a workspace.
struct ProjectWriteRecovery {
    let root: URL
    let flow: ProjectFlow
    private let files: any ProjectWriteFiles
    private let copies: WorkspaceCopies

    init(root: URL, flow: ProjectFlow, files: any ProjectWriteFiles = TransactionFiles(), copies: WorkspaceCopies = WorkspaceCopies()) {
        self.root = root
        self.flow = flow
        self.files = files
        self.copies = copies
    }

    private var original: URL { URL(fileURLWithPath: flow.folder).standardizedFileURL }
    private var rounds: URL {
        root.appendingPathComponent("flows", isDirectory: true)
            .appendingPathComponent(flow.id.uuidString, isDirectory: true)
            .appendingPathComponent("rounds", isDirectory: true)
    }

    private func directory(_ url: URL) throws -> Bool {
        guard let entry = try files.entry(at: url) else { return false }
        guard entry.kind == .directory else { throw WorkspaceError.unsafeFile(url.path) }
        return true
    }

    /// Scan actual rounds as well as the current one. An older saved plan may omit a round.
    private func pendingJournal() throws -> URL? {
        let project = rounds.deletingLastPathComponent()
        guard try directory(project.deletingLastPathComponent()), try directory(project), try directory(rounds) else { return nil }
        let stages = try files.children(of: rounds).filter { UUID(uuidString: $0.lastPathComponent) != nil }
        for stage in stages.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard try directory(stage) else { continue }
            let journal = stage.appendingPathComponent("write-back.json")
            if try files.entry(at: journal) != nil { return journal }
        }
        return nil
    }

    func requireClear() throws {
        if let journal = try pendingJournal() { throw WorkspaceError.recoveryRequired(journal.path) }
    }

    /// Presence checks never read the journal or open a snapshot. An unreadable
    /// project is not clear for deletion, dispatch or acceptance.
    var hasPendingWrite: Bool {
        do { return try pendingJournal() != nil }
        catch { return true }
    }

    func check() -> ProjectWriteCheck? {
        let journal: URL
        do {
            guard let found = try pendingJournal() else { return nil }
            journal = found
        } catch {
            return ProjectWriteCheck(projectID: flow.id, roundNumber: nil, journal: rounds, destination: flow.folder,
                                     eligible: false, awaitingAcceptance: false, revision: nil, data: nil)
        }
        let stage = journal.deletingLastPathComponent()
        let round = UUID(uuidString: stage.lastPathComponent)
        let number = flow.plan?.rounds.firstIndex { $0.id == round }.map { $0 + 1 }
        let safe = !copies.overlaps(original.resolvingSymlinksInPath(), stage.resolvingSymlinksInPath())
        let snapshot = safe ? try? DeskRecovery.journalSnapshot(journal) : nil
        // An older plan can still be executing this round. Never undo one
        // the saved project regards as accepted or has moved past.
        let eligible = flow.activeRound?.id == round && flow.activeRound?.status != .accepted
        let awaiting = flow.step == .acceptance && flow.activeRound?.status == .awaitingAcceptance && !flow.awaitsWithOpenTasks
        return ProjectWriteCheck(projectID: flow.id, roundNumber: number, journal: journal, destination: flow.folder,
                                 eligible: eligible, awaitingAcceptance: awaiting, revision: snapshot?.revision, data: snapshot?.data)
    }

    func notice() -> ProjectWriteNotice? {
        check()?.verifiedNotice(files: files, copies: copies)
    }

    func resolve(_ seen: ProjectWriteNotice, manual: Bool, trash: (URL) throws -> Void) throws {
        // An earlier display result never authorizes a write or moving evidence to Trash.
        guard let revision = seen.revision, let current = check(),
              current.verifiedNotice(files: files, copies: copies) == seen else {
            throw WorkspaceError.recoveryRequired(seen.journal.path)
        }
        // Project hosts report success by returning; they do not expose the moved URL.
        func archive(_ item: URL) throws -> URL { try trash(item); return item }
        let result: DeskWorkspace.DiscardResult
        if manual {
            if seen.canRecordCompletedWrite {
                try current.transaction(files: files, copies: copies).recordCompletedWrite(revision: revision)
            } else {
                try WorkspaceStaging.noteUnverifiedWrite(in: seen.journal.deletingLastPathComponent(), files: files)
            }
            result = try DeskRecovery.archiveManualRecovery(journal: seen.journal, revision: revision,
                                                           incompleteStage: nil, copies: copies, trash: archive)
        } else {
            guard seen.canRecover else { throw WorkspaceError.recoveryRequired(seen.journal.path) }
            result = try current.transaction(files: files, copies: copies).recover(revision: revision, trash: archive)
        }
        if !result.remainingSnapshots.isEmpty { throw WorkspaceError.recoveryRequired(seen.journal.path) }
    }
}

/// Immutable input for one panel check. Equating these includes the journal's
/// identity and bytes, the destination and the round's eligibility, not unrelated
/// store updates. No live project state or file handles cross the actor boundary.
package struct ProjectWriteCheck: Equatable, Sendable {
    fileprivate let projectID: UUID
    fileprivate let roundNumber: Int?
    fileprivate let journal: URL
    fileprivate let destination: String
    fileprivate let eligible: Bool
    fileprivate let awaitingAcceptance: Bool
    fileprivate let revision: DeskRecovery.JournalRevision?
    fileprivate let data: Data?

    private var original: URL { URL(fileURLWithPath: destination).standardizedFileURL }

    fileprivate func transaction(files: any ProjectWriteFiles, copies: WorkspaceCopies) -> DeskRecovery {
        let written = journal.deletingLastPathComponent().appendingPathComponent("written", isDirectory: true)
        return DeskRecovery(folder: original, journal: journal, targets: [.written: written], copies: copies, files: files)
    }

    package func verifiedNotice() -> ProjectWriteNotice {
        verifiedNotice(files: TransactionFiles(), copies: WorkspaceCopies())
    }

    fileprivate func verifiedNotice(files: any ProjectWriteFiles, copies: WorkspaceCopies) -> ProjectWriteNotice {
        let round = UUID(uuidString: journal.deletingLastPathComponent().lastPathComponent)
        var paths: [String] = []
        var available = false
        var completed = false
        if let data, let record = try? JSONDecoder().decode(DeskRecovery.Record.self, from: data),
           let identity = record.project, identity.round == round, record.legacyCleanup != true,
           record.snapshots.map(\.target) == [.written] {
            paths = record.edits.map(\.path)
            let recovery = transaction(files: files, copies: copies)
            available = eligible && (try? identity.validate(original, journal: journal, files: files)) != nil
                && recovery.availableAction(data) == .recover
            completed = available && awaitingAcceptance && (try? recovery.matchesCompletedWrite(record)) == true
        }
        return ProjectWriteNotice(projectID: projectID, roundNumber: roundNumber, journal: journal, paths: paths,
                                  canRecover: available, canRecordCompletedWrite: completed,
                                  revision: revision, destination: destination)
    }
}
