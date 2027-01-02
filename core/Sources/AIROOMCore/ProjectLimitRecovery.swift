import AIROOMFiles
import Foundation

/// A private round left by a version which limited each task but not their
/// union. The desktop may send back indices, never paths or evidence.
package struct RoundLimitReview {
    package enum Action: String, Decodable { case keep, withdraw, reduce, useRound, useProposal }
    package struct Item: Equatable {
        package let path: String
        package let current, replacement: Int64?
        package var conflict = false
        package var proposed: Int64?
    }
    package let project: UUID
    package let backup: URL
    package var items: [Item] { state.items }
    package var uncertain: Bool { state.pending != nil }
    package var conflicted: Bool { state.items.contains { $0.conflict } }
    package var canUseRound: Bool { state.canUseRound }
    package var canUseProposal: Bool { state.canUseProposal }
    package var fileProtection: Bool { state.fileProtection }
    package var fileLimit: Int { state.fileLimit }
    package var byteLimit: Int64 { state.byteLimit }
    package var fileCount: Int { state.count }
    package var bytes: Int64 { state.bytes }

    fileprivate let flow: ProjectFlow
    fileprivate let state: Assessment
    fileprivate let saved: RoundFileArchive?

    fileprivate struct Assessment: Equatable {
        let work: URL
        let directory: TransactionFiles.Entry
        let fileLimit: Int
        let byteLimit: Int64
        let count: Int
        let bytes: Int64
        let task: UUID?
        let pending: InterruptedTaskMerge.Pending?
        let items: [Item]
        let fingerprint: Data
        var canUseRound = true
        var canUseProposal = true
        var fileProtection = false
        var taskDirectories: [TransactionFiles.Entry] = []
    }
}

/// Inspect a task's journals before asking the owner to touch anything.
/// Ordinary, provable interruptions stay on the existing recovery path.
struct ProjectLimitRecovery {
    typealias Edit = WorkspaceDirectory.Edit
    typealias Item = RoundLimitReview.Item
    private let flow: ProjectFlow
    private let workspace: ProjectWorkspace
    private let root: URL
    private let afterBackup: () throws -> Void
    private let files = TransactionFiles()
    private var rounds: WorkspaceStaging { workspace.rounds }
    private var tasks: WorkspaceStaging { workspace.tasks }

    init(flow: ProjectFlow, workspace: ProjectWorkspace, root: URL, afterBackup: @escaping () throws -> Void = {}) {
        self.flow = flow
        self.workspace = workspace
        self.root = root
        self.afterBackup = afterBackup
    }

    private struct Proposal {
        let state: RoundLimitReview.Assessment
        let edits: [Edit]
        let conflicts: ProjectConflictVersions?
    }

    /// Match normal merge recovery. An incomplete receipt proves nothing,
    /// but an unsafe or unreadable entry must still stop the operation.
    private func hasReceipt(_ task: UUID, round: UUID) throws -> Bool {
        let mark = workspace.mergeMark(task, round: round)
        guard try files.entry(at: mark) != nil else { return false }
        return try FlowMergeReceipt(data: WorkspaceDirectory.readRegularFile(mark).data) != nil
    }

    private func interrupted(_ task: UUID, round: UUID, work: URL) throws
        -> (InterruptedTaskMerge.Pending, [Edit], ProjectConflictVersions?)? {
        let stage = try tasks.checkedDirectory(task)
        guard tasks.wasInterrupted(task) else { return nil }
        // A receipt can outlive the process that published it. Its journal
        // might still exist; there is then no unfinished work to withdraw.
        if try hasReceipt(task, round: round) { return nil }
        guard tasks.isComplete(task) else { throw WorkspaceError.missing(stage.path) }
        if try InterruptedTaskMerge.Pending.isRetired(stage: stage, work: work) { return nil }
        let target = try WorkspaceDirectory(tasks.validatedWriteFolder(work), copies: tasks.copies)
        let before = try tasks.inventory(tasks.baselineDirectory(task))
        let after = try tasks.inventory(tasks.workingDirectory(task))
        let edits = try WorkspaceStaging.compare(before, after).map {
            Edit(path: $0.path, before: before[$0.path], after: after[$0.path])
        }
        do {
            try rounds.checkMerge(in: work, edits: edits)
            return nil
        } catch WorkspaceError.exceedsLimit {
            let undo: [Edit]
            let conflicts: ProjectConflictVersions?
            do {
                undo = try target.recoveryEdits(edits)
                conflicts = nil
            } catch WorkspaceError.conflict(let paths) {
                let versions = try ProjectConflictVersions.inspect(edits, conflicts: paths, target: target,
                    work: work, task: task, tasks: tasks, rounds: rounds)
                conflicts = versions.versions
                undo = versions.review
            }
            guard let inspection = try InterruptedTaskMerge.Pending.inspect(
                stage: stage, work: work, undo: undo, requiresDecision: conflicts != nil
            ) else { return nil }
            return (inspection, undo, conflicts)
        }
    }

