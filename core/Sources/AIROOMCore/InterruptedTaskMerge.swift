import AIROOMFiles
import Foundation

/// Only an interrupted task's own contribution may be undone in the private round.
/// Resolve files from the two trusted copies, never from the journal's strings.
struct InterruptedTaskMerge {
    /// Publication boundaries where a competing recovery can replace either file.
    enum Checkpoint { case combined, staged, published, verified }

    private struct Record: Codable {
        struct Change: Codable {
            let path, before, after: String
        }
        let destination: String
        let edits: [Change]
        var kept: KeptTaskChanges.Note?

        /// Legacy projects used full UUIDs. Only the data root may have
        /// changed. Compare the recorded strings, never open a logged path.
        /// Rebase both attempts before comparing their overlapping entries.
        func local(to work: URL, stage: URL) -> Record? {
            if edits.isEmpty { return self }
            let unchanged = destination.utf8.elementsEqual(work.path.utf8)
            let project = stage.deletingLastPathComponent().deletingLastPathComponent()
            let round = work.deletingLastPathComponent()
            let ids = [project, round, stage].map(\.lastPathComponent)
            guard ids.allSatisfy({ UUID(uuidString: $0)?.uuidString == $0 }),
                  project.deletingLastPathComponent().lastPathComponent == "flows",
                  stage.deletingLastPathComponent().lastPathComponent == "tasks",
                  work.path.utf8.elementsEqual((project.path + "/rounds/" + ids[1] + "/work").utf8)
            else { return unchanged ? self : nil }
            let suffix = "/flows/" + ids[0] + "/rounds/" + ids[1] + "/work"
            guard destination.utf8.suffix(suffix.utf8.count).elementsEqual(suffix.utf8),
                  PathRules.posix.isAbsolute(destination) || PathRules.windows.isAbsolute(destination),
                  !destination.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
            else { return nil }
            let prefix = String(destination.dropLast(suffix.count))
            let former = prefix + "/flows/" + ids[0] + "/tasks/" + ids[2]
            // Foundation on macOS can give /tmp or /var for the destination
            // and the /private spelling when enumerating sources in the same
            // transaction. Never follow arbitrary links in an old path.
            func spelling(_ name: String) -> String {
                if name.hasPrefix("/private/tmp/") || name.hasPrefix("/private/var/") {
                    return String(name.dropFirst("/private".count))
                }
                return name
            }
            var mapped = [Change]()
            for edit in edits {
                let path = edit.path
                guard WorktreePath.normalize(path)?.utf8.elementsEqual(path.utf8) == true,
                      !edit.before.isEmpty || !edit.after.isEmpty else { return nil }
                func source(_ value: String, _ copy: String) -> String? {
                    if value.isEmpty { return "" }
                    let tail = "/" + copy + "/" + path
                    guard spelling(value).utf8.elementsEqual(spelling(former + tail).utf8) else { return nil }
                    return stage.path + tail
                }
                guard let before = source(edit.before, "baseline"), let after = source(edit.after, "work") else { return nil }
                mapped.append(Change(path: path, before: before, after: after))
            }
            return Record(destination: work.path, edits: mapped)
        }

        func indexed(at marker: URL) throws -> [Data: Change] {
            var recorded = [Data: Change]()
            for change in edits {
                let path = Data(change.path.utf8)
                guard recorded.updateValue(change, forKey: path) == nil else {
                    throw WorkspaceError.recoveryRequired(marker.path)
                }
            }
            return recorded
        }

        /// A second crash can leave a subset of the first attempt. Replaying the
        /// union after a crash between publication and unlink must be harmless.
        func combining(_ other: Record, at marker: URL) throws -> Record {
            let first = try indexed(at: marker)
            _ = try other.indexed(at: marker)
            var combined = edits
            for change in other.edits {
                if let earlier = first[Data(change.path.utf8)] {
                    guard earlier.before.utf8.elementsEqual(change.before.utf8),
                          earlier.after.utf8.elementsEqual(change.after.utf8) else {
                        throw WorkspaceError.recoveryRequired(marker.path)
                    }
                } else {
                    combined.append(change)
                }
            }
            return Record(destination: destination, edits: combined)
        }
    }

