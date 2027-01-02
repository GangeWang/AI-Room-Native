import AIROOMFiles
import Foundation

/// A confirmation is good only for the journal the owner saw.
public struct ProjectWriteNotice: Equatable, Sendable {
    public let projectID: UUID
    public let roundNumber: Int?
    public let journal: URL
    public let paths: [String]
    public let canRecover: Bool
    /// A verified rollback already finished. Retrying can only retire the record and its snapshots.
    package let cleanupOnly: Bool
    /// A first write can use the normal whole-round comparison on reopen. Only a
    /// verified replacement may install a receipt during manual confirmation.
    package enum ManualAction: Equatable, Sendable {
        case compareFirstWrite, updateReceipt, archiveOnly
    }
    package let manualAction: ManualAction
    public var canRecordCompletedWrite: Bool { manualAction == .updateReceipt }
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
        let project = WorkspacePaths.folder(root.appendingPathComponent("flows", isDirectory: true), flow.id)
        return WorkspacePaths.stages(in: project, tasks: false)
    }

    private func directory(_ url: URL) throws -> Bool {
        guard let entry = try files.entry(at: url) else { return false }
        guard entry.kind == .directory else { throw WorkspaceError.unsafeFile(url.path) }
        return true
    }

    /// Scan actual rounds as well as the current one. An older saved plan may omit a round.
    private func pendingJournal() throws -> URL? {
        _ = try WorkspacePaths.project(root, flow.id)
        let project = rounds.deletingLastPathComponent()
        guard try directory(project.deletingLastPathComponent()), try directory(project), try directory(rounds) else { return nil }
        let stages = try files.children(of: rounds).filter { candidate in
            if try WorkspacePaths.identifier(of: candidate) != nil { return true }
            #if os(Windows)
            // Case-only renames may still open through the reserved spelling.
            // A journal under an unrecognized round is never clearance to delete.
            if try files.entry(at: candidate)?.kind == .directory,
               try files.entry(at: candidate.appendingPathComponent("write-back.json")) != nil {
                throw WorkspaceError.unsafeFile(candidate.path)
            }
            #endif
            return false
        }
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
                                     eligible: false, awaitingAcceptance: false, reported: [], revision: nil, data: nil)
        }
        let stage = journal.deletingLastPathComponent()
        let round = try? WorkspacePaths.identifier(of: stage)
        let number = flow.plan?.rounds.firstIndex { $0.id == round }.map { $0 + 1 }
        let safe = !copies.overlaps(original.resolvingSymlinksInPath(), stage.resolvingSymlinksInPath())
        let snapshot = safe ? try? DeskRecovery.journalSnapshot(journal) : nil
        // An older plan can still be executing this round. Never undo one
        // the saved project regards as accepted or has moved past.
        let eligible = flow.activeRound?.id == round && flow.activeRound?.status != .accepted
        let awaiting = flow.step == .acceptance && flow.activeRound?.status == .awaitingAcceptance && !flow.awaitsWithOpenTasks
        return ProjectWriteCheck(projectID: flow.id, roundNumber: number, journal: journal, destination: flow.folder,
                                 eligible: eligible, awaitingAcceptance: awaiting, reported: flow.activeRound?.changes ?? [],
                                 revision: snapshot?.revision, data: snapshot?.data)
    }

    func notice() -> ProjectWriteNotice? {
        check()?.verifiedNotice(files: files, copies: copies)
    }

    func resolve(_ seen: ProjectWriteNotice, manual: Bool, onRetained: ([URL]) -> Void = { _ in },
                 trash: (URL) throws -> Void) throws {
        // An earlier display result never authorizes a write or moving evidence to Trash.
        guard let revision = seen.revision, let current = check(),
              current.verifiedNotice(files: files, copies: copies) == seen else {
            throw WorkspaceError.recoveryRequired(seen.journal.path)
        }
        // Project hosts report success by returning; they do not expose the moved URL.
        func archive(_ item: URL) throws -> URL { try trash(item); return item }
        let result: DeskWorkspace.DiscardResult
        var kept: [URL] = []
        if manual {
            if seen.canRecover, !seen.cleanupOnly, seen.manualAction != .updateReceipt {
                kept = try current.transaction(files: files, copies: copies).settlePreparation(revision: revision)
            }
            switch seen.manualAction {
            case .updateReceipt:
                kept = try current.transaction(files: files, copies: copies).recordCompletedWrite(revision: revision)
            case .archiveOnly:
                try WorkspaceStaging.noteUnverifiedWrite(in: seen.journal.deletingLastPathComponent(), files: files)
            case .compareFirstWrite:
                // No receipt to replace. Reopening will compare the full round again.
                break
            }
            result = try DeskRecovery.archiveManualRecovery(journal: seen.journal, revision: revision,
                                                           incompleteStage: nil, copies: copies, trash: archive)
        } else {
            guard seen.canRecover else { throw WorkspaceError.recoveryRequired(seen.journal.path) }
            result = try current.transaction(files: files, copies: copies).recover(revision: revision, trash: archive)
        }
        // The transaction containing the list may already have moved, even
        // when archiving the journal failed. Report before signalling retry.
        if !manual { kept = result.retainedPreparations }
        if !kept.isEmpty { onRetained(kept) }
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
    fileprivate let reported: [FileChange]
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
        let round = try? WorkspacePaths.identifier(of: journal.deletingLastPathComponent())
        var paths: [String] = []
        var available = false, cleanupOnly = false
        var manual: ProjectWriteNotice.ManualAction = .archiveOnly
        if let data, let record = try? JSONDecoder().decode(DeskRecovery.Record.self, from: data),
           let identity = record.project, identity.round == round, record.legacyCleanup != true,
           record.snapshots.count == 1, let receipt = record.snapshots.first, receipt.target == .written {
            paths = record.edits.map(\.path)
            let recovery = transaction(files: files, copies: copies)
            available = eligible && (try? identity.validate(original, journal: journal, files: files)) != nil
                && recovery.availableAction(data) == .recover
            cleanupOnly = available && record.rolledBack
            if receipt.before {
                if available && awaitingAcceptance && (try? recovery.matchesCompletedWrite(record)) == true {
                    manual = .updateReceipt
                }
            } else if eligible, awaitingAcceptance,
                      (try? recovery.matchesFirstWrite(record, reported: reported)) == true {
                manual = .compareFirstWrite
                paths = reported.map(\.path)
            }
        }
        return ProjectWriteNotice(projectID: projectID, roundNumber: roundNumber, journal: journal, paths: paths,
                                  canRecover: available, cleanupOnly: cleanupOnly, manualAction: manual,
                                  revision: revision, destination: destination)
    }
}
