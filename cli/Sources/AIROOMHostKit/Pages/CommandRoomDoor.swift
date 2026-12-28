import AIROOMCore
import AIROOMIdentity
import AIROOMWording
import Foundation

/// What every command-room call checks first. The core ignores a call that does not fit the
/// moment; the client would take that for success, so here it is refused with a reason.
@MainActor
final class CommandRoomDoor {
    struct Which: Decodable { let room: UUID }

    enum Refusal: String {
        case closed, noSuchRoom, ended, busy, notChanged
        case noFolder, noSuchFolder, noGoal, noMembers, cannotCommand
        case alreadyRunning, alreadyStarting, notStarted, notRunning, nothingToStop, nothingToSay, notSent, noQuestion
        case alreadyDecided, approvalChanged, budgetTooLow, needsReview, notDecided
        case nothingToDeliver, reviewChanged, noRemote, noPullRequest, noTitle, cannotUpgrade
    }

    let host: WorkstationHost
    /// For what is kept here and not in the core, so the core reports no change of it.
    let changed: () -> Void
    /// Rooms whose start is not finished, and those on their way back to the owner or into a project.
    var starting: Set<UUID> = [], leaving: Set<UUID> = []
    /// Approvals whose answer is being carried out.
    var deciding: Set<UUID> = []

    init(host: WorkstationHost, changed: @escaping () -> Void) {
        self.host = host
        self.changed = changed
    }

    var hub: CommandRoomHub { host.commands }
    var words: HostWords { HostWords(host) }

    func refusal(_ why: Refusal) -> HostError { HostError(why.rawValue, words.commandRefusal(why)) }

    /// A command may start a process or change a repository. An in-memory
    /// archive cannot record its outcome, even if text edits are allowed.
    var permitsWork: Bool { host.isLoaded && host.unverifiedCopy == nil && host.storage.canPersist }

    func canEdit() throws {
        guard host.isLoaded, host.unverifiedCopy == nil else { throw refusal(.closed) }
        try host.mustBePersistent()
    }

    /// Interrupting an existing job must remain possible when storage fails.
    func roomToInterrupt(_ id: UUID) throws -> CommandRoom {
        guard let room = hub.room(id) else { throw refusal(.noSuchRoom) }
        return room
    }

    func room(_ id: UUID) throws -> CommandRoom {
        try canEdit()
        return try roomToInterrupt(id)
    }

    /// A room that can still work and that nothing else is taking away.
    @discardableResult
    func liveRoom(_ id: UUID, pausing: Bool = false) throws -> CommandRoom {
        let room = try pausing ? roomToInterrupt(id) : room(id)
        guard !Self.hasEnded(room) else { throw refusal(.ended) }
        guard !leaving.contains(id) else { throw refusal(.busy) }
        return room
    }

    static func hasEnded(_ room: CommandRoom) -> Bool { room.status == .stopped || room.status == .finished }

    /// Marks something as underway while `body` works on it, so that a second call is refused instead of lost.
    func mark<Answer>(_ set: ReferenceWritableKeyPath<CommandRoomDoor, Set<UUID>>, _ id: UUID, _ body: () async throws -> Answer) async rethrows -> Answer {
        self[keyPath: set].insert(id)
        changed()
        defer {
            self[keyPath: set].remove(id)
            changed()
        }
        return try await body()
    }

    /// Throws what the core said went wrong. The room shows it too, so the client need not say it twice.
    func throwIssue() throws {
        if let issue = hub.lastError { throw HostError("shownInRoom", issue.displayText) }
    }
}