    /// Only additions and replacements larger than the baseline can free
    /// capacity. Restoring the latter must not propose deleting an original.
    private func proposal() throws -> Proposal? {
        guard flow.step == .executing, let round = flow.activeRound, let plan = flow.plan,
              round.status == .executing || round.status == .checking, workspace.hasWholeRound(round.id) else { return nil }
        try rounds.requireNoWriteBack(round.id)
        let work = rounds.workingDirectory(round.id)
        guard let directory = try files.entry(at: work), directory.kind == .directory else { throw WorkspaceError.invalidPhase }
        let copies = rounds.copies
        var pending: InterruptedTaskMerge.Pending?
        var selected: UUID?
        var conflicts: ProjectConflictVersions?
        var edits = [Edit]()
        for task in plan.tasks(in: round) where task.status != .done && task.status != .disputed {
            guard let (inspection, undo, versions) = try interrupted(task.id, round: round.id, work: work) else { continue }
            if inspection.automatic { return nil }
            conflicts = versions
            selected = task.id
            pending = inspection
            edits = undo
            break
        }
        if pending == nil {
            do {
                _ = try rounds.inventory(work)
                return nil
            } catch WorkspaceError.exceedsLimit { /* Gather only recovery choices, never a larger task copy. */ }
        }
        let baseline = try rounds.inventory(rounds.baselineDirectory(round.id))
        // recoveryEdits compares contents. When they match, the round
        // may still have different permissions or Windows metadata.
        let matching = pending != nil && conflicts == nil ? edits : []
        let needed = Set(matching.map { Data($0.path.utf8) })
        var live = [Data: URL]()
        var count = 0, bytes: Int64 = 0
        try rounds.measure(work) { path, url, size in
            guard size >= 0, size <= rounds.maximumBytes, size <= Int64.max - bytes else {
                throw WorkspaceError.exceedsLimit(path)
            }
            count += 1
            bytes += size
            if !needed.isEmpty, needed.contains(Data(path.utf8)) {
                live[Data(path.utf8)] = url
            }
            if pending == nil {
                let old = baseline[path]
                if let old {
                    guard baseline.index(forKey: path).map({ baseline[$0].key.utf8.elementsEqual(path.utf8) }) == true
                    else { throw WorkspaceError.unsafeFile(path) }
                    if try copies.size(of: old) >= size { return }
                }
                edits.append(Edit(path: path, before: url, after: old))
            }
        }
        if pending == nil, count <= rounds.maximumFiles && bytes <= rounds.maximumBytes { return nil }
        if !matching.isEmpty {
            let target = try WorkspaceDirectory(work, copies: copies)
            edits = try matching.map { edit in
                let current = live[Data(edit.path.utf8)]
                guard (current == nil) == (edit.before == nil), try target.holds(edit.before, at: edit.path)
                else { throw WorkspaceError.conflict([edit.path]) }
                return Edit(path: edit.path, before: current, after: edit.after)
            }
        }
        guard !edits.isEmpty else { throw WorkspaceError.invalidPhase }
        edits.sort { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        let items = try edits.map { edit -> Item in
            _ = try WorkspaceDirectory.pathComponents(edit.path)
            let alternative = conflicts?.alternatives[Data(edit.path.utf8)]
            return Item(path: edit.path, current: try edit.before.map { Int64(try copies.size(of: $0)) },
                        replacement: try edit.after.map { Int64(try copies.size(of: $0)) },
                        conflict: alternative != nil,
                        proposed: try alternative?.before.map { Int64(try copies.size(of: $0)) })
        }
        let all = edits + (conflicts?.proposals(for: edits) ?? []) + (conflicts?.matchingDrafts ?? matching)
        let state = RoundLimitReview.Assessment(work: work, directory: directory, fileLimit: rounds.maximumFiles,
            byteLimit: rounds.maximumBytes, count: count, bytes: bytes, task: selected, pending: pending,
            items: items, fingerprint: try RoundFileArchive.fingerprint(all, copies: copies),
            canUseRound: conflicts?.canUseRound ?? true, canUseProposal: conflicts?.canUseProposal ?? true,
            fileProtection: conflicts?.protected ?? false, taskDirectories: conflicts?.directories ?? [])
        return Proposal(state: state, edits: edits, conflicts: conflicts)
    }

    func review(reusing previous: RoundLimitReview? = nil,
                beforeCompletion: () throws -> Void = {}) throws -> RoundLimitReview? {
        guard let offer = try proposal() else { return nil }
        let parent = root.appendingPathComponent("round-recovery", isDirectory: true)
        guard !rounds.copies.overlaps(parent.resolvingSymlinksInPath(),
                                      URL(fileURLWithPath: flow.folder).resolvingSymlinksInPath())
        else { throw WorkspaceError.unsafeFile(parent.path) }
        // Reopening a cancelled dialog should not consume another backup for
        // the same interruption. A stale or damaged backup cannot authorize it.
        if let previous, previous.flow == flow, previous.state == offer.state, let saved = previous.saved,
           previous.backup.deletingLastPathComponent().path.utf8.elementsEqual(parent.path.utf8),
           (try? saved.check(in: WorkspaceDirectory(offer.state.work, copies: rounds.copies))) != nil {
            return previous
        }
        let backup = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let saved = try offer.state.pending.map { _ in
            try preserve(offer, edits: offer.edits, in: backup, beforeCompletion: beforeCompletion)
        }
        return RoundLimitReview(project: flow.id, backup: saved?.folder ?? backup, flow: flow, state: offer.state, saved: saved)
    }

    private func preserve(_ offer: Proposal, edits: [Edit], in backup: URL,
                          beforeCompletion: () throws -> Void = {}) throws -> RoundFileArchive {
        guard let round = flow.activeRound else { throw WorkspaceError.invalidPhase }
        return try RoundFileArchive(location: backup, project: flow.id, round: round.id,
                                    task: offer.state.task, work: offer.state.work, edits: edits, copies: rounds.copies,
                                    preserveReplacementMetadata: offer.state.task != nil, conflicts: offer.conflicts,
                                    review: offer.state.task == nil ? nil : offer.state.fingerprint,
                                    beforeCompletion: beforeCompletion)
    }

    /// Inspect again after the dialog and after copying. No action is
    /// committed by the answer to a different or stale question.
    func resolve(_ review: RoundLimitReview, action: RoundLimitReview.Action, indices: [Int],
                 afterFile: () throws -> Void = {}) throws {
        guard review.flow == flow, review.backup.deletingLastPathComponent().deletingLastPathComponent()
            .standardizedFileURL.path.utf8.elementsEqual(root.standardizedFileURL.path.utf8),
              let offer = try proposal(), offer.state == review.state else { throw WorkspaceError.invalidPhase }
        let saved: RoundFileArchive
        let selected: [Edit]
        let pending = offer.state.pending
        if let archive = review.saved {
            guard pending != nil, indices.isEmpty else { throw WorkspaceError.invalidPhase }
            if let conflicts = offer.conflicts {
                guard (action == .useProposal && conflicts.canUseProposal) || (action == .useRound && conflicts.canUseRound)
                else { throw WorkspaceError.invalidPhase }
            } else {
                guard action == .withdraw || action == .keep else { throw WorkspaceError.invalidPhase }
            }
            saved = archive
            selected = offer.edits
        } else {
            guard pending == nil, action == .reduce, !indices.isEmpty, Set(indices).count == indices.count,
                  indices.allSatisfy(offer.edits.indices.contains) else { throw WorkspaceError.invalidPhase }
            selected = indices.sorted().map { offer.edits[$0] }
            saved = try preserve(offer, edits: selected, in: review.backup)
            try afterBackup()
        }
        guard try proposal()?.state == offer.state else { throw WorkspaceError.invalidPhase }
        let target = try WorkspaceDirectory(offer.state.work, copies: rounds.copies)
        try saved.check(in: target)
        func apply() throws {
            if action == .withdraw || action == .reduce {
                try saved.restore(in: target, afterFile: afterFile)
            }
        }
        if let pending {
            try saved.settle(pending, action: action, apply: apply)
        } else {
            guard let round = flow.activeRound, let plan = flow.plan else { throw WorkspaceError.invalidPhase }
            for task in plan.tasks(in: round) where task.status != .done && tasks.wasInterrupted(task.id) {
                if try hasReceipt(task.id, round: round.id) { continue }
                try InterruptedTaskMerge.reducing(task: task.id, tasks: tasks, work: offer.state.work, edits: selected)
            }
            try apply()
        }
    }
}

@MainActor
extension ProjectFlowCoordinator {
    /// The draft would delete or replace a file the owner just restored. Only
    /// a later Continue may start the task again, once the draft is safe.
    func preserveOverlappingTask(_ id: UUID, round: UUID, task: UUID, files: [String],
                                 in workspace: ProjectWorkspace) throws {
        guard let index = flowIndex(id), state.storageAvailable, let store = state.persistence,
              let active = archive.projectFlows[index].activeRound, active.id == round,
              let current = self.task(id, task), current.roundKey == active.key, current.status == .fixing
        else { throw WorkspaceError.invalidPhase }
        let marker = try workspace.tasks.checkedDirectory(task).appendingPathComponent("interrupted.json")
        let revision = try DeskRecovery.journalSnapshot(marker).revision
        let backup = try TaskConflictBackup(tasks: workspace.tasks, root: store.root)
            .save(archive.projectFlows[index], round: round, task: task)
        guard try DeskRecovery.journalSnapshot(marker).revision == revision else { throw WorkspaceError.invalidPhase }
        let previous = archive
        guard editTask(id, task, {
            $0.status = .failed
            $0.failedAt = nil
            $0.retryOnCurrentRound = revision.digest
            $0.error = FailureNote.taskCopyConflict.text(files.prefix(5).joined(separator: "、"), backup.path)
        }) else { throw WorkspaceError.invalidPhase }
        guard state.persistConfirmed() else {
            archive = previous
            throw WorkspaceError.invalidPhase
        }
    }

