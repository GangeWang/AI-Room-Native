import Foundation

/// The saved command rooms, and the last thing that kept one from going ahead.
@MainActor
final class CommandRoomRecords {
    /// Called before `lastError` changes. Rooms change through the saved state, which reports its own changes.
    var onChange: (() -> Void)?
    private(set) var lastError: CommandRoomIssue? { willSet { onChange?() } }
    let state: ArchiveState
    private var pendingSave: Task<Void, Never>?

    init(state: ArchiveState) { self.state = state }

    var archive: SavedState {
        get { state.archive }
        set { state.archive = newValue }
    }
    var language: InterfaceLanguage { archive.settings.language }
    var rooms: [CommandRoom] { archive.commandRooms.rooms }
    func room(_ id: UUID) -> CommandRoom? { rooms.first { $0.id == id } }

    /// False when the room is no longer saved.
    func update(_ room: CommandRoom) -> Bool {
        guard let index = archive.commandRooms.rooms.firstIndex(where: { $0.id == room.id }) else { return false }
        archive.commandRooms.rooms[index] = room
        return true
    }

    // MARK: Errors

    func issue(_ kind: CommandRoomIssue.Kind) -> CommandRoomIssue { CommandRoomIssue(kind: kind, language: language) }

    @discardableResult
    func fail(_ kind: CommandRoomIssue.Kind) -> CommandRoomIssue {
        let failure = issue(kind)
        lastError = failure
        return failure
    }

    func clearError() { lastError = nil }

    // MARK: Saving

    func checkStorage() -> Bool {
        guard state.storageAvailable else {
            fail(.storageUnavailable)
            return false
        }
        return true
    }

    /// Saves now, and says whether it worked: nothing irreversible starts before that.
    func checkpoint() -> Bool {
        guard checkStorage() else { return false }
        do {
            try state.saveArchive()
            clearError()
            return true
        } catch {
            fail(.saveFailed(detail: error.localizedDescription))
            return false
        }
    }

    /// Rooms change with every log line; saving waits a moment so a burst is written once.
    func scheduleSave() {
        guard pendingSave == nil else { return }
        pendingSave = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 500_000_000) }
            catch { return }
            self?.saveNow()
        }
    }

    /// A host can quit or replace its archive before the half-second timer fires.
    /// Do not turn a request to flush into a rewrite of an idle or suspended store.
    func flushPendingSave() {
        // A rescue copy uses memory. Leave the scheduled write free to retry.
        guard !state.lastSaveFailed, takePendingSave() else { return }
        state.saveBeforeCopy()
    }

    /// Quit can fold both the room and the editor into a single write.
    func takePendingSave() -> Bool {
        guard state.storageAvailable, pendingSave != nil else { return false }
        dropPendingSave()
        return true
    }

    func dropPendingSave() {
        pendingSave?.cancel()
        pendingSave = nil
    }

    func saveNow() {
        dropPendingSave()
        state.persist()
    }
}
