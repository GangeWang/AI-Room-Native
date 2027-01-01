import Foundation

/// Preserve the whole draft, including the old side of every pending
/// deletion. The backup is never an input to the retry's merge.
struct TaskConflictBackup {
    let tasks: WorkspaceStaging
    let root: URL

    func save(_ flow: ProjectFlow, round: UUID, task: UUID) throws -> URL {
        let parent = root.appendingPathComponent("round-recovery", isDirectory: true)
        let copies = tasks.copies
        guard !copies.overlaps(parent.resolvingSymlinksInPath(),
                               URL(fileURLWithPath: flow.folder).resolvingSymlinksInPath())
        else { throw WorkspaceError.unsafeFile(parent.path) }
        try tasks.requireFinished(task)
        try tasks.requireNoWriteBack(task)
        let work = tasks.workingDirectory(task)
        let draft = try tasks.inventory(work)
        let start = try tasks.inventory(tasks.baselineDirectory(task))
        let changed = Set(try WorkspaceStaging.compare(start, draft).map(\.path))
        let edits = Set(draft.keys).union(changed).sorted().map { path in
            WorkspaceDirectory.Edit(path: path, before: draft[path], after: changed.contains(path) ? start[path] : nil)
        }
        let saved = try RoundFileArchive.retainedTask(in: parent, project: flow.id, round: round, task: task,
                                                      edits: edits, copies: copies)
            ?? RoundFileArchive(location: parent.appendingPathComponent(UUID().uuidString, isDirectory: true),
                                project: flow.id, round: round, task: task, work: work, edits: edits,
                                copies: copies, preserveReplacementMetadata: true)
        guard try tasks.inventory(work) == draft else { throw WorkspaceError.invalidPhase }
        try saved.check(in: WorkspaceDirectory(work, copies: copies))
        return saved.folder
    }
}