    private struct Journal {
        let url: URL
        let revision: DeskRecovery.JournalRevision
        let record: Record?

        init(_ url: URL, destination: URL) throws {
            let snapshot = try DeskRecovery.journalSnapshot(url)
            self.url = url
            revision = snapshot.revision
            // Forward progress does not require proof of ownership. Reverse
            // edits need a matching journal and a separate content check.
            let decoded = try? JSONDecoder().decode(Record.self, from: snapshot.data)
            record = decoded?.local(to: destination, stage: url.deletingLastPathComponent())
        }

        func check() throws {
            guard try DeskRecovery.journalSnapshot(url).revision == revision else {
                throw WorkspaceError.recoveryRequired(url.path)
            }
        }

        /// Keep the old marker until the new one has been written in full.
        func replacing(with next: Record, observe: (Checkpoint) throws -> Void = { _ in }) throws -> DeskRecovery.JournalRevision {
            let file = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            let data = try JSONEncoder().encode(next)
            try WorkspaceDirectory.writeJournal(data, to: file)
            let staged: DeskRecovery.JournalRevision
            do {
                staged = try DeskRecovery.journalSnapshot(file).revision
                try observe(.staged)
                try check()
                try FilePublication.publish(file, to: url)
            } catch {
                try? TransactionFiles().unlinkIfPresent(file)
                throw error
            }
            try observe(.published)
            let saved = try DeskRecovery.journalSnapshot(url)
            guard saved.revision == staged, saved.data == data else { throw WorkspaceError.recoveryRequired(url.path) }
            return saved.revision
        }
    }

    // Keep both pieces of incompatible evidence outside work and baseline.
    // The first preserved file also prevents a later retry from using just one
    // record to authorize undo. A successful merge discards the whole stage.
    private static let preserved = "unmerged.json"

    private static func reconcile(_ older: Journal, _ newer: Journal, copies: WorkspaceCopies,
                                  observe: (Checkpoint) throws -> Void) throws {
        let marker = older.url, journal = newer.url
        let files = TransactionFiles()
        guard older.record?.edits.isEmpty != true, newer.record?.edits.isEmpty != true else {
            throw WorkspaceError.recoveryRequired(marker.path)
        }
        // Combining inspects decoded values only. Never absorb filesystem or
        // publication errors as evidence of an incompatible log.
        if let first = older.record, let second = newer.record,
           let union = try? first.combining(second, at: marker) {
            try observe(.combined)
            try newer.check()
            let published = try older.replacing(with: union, observe: observe)
            try observe(.verified)
            guard try DeskRecovery.journalSnapshot(marker).revision == published else {
                throw WorkspaceError.recoveryRequired(marker.path)
            }
            try newer.check()
            try files.unlinkIfPresent(journal)
        } else {
            let stage = marker.deletingLastPathComponent()
            let saved = stage.appendingPathComponent(preserved)
            let unused = try files.entry(at: saved) == nil ? saved : stage.appendingPathComponent(UUID().uuidString)
            try older.check()
            try newer.check()
            try copies.move(journal, to: unused)
        }
    }

    /// The normal writer never journals an empty edit list. An empty marker
    /// means the over-budget task has already been withdrawn. Do not reinstall
    /// its stale copy even if another task has since made room for it.
    static func prepareRetry(in stage: URL, destination: URL, copies: WorkspaceCopies,
                             observe: (Checkpoint) throws -> Void = { _ in }) throws {
        let marker = stage.appendingPathComponent("interrupted.json")
        let journal = stage.appendingPathComponent("write-back.json")
        let files = TransactionFiles()
        if try files.entry(at: journal) != nil {
            let newer = try Journal(journal, destination: destination)
            if try files.entry(at: marker) == nil {
                try copies.move(journal, to: marker)
            } else {
                let older = try Journal(marker, destination: destination)
                try reconcile(older, newer, copies: copies, observe: observe)
            }
        }
        let pending = try Journal(marker, destination: destination)
        if pending.record?.edits.isEmpty == true { throw WorkspaceError.exceedsLimit(destination.path) }
    }

