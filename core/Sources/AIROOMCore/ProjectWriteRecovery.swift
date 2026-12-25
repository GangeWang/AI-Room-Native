import AIROOMFiles
import Foundation

/// The same path can name a different project after a folder has been moved.
struct ProjectWriteIdentity: Codable, Equatable {
    let round: UUID
    private let volume: UInt64
    private let number: UInt64
    private let upper: UInt64
    private let birthSeconds: Int?
    private let birthNanoseconds: Int?

    init(_ folder: URL, round: UUID) throws {
        guard let entry = try TransactionFiles().entry(at: folder), entry.kind == .directory else {
            throw WorkspaceError.unsafeFile(folder.path)
        }
        self.round = round
        volume = entry.volume
        number = entry.number
        upper = entry.upperNumber
        let birth = try? DirectoryIdentity.read(folder)
        birthSeconds = birth?.birthSeconds
        birthNanoseconds = birth?.birthNanoseconds
    }

    func validate(_ folder: URL, journal: URL) throws {
        guard journal.deletingLastPathComponent().lastPathComponent == round.uuidString,
              try Self(folder, round: round) == self else { throw WorkspaceError.unsafeFile(folder.path) }
    }
}

/// A confirmation is good only for the journal the owner saw.
public struct ProjectWriteNotice: Equatable {
    public let projectID: UUID
    public let roundNumber: Int?
    public let journal: URL
    public let paths: [String]
    public let canRecover: Bool
    public var canFinishManually: Bool { revision != nil }
    fileprivate let revision: DeskRecovery.JournalRevision?
    fileprivate let destination: String
}

/// Only a round's write to the owner's folder needs a decision. Interrupted merges inside
/// tasks are resumed by the task runner. Neither inspecting nor declining creates a workspace.
struct ProjectWriteRecovery {
    let root: URL
    let flow: ProjectFlow
    private let files = TransactionFiles()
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

    private func transaction(_ journal: URL) -> DeskRecovery {
        let written = journal.deletingLastPathComponent().appendingPathComponent("written", isDirectory: true)
        return DeskRecovery(folder: original, journal: journal, targets: [.written: written])
    }

    func notice() -> ProjectWriteNotice? {
        let journal: URL
        do {
            guard let found = try pendingJournal() else { return nil }
            journal = found
        } catch {
            return ProjectWriteNotice(projectID: flow.id, roundNumber: nil, journal: rounds, paths: [],
                                      canRecover: false, revision: nil, destination: flow.folder)
        }
        let stage = journal.deletingLastPathComponent()
        let round = UUID(uuidString: stage.lastPathComponent)
        let number = flow.plan?.rounds.firstIndex { $0.id == round }.map { $0 + 1 }
        let snapshot = try? DeskRecovery.journalSnapshot(journal)
        let safe = !WorkspaceCopies().overlaps(original.resolvingSymlinksInPath(), stage.resolvingSymlinksInPath())
        var paths: [String] = []
        var available = false
        if safe, let snapshot, let record = try? JSONDecoder().decode(DeskRecovery.Record.self, from: snapshot.data),
           let identity = record.project, identity.round == round, record.legacyCleanup != true,
           record.snapshots.map(\.target) == [.written] {
            paths = record.edits.map(\.path)
            // An older state can still be executing this round. Never undo a round
            // the saved project already regards as accepted or has moved past.
            available = flow.activeRound?.id == identity.round && flow.activeRound?.status != .accepted
                && (try? identity.validate(original, journal: journal)) != nil
                && transaction(journal).availableAction(snapshot.data) == .recover
        }
        return ProjectWriteNotice(projectID: flow.id, roundNumber: number, journal: journal, paths: paths,
                                  canRecover: available, revision: safe ? snapshot?.revision : nil, destination: flow.folder)
    }

    func resolve(_ seen: ProjectWriteNotice, manual: Bool, trash: (URL) throws -> Void) throws {
        guard let revision = seen.revision, notice() == seen else {
            throw WorkspaceError.recoveryRequired(seen.journal.path)
        }
        // Project hosts report success by returning; they do not expose the moved URL.
        func archive(_ item: URL) throws -> URL { try trash(item); return item }
        let result: DeskWorkspace.DiscardResult
        if manual {
            result = try DeskRecovery.archiveManualRecovery(journal: seen.journal, revision: revision,
                                                           incompleteStage: nil, trash: archive)
        } else {
            guard seen.canRecover else { throw WorkspaceError.recoveryRequired(seen.journal.path) }
            result = try transaction(seen.journal).recover(revision: revision, trash: archive)
        }
        if !result.remainingSnapshots.isEmpty { throw WorkspaceError.recoveryRequired(seen.journal.path) }
    }
}
