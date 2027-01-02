import Foundation

/// Deletes a project, and brings back or dismisses one whose deletion stopped part-way. The
/// receipt, the saved state and the copies change in an order that never loses unaccepted work.
/// The caller makes sure no project is running.
@MainActor
struct ProjectRemoval {
    let state: any SavedStateHolding
    let report: @MainActor (ProjectReport?) -> Void
    /// Moves the project's copies out of the way.
    let moveToTrash: (URL) throws -> Void

    private var archive: SavedState {
        get { state.archive }
        nonmutating set { state.archive = newValue }
    }
    private var writableStore: LocalStateStore? { state.storageAvailable ? state.persistence : nil }
    var isAvailable: Bool { writableStore != nil }

    func interrupted() throws -> [InterruptedProject] {
        try writableStore?.projectJournal.pending(in: archive) ?? []
    }

    func dismiss(_ item: InterruptedProject) throws {
        guard let store = writableStore else { throw CocoaError(.fileWriteNoPermission) }
        try store.projectJournal.dismiss(item, in: archive)
    }

    func restore(_ id: UUID) throws {
        guard let store = writableStore else { throw CocoaError(.fileWriteNoPermission) }
        let updated = try store.projectJournal.restoring(id, into: archive)
        try store.saveCandidate(updated)
        archive = updated
        try? store.projectJournal.clear(id)
    }

    /// Save the proposed removal before moving any unaccepted work. The usual
    /// persist() can skip a write and does not tell us whether it succeeded.
    func delete(_ id: UUID) -> Bool {
        guard let index = archive.projectFlows.firstIndex(where: { $0.id == id }) else { return false }
        guard let store = writableStore else {
            report(.storageUnavailable)
            return false
        }
        let journal = store.projectJournal
        let copies = journal.copies(id)
        let hasCopies: Bool
        let flow = archive.projectFlows[index]
        do {
            try store.writes.requireIdle()
            try ProjectWriteRecovery(root: store.root, flow: flow).requireClear()
            hasCopies = try journal.begin(flow, room: archive.rooms.first { $0.id == flow.roomID }, in: archive)
        } catch {
            report(.locatingCopiesFailed(error))
            return false
        }
        var updated = archive
        let removed = updated.projectFlows.remove(at: index)
        if let roomID = removed.roomID { updated.rooms.removeAll { $0.id == roomID } }
        do { try store.saveCandidate(updated) }
        catch {
            if hasCopies { try? journal.clear(id) }
            report(.savingDeletionFailed(error))
            return false
        }
        do {
            if hasCopies { try moveToTrash(journal.verifiedCopies(id)) }
        } catch let moveError {
            // The in-memory archive still holds the project and its room.
            do { try store.saveCandidate(archive) }
            catch {
                report(.restoringDeletionFailed(copies: copies, cause: error))
                return false
            }
            try? journal.clear(id)
            report(.movingCopiesFailed(moveError))
            return false
        }
        archive = updated
        if hasCopies { try? journal.finishDeletion(id) }
        return true
    }
}