    private let task: UUID
    private let marker: URL
    private let revision: DeskRecovery.JournalRevision
    private let destination: URL
    private var kept: KeptTaskChanges.Note?
    private var keepWaiting = false

    /// A ready sibling may run while this task waits. Establish the reviewed
    /// starting point first, keeping the no-dispatch marker until new input.
    var awaitingSupplement: Self? {
        guard kept != nil else { return nil }
        var waiting = self
        waiting.keepWaiting = true
        return waiting
    }

    /// The saved retry may have committed just before the app stopped.
    /// Retire only that exact marker. Never replay the old draft over the round.
    func afterBackup(matching digest: Data?) -> Self? {
        guard kept != nil, digest == revision.digest else { return nil }
        var saved = self
        saved.kept = nil
        return saved
    }

    static func unwind(task: UUID, marker: URL, destination: URL,
                       changes: () throws -> (WorkspaceDirectory, [WorkspaceDirectory.Edit])) throws -> Self {
        let journal = try Journal(marker, destination: destination)
        if journal.record?.edits.isEmpty == true {
            return Self(task: task, marker: marker, revision: journal.revision, destination: destination, kept: journal.record?.kept)
        }
        let (target, edits) = try changes()
        let undo = try target.recoveryEdits(edits)
        try authorize(undo, record: journal.record, marker: marker)
        try journal.check()
        try target.recover(undo)
        // Retire the authorization even if the first write never reached disk.
        // A sibling may now independently make an identical change.
        let retired = try journal.replacing(with: Record(destination: destination.path, edits: []))
        return Self(task: task, marker: marker, revision: retired, destination: destination)
    }

    private static func authorize(_ undo: [WorkspaceDirectory.Edit], record: Record?, marker: URL) throws {
        let stage = marker.deletingLastPathComponent()
        if !undo.isEmpty, try TransactionFiles().entry(at: stage.appendingPathComponent(preserved)) != nil {
            throw WorkspaceError.recoveryRequired(marker.path)
        }
        let recorded = try undo.isEmpty ? [:] : record?.indexed(at: marker) ?? [:]
        // Directory enumeration may give /private/var where the stage used /var.
        // Compare only the two spellings supplied by the app, never resolve a logged path.
        func matches(_ value: String, _ file: URL?, in copy: String, path: String) -> Bool {
            guard let file else { return value.isEmpty }
            let expected = stage.appendingPathComponent(copy).appendingPathComponent(path)
            return value.utf8.elementsEqual(file.path.utf8) || value.utf8.elementsEqual(expected.path.utf8)
        }
        // Each reverse edit exchanges the original before and after.
        for edit in undo {
            guard let entry = recorded[Data(edit.path.utf8)],
                  matches(entry.before, edit.after, in: "baseline", path: edit.path),
                  matches(entry.after, edit.before, in: "work", path: edit.path) else {
                throw WorkspaceError.recoveryRequired(marker.path)
            }
        }
    }

    /// The read-only counterpart of prepareRetry. A question cannot consume
    /// either journal. If two attempts refer to the same sources we can
    /// still use ordinary automatic recovery.
    struct Pending: Equatable {
        let stage: URL
        let work: URL
        let revisions: [DeskRecovery.JournalRevision?]
        let automatic: Bool

        static func isRetired(stage: URL, work: URL) throws -> Bool {
            let marker = stage.appendingPathComponent("interrupted.json")
            let files = TransactionFiles()
            guard try files.entry(at: stage.appendingPathComponent("write-back.json")) == nil,
                  try files.entry(at: marker) != nil else { return false }
            return try Journal(marker, destination: work).record?.edits.isEmpty == true
        }

