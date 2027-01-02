import AIROOMFiles
import Foundation

/// A conflict is never an undo authorization. The before/after pair shown
/// in the archive is the live round and the task baseline. A third slot
/// records the member's proposal, including an explicit deletion.
struct ProjectConflictVersions {
    typealias Edit = WorkspaceDirectory.Edit
    let baseline: URL
    let draft: URL
    let directories: [TransactionFiles.Entry]
    let alternatives: [Data: Edit] // draft -> live round
    /// Include these drafts in the question's fingerprint, never in the authority to replace them.
    let matchingDrafts: [Edit]
    let canUseRound: Bool
    let canUseProposal: Bool
    let protected: Bool

    static func inspect(_ edits: [Edit], conflicts: [String], target: WorkspaceDirectory,
                        work: URL, task: UUID, tasks: WorkspaceStaging, rounds: WorkspaceStaging)
        throws -> (versions: Self, review: [Edit]) {
        let keys = Set(conflicts.map { Data($0.utf8) })
        let contested = edits.filter { keys.contains(Data($0.path.utf8)) }
        guard !keys.isEmpty, contested.count == keys.count else { throw WorkspaceError.invalidPhase }
        // The other installed edits stay in the round. Never include a
        // not-yet-installed proposal in the owner's decision.
        let installed = try target.recoveryEdits(edits.filter { !keys.contains(Data($0.path.utf8)) })
        var sources = [Data: URL]()
        let names = Set(conflicts).union(installed.map(\.path))
        let expected = keys.union(installed.map { Data($0.path.utf8) })
        try rounds.measure(work) { path, url, _ in
            guard names.contains(path) else { return }
            let key = Data(path.utf8)
            guard expected.contains(key), sources.updateValue(url, forKey: key) == nil
            else { throw WorkspaceError.unsafeFile(path) }
        }
        // recoveryEdits identifies matching bytes by the draft URL. The live
        // file can have its own permissions or download mark. Archive that file.
        var review = try installed.map { edit in
            let current = sources[Data(edit.path.utf8)]
            guard (current == nil) == (edit.before == nil), try target.holds(edit.before, at: edit.path)
            else { throw WorkspaceError.conflict([edit.path]) }
            return Edit(path: edit.path, before: current, after: edit.after)
        }
        var choices = [Data: Edit]()
        for change in contested {
            let key = Data(change.path.utf8), current = sources[key]
            guard try target.holds(current, at: change.path),
                  try !target.holds(change.before, at: change.path),
                  try !target.holds(change.after, at: change.path)
            else { throw WorkspaceError.conflict([change.path]) }
            review.append(Edit(path: change.path, before: current, after: change.before))
            choices[key] = Edit(path: change.path, before: change.after, after: current)
        }
        let stage = try tasks.checkedDirectory(task)
        let baseline = tasks.baselineDirectory(task), draft = tasks.workingDirectory(task)
        let files = TransactionFiles()
        let directories = try [stage, baseline, draft].map { url in
            guard let entry = try files.entry(at: url), entry.kind == .directory else {
                throw WorkspaceError.unsafeFile(url.path)
            }
            return entry
        }
        let canUseRound: Bool
        do {
            try tasks.checkMerge(in: draft, edits: Array(choices.values))
            canUseRound = true
        } catch WorkspaceError.exceedsLimit { canUseRound = false }
        #if os(Windows)
        let forBaseline = review.map { Edit(path: $0.path, before: $0.after, after: $0.before) }
        let baseAllowed = try WorkspaceDirectory.preservesMetadata(forBaseline, folder: baseline)
        let draftAllowed = try WorkspaceDirectory.preservesMetadata(Array(choices.values), folder: draft)
        #else
        let baseAllowed = true, draftAllowed = true
        #endif
        return (Self(baseline: baseline, draft: draft, directories: directories, alternatives: choices,
                     matchingDrafts: installed.map { Edit(path: $0.path, before: $0.before, after: nil) },
                     canUseRound: canUseRound && baseAllowed && draftAllowed, canUseProposal: baseAllowed,
                     protected: !baseAllowed || !draftAllowed), review)
    }

    /// Capture all three sides from the validated directories, never
    /// opening an old path or a file named by the archive index.
    func archive(_ edits: [Edit], from target: WorkspaceDirectory, in folder: URL, copies: WorkspaceCopies,
                 captured: Set<String>)
        throws -> (edits: [Edit], proposals: [Edit]) {
        let original = try WorkspaceDirectory(baseline, copies: copies)
        let member = try WorkspaceDirectory(draft, copies: copies)
        var saved: [Edit] = [], proposals: [Edit] = []
        for (i, edit) in edits.enumerated() {
            let current = try target.archive(edit.path, from: edit.before, to: folder.appendingPathComponent("before-\(i)"), captured: captured)
            let old = try original.archive(edit.path, from: edit.after, to: folder.appendingPathComponent("after-\(i)"), captured: captured)
            saved.append(Edit(path: edit.path, before: current, after: old))
            if let change = alternatives[Data(edit.path.utf8)] {
                let copy = try member.archive(edit.path, from: change.before, to: folder.appendingPathComponent("proposed-\(i)"), captured: captured)
                proposals.append(Edit(path: edit.path, before: copy, after: nil))
            }
        }
        return (saved, proposals)
    }

    func proposals(for edits: [Edit]) -> [Edit] {
        edits.compactMap { edit in
            alternatives[Data(edit.path.utf8)].map { Edit(path: $0.path, before: $0.before, after: nil) }
        }
    }
}