    private func limitRecovery(_ id: UUID) throws -> ProjectLimitRecovery? {
        guard let index = flowIndex(id) else { throw WorkspaceError.invalidPhase }
        let flow = archive.projectFlows[index]
        guard flow.step == .executing, flow.canContinue else { return nil }
        guard canReviewLimit, let root = state.persistence?.root, let workspace = try reviewWorkspace(id)
        else { throw WorkspaceError.invalidPhase }
        #if os(Windows)
        try state.persistence?.projectJournal.requireRestoredCopies(id, in: archive)
        #endif
        try ProjectWriteRecovery(root: root, flow: flow).requireClear()
        return ProjectLimitRecovery(flow: flow, workspace: workspace, root: root)
    }

    package func reviewRoundLimit(_ id: UUID) throws -> RoundLimitReview? {
        let question = try limitRecovery(id)?.review(reusing: lastLimitReview)
        lastLimitReview = question?.uncertain == true ? question : nil
        return question
    }

    package func resolveRoundLimit(_ review: RoundLimitReview, action: RoundLimitReview.Action, indices: [Int] = []) throws {
        defer { lastLimitReview = nil }
        guard let recovery = try limitRecovery(review.project) else { throw WorkspaceError.invalidPhase }
        try recovery.resolve(review, action: action, indices: indices)
    }
}