        static func inspect(stage: URL, work: URL, undo: [WorkspaceDirectory.Edit],
                            requiresDecision: Bool = false) throws -> Pending? {
            func load(_ name: String) throws -> Journal? {
                let file = stage.appendingPathComponent(name)
                guard try TransactionFiles().entry(at: file) != nil else { return nil }
                return try Journal(file, destination: work)
            }
            let first = try load("interrupted.json"), second = try load("write-back.json")
            guard let one = first ?? second else { throw WorkspaceError.invalidPhase }
            if one.record?.edits.isEmpty == true && second == nil { return nil }
            var combined = one.record
            if first != nil, let second {
                guard one.record?.edits.isEmpty != true, second.record?.edits.isEmpty != true else {
                    throw WorkspaceError.recoveryRequired(one.url.path)
                }
                combined = try? combined.flatMap { a in try second.record.map { try a.combining($0, at: one.url) } }
            }
            let automatic: Bool
            do {
                try authorize(undo, record: combined, marker: one.url)
                automatic = true
            } catch WorkspaceError.recoveryRequired { automatic = false }
            return Pending(stage: stage, work: work, revisions: [first?.revision, second?.revision], automatic: automatic && !requiresDecision)
        }

        /// The owner has reviewed a frozen copy of the ambiguous files.
        /// Publish the retired marker only after all selected edits finish.
        func settle(copies: WorkspaceCopies, keeping: [WorkspaceDirectory.Edit]?,
                    proposals: [WorkspaceDirectory.Edit] = [], takingRound: Bool = false, apply: () throws -> Void) throws {
            guard !automatic else { throw WorkspaceError.invalidPhase }
            let marker = stage.appendingPathComponent("interrupted.json")
            let other = stage.appendingPathComponent("write-back.json")
            for (file, expected) in zip([marker, other], revisions) {
                if let expected {
                    guard try DeskRecovery.journalSnapshot(file).revision == expected else { throw WorkspaceError.invalidPhase }
                } else if try TransactionFiles().entry(at: file) != nil { throw WorkspaceError.invalidPhase }
            }
            try prepareRetry(in: stage, destination: work, copies: copies)
            let active = try Journal(marker, destination: work)
            let kept = try keeping.map {
                try KeptTaskChanges(stage, copies: copies).confirmation($0, proposals: proposals, takingRound: takingRound)
            }
            try apply()
            guard try TransactionFiles().entry(at: other) == nil else { throw WorkspaceError.invalidPhase }
            // One publication commits both decisions. A crash before this
            // point must not leave an active Keep if the owner next undoes.
            _ = try active.replacing(with: Record(destination: work.path, edits: [], kept: kept))
        }
    }

    /// The owner may have to set aside part of what they kept before
    /// continuing. Store the expected reduction before touching those files.
    /// A partial reduction is distinguished by the live round contents.
    static func reducing(task: UUID, tasks: WorkspaceStaging, work: URL, edits: [WorkspaceDirectory.Edit]) throws {
        let stage = try tasks.checkedDirectory(task)
        let marker = stage.appendingPathComponent("interrupted.json")
        guard try TransactionFiles().entry(at: marker) != nil else { return }
        let current = try Journal(marker, destination: work)
        guard var record = current.record, record.edits.isEmpty, var kept = record.kept else { return }
        let selection = KeptTaskChanges(stage, copies: tasks.copies)
        guard try selection.reducing(edits, from: &kept) else { return }
        #if os(Windows)
        try selection.checkReduction(edits, note: kept, task: task, tasks: tasks)
        #endif
        record.kept = kept
        _ = try current.replacing(with: record)
    }

    enum Alignment { case baselineReduced, baselineSaved, workSaved }

    /// The archive must remember the copy and the delivered prefix first.
    func finish(in tasks: WorkspaceStaging, onOverlap: ((UUID, [String]) throws -> Void)? = nil,
                checkpoint: (Alignment) throws -> Void = { _ in }) throws {
        try tasks.requireNoWriteBack(task)
        guard try tasks.checkedDirectory(task).appendingPathComponent("interrupted.json") == marker,
              try DeskRecovery.journalSnapshot(marker).revision == revision else {
            throw WorkspaceError.recoveryRequired(marker.path)
        }
        if let kept {
            let alignment = KeptTaskChanges(marker.deletingLastPathComponent(), copies: tasks.copies)
            var expected = revision
            do {
                try alignment.align(kept, task: task, tasks: tasks, round: destination, expand: { updated in
                    let journal = try Journal(marker, destination: destination)
                    guard journal.revision == revision else { throw WorkspaceError.invalidPhase }
                    expected = try journal.replacing(with: Record(destination: destination.path, edits: [], kept: updated))
                }, checkpoint: checkpoint)
            } catch let overlap as KeptTaskChanges.Overlap {
                // The copies are still untouched. Do not stall a ready sibling
                // or discard a pending edit to manufacture space in the base.
                if keepWaiting { return }
                guard let onOverlap else { throw overlap.cause }
                try tasks.requireNoWriteBack(task)
                guard try Journal(marker, destination: destination).revision == expected else {
                    throw WorkspaceError.invalidPhase
                }
                try onOverlap(task, overlap.paths)
            }
            try tasks.requireNoWriteBack(task)
            let last = try Journal(marker, destination: destination)
            guard last.revision == expected else { throw WorkspaceError.invalidPhase }
            if keepWaiting {
                _ = try last.replacing(with: Record(destination: destination.path, edits: []))
                return
            }
        }
        try TransactionFiles().unlinkIfPresent(marker)
    }
}

/// Establish a new starting point for the kept portion of a task before
/// resuming it. Never write to the shared round or owner's folder here.
struct KeptTaskChanges {
    struct Overlap: Error {
        let paths: [String]
        let cause: WorkspaceError
    }

    struct Note: Codable {
        var paths: [Data: Data]
        var reduced: [Data: Data] = [:]
        // Only a confirmed choice may replace the interrupted task's draft.
        // Never read a path from the record. Nil keeps legacy records readable.
        var replaceDraft: [Data: Data]?
        /// Evidence of a reviewed proposal. This never permits replacing it.
        var keepDraft: [Data: Data]?
    }
    private let stage: URL
    private let copies: WorkspaceCopies

    init(_ stage: URL, copies: WorkspaceCopies) {
        self.stage = stage
        self.copies = copies
    }

    private func version(_ url: URL?) throws -> Data {
        guard let url else { return Data() } // An explicitly kept deletion.
        let content = try RecoveryIntegrity(snapshots: copies.snapshots).digest(url)
        #if os(Windows)
        return try content + RecoveryIntegrity.undoDetails(url)
        #else
        return content
        #endif
    }

    /// Capture the same versions the owner was shown, before the interrupted
    /// marker is retired. No path from the note is ever used to access a file.
    func confirmation(_ undo: [WorkspaceDirectory.Edit], proposals: [WorkspaceDirectory.Edit] = [],
                      takingRound: Bool = false) throws -> Note {
        var paths: [Data: Data] = [:]
        for edit in undo { paths[Data(edit.path.utf8)] = try version(edit.before) }
        var note = Note(paths: paths)
        if !proposals.isEmpty {
            var expected = [Data: Data]()
            for item in proposals { expected[Data(item.path.utf8)] = try version(item.before) }
            if takingRound { note.replaceDraft = expected }
            else { note.keepDraft = expected }
        }
        return note
    }

    func reducing(_ edits: [WorkspaceDirectory.Edit], from note: inout Note) throws -> Bool {
        var changed = false
        for edit in edits {
            let key = Data(edit.path.utf8)
            guard let kept = note.paths[key], try version(edit.before) == kept else { continue }
            note.reduced[key] = try version(edit.after)
            changed = true
        }
        return changed
    }

    #if os(Windows)
    /// A later reduction can turn an approved replacement into a deletion.
    /// Check both copies before recording it or moving any round file.
    func checkReduction(_ edits: [WorkspaceDirectory.Edit], note: Note, task: UUID, tasks: WorkspaceStaging) throws {
        for draft in [false, true] {
            let folder = draft ? tasks.workingDirectory(task) : tasks.baselineDirectory(task)
            let files = try tasks.inventory(folder)
            var projected: [WorkspaceDirectory.Edit] = []
            for edit in edits {
                let key = Data(edit.path.utf8)
                // For a kept replacement the ordinary alignment checks both
                // streams before writing and can save the draft for retry.
                // A deletion or an explicit replacement of a conflicting
                // proposal must still be safe before retiring this choice.
                if edit.after != nil, note.replaceDraft?[key] == nil { continue }
                guard let approved = note.paths[key], try version(edit.before) == approved,
                      let old = files[edit.path] else { continue }
                let actual = try version(old)
                if draft && actual != (note.replaceDraft?[key] ?? approved) { continue }
                if actual != note.reduced[key] {
                    projected.append(.init(path: edit.path, before: old, after: edit.after))
                }
            }
            guard try WorkspaceDirectory.preservesMetadata(projected, folder: folder)
            else { throw WorkspaceError.conflict(projected.map(\.path)) }
        }
    }
    #endif

    /// Replay only paths that were approved. A restart can see either copy
    /// already updated, but may never promote a new version of the round.
    func align(_ note: Note, task: UUID, tasks: WorkspaceStaging, round: URL,
               expand: (Note) throws -> Void, checkpoint: (InterruptedTaskMerge.Alignment) throws -> Void) throws {
        let base = tasks.baselineDirectory(task), draft = tasks.workingDirectory(task)
        let before = try tasks.inventory(base), after = try tasks.inventory(draft)
        let current = try tasks.inventory(round)
        let candidates = Set(before.keys).union(after.keys).union(current.keys)
        var replacements: [WorkspaceDirectory.Edit] = []
        var sync: [WorkspaceDirectory.Edit] = []
        var keptOverSibling: [(path: String, start: URL)] = []
        for path in candidates.sorted() {
            let key = Data(path.utf8)
            guard let approved = note.paths[key] else { continue }
            for files in [before, after, current] {
                if let i = files.index(forKey: path), !files[i].key.utf8.elementsEqual(path.utf8) {
                    throw WorkspaceError.unsafeFile(path)
                }
            }
            var start = current[path]
            var desired = try version(start)
            if desired != approved && desired != note.reduced[key] {
                // A task already waiting in an older save may not yet have
                // its starting point. Never adopt a sibling's later version.
                // The original task copy must still prove a reviewed version.
                let member = try version(after[path])
                guard member == approved || member == note.reduced[key] else {
                    // A third version chosen during review might have been
                    // superseded while the baseline was still over capacity.
                    // Preserve both copies instead of applying that old choice.
                    if member == note.replaceDraft?[key] || member == note.keepDraft?[key] {
                        throw Overlap(paths: [path], cause: .conflict([path]))
                    }
                    throw WorkspaceError.conflict([path])
                }
                start = after[path]
                desired = member
                // A sibling may also recreate a path the owner set aside.
                // Use the approved smaller version if we can still prove it
                // without opening an archived path or adopting that sibling.
                if let reduced = note.reduced[key], member != reduced {
                    if reduced.isEmpty {
                        start = nil
                        desired = reduced
                    } else if try version(before[path]) == reduced {
                        start = before[path]
                        desired = reduced
                    }
                }
                if let start { keptOverSibling.append((path, start)) }
            }
            if try version(before[path]) != desired {
                replacements.append(.init(path: path, before: before[path], after: start))
            }
            // If a reduction was only partly installed, keep the paths still
            // present. Never replace a proposal the member has since revised.
            let draftVersion = note.replaceDraft?[key] ?? approved
            if desired != draftVersion, try version(after[path]) == draftVersion {
                sync.append(.init(path: path, before: after[path], after: start))
            }
        }
        // Both projections must fit before the first write. Install decreases
        // first so even a process exit leaves an inventory we can reopen.
        var effective = note
        if !replacements.isEmpty {
            do { try tasks.checkMerge(in: base, edits: replacements) }
            catch WorkspaceError.exceedsLimit {
                // A sibling may have made room in the round by deleting or
                // shrinking something this task never touched. Carry only
                // those decreases into both copies, never a pending edit.
                var overlaps = [String]()
                for path in before.keys.sorted() {
                    let key = Data(path.utf8)
                    guard note.paths[key] == nil, let old = before[path] else { continue }
                    if let now = current[path], try copies.size(of: now) >= copies.size(of: old) { continue }
                    for files in [after, current] {
                        if let i = files.index(forKey: path), !files[i].key.utf8.elementsEqual(path.utf8) {
                            throw WorkspaceError.unsafeFile(path)
                        }
                    }
                    let prior = try version(old)
                    guard let proposed = after[path], try version(proposed) == prior else {
                        overlaps.append(path)
                        continue
                    }
                    effective.paths[key] = prior
                    effective.reduced[key] = try version(current[path])
                    replacements.append(.init(path: path, before: old, after: current[path]))
                    sync.append(.init(path: path, before: proposed, after: current[path]))
                }
                do { try tasks.checkMerge(in: base, edits: replacements) }
                catch WorkspaceError.exceedsLimit(let path) {
                    // A sibling may have freed space on a *kept* path. It
                    // cannot be carried into this task without replacing
                    // the owner's confirmed version. Count missing files
                    // too, including empty files at the file-count limit.
                    if overlaps.isEmpty {
                        for (name, start) in keptOverSibling {
                            if let now = current[name], try copies.size(of: start) <= copies.size(of: now) { continue }
                            overlaps.append(name)
                        }
                    }
                    guard !overlaps.isEmpty else { throw WorkspaceError.exceedsLimit(path) }
                    throw Overlap(paths: overlaps, cause: .exceedsLimit(path))
                }
            }
        }
        if !sync.isEmpty { try tasks.checkMerge(in: draft, edits: sync) }
        #if os(Windows)
        // A reduction must not silently transfer or discard the draft's
        // download stream. Route it to the same explicit retry as an
        // overlapping deletion, before even the baseline has been touched.
        let incompatible = try sync.filter { try changesMetadata($0, draft: true) }.map(\.path)
        if !incompatible.isEmpty {
            throw Overlap(paths: incompatible, cause: .conflict(incompatible))
        }
        #endif
        // Publish the two expected versions before either copy changes.
        // A restart must not mistake the remaining old draft for a new file.
        if effective.paths.count != note.paths.count { try expand(effective) }
        try update(replacements, in: base, note: effective, draft: false) {
            try checkpoint(.baselineReduced)
        }
        try checkpoint(.baselineSaved)
        try update(sync, in: draft, note: effective, draft: true)
        try checkpoint(.workSaved)
    }

    #if os(Windows)
    private func changesMetadata(_ edit: WorkspaceDirectory.Edit, draft: Bool) throws -> Bool {
        if draft, let before = edit.before, let after = edit.after,
           try RecoveryIntegrity.undoDetails(before) != RecoveryIntegrity.undoDetails(after) { return true }
        return false
    }
    #endif

    private func update(_ edits: [WorkspaceDirectory.Edit], in folder: URL, note: Note, draft: Bool,
                        afterDecreases: () throws -> Void = {}) throws {
        guard !edits.isEmpty else { return }
        let target = try WorkspaceDirectory(folder, copies: copies)
        let temp = stage.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try TransactionFiles().createPrivateDirectory(temp)
        defer { try? copies.remove(temp) }
        // Keep immutable expected bytes outside both inventories. In particular
        // a concurrently modified draft must not match itself by file name.
        let frozen = try target.snapshot(edits, inside: temp, preserveUnchangedPermissions: true,
                                         preserveReplacementMetadata: true)
        var smaller: [WorkspaceDirectory.Edit] = [], larger: [WorkspaceDirectory.Edit] = []
        for edit in frozen {
            let key = Data(edit.path.utf8)
            let planned = try version(edit.after)
            guard planned == note.paths[key] || planned == note.reduced[key] else {
                throw WorkspaceError.conflict([edit.path])
            }
            if draft {
                guard planned == note.reduced[key] || note.replaceDraft?[key] != nil,
                      try version(edit.before) == (note.replaceDraft?[key] ?? note.paths[key])
                else { throw WorkspaceError.conflict([edit.path]) }
            }
            #if os(Windows)
            // An existing baseline describes the starting bytes for the next
            // diff. ReplaceFile keeps that file's own streams. The member's
            // draft, in contrast, must not lose a mark or gain another one.
            if try changesMetadata(edit, draft: draft) {
                throw WorkspaceError.conflict([edit.path])
            }
            #endif
            let oldSize = try edit.before.map { try copies.size(of: $0) } ?? 0
            let newSize = try edit.after.map { try copies.size(of: $0) } ?? 0
            if edit.before != nil, newSize <= oldSize { smaller.append(edit) }
            else { larger.append(edit) }
        }
        try target.recover(smaller)
        if !smaller.isEmpty && !larger.isEmpty { try afterDecreases() }
        try target.recover(larger)
    }
}
