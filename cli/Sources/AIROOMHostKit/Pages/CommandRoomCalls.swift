import AIROOMCore
import AIROOMIdentity
import Foundation

/// Making, running and ending a command room, and the owner's answers to what it asks.
@MainActor
struct CommandRoomCalls {
    let door: CommandRoomDoor
    private var hub: CommandRoomHub { door.hub }

    private struct New: Decodable {
        let title: String, goal: String, folder: String, commander: MemberID, members: [MemberID], budget: Int
    }
    private struct Made: Encodable { let room: UUID }
    private struct Text: Decodable { let room: UUID, text: String }
    private struct Budget: Decodable { let room: UUID, limit: Int }
    private struct Folder: Decodable { let room: UUID, folder: String }
    /// `content` is what the owner was looking at; see `CommandRoomContent.Approval`.
    private struct Decision: Decodable { let room: UUID, approval: UUID, content: String, approve: Bool, budgetLimit: Int? }
    private struct Upgraded: Encodable { let project: UUID }

    func add(to commands: HostCommands) {
        commands.onAsk("commandRooms.create") { (with: New) in Made(room: try create(with)) }
        commands.onLater("commandRooms.start") { (with: CommandRoomDoor.Which) in
            let room = try door.liveRoom(with.room)
            guard !door.starting.contains(room.id), !hub.isInitializing(room.id) else { throw door.refusal(.alreadyStarting) }
            guard room.status != .running || !hub.isOpen(room.id) else { throw door.refusal(.alreadyRunning) }
            hub.clearError()
            await door.mark(\.starting, room.id) { await hub.start(room.id) }
            try checkStart(of: room.id)
            return Nothing()
        }
        commands.onLater("commandRooms.initialize") { (with: Folder) in
            let room = try door.liveRoom(with.room)
            // The question named a folder; the answer is for that one only.
            guard hub.pendingRepository == room.id, room.folder == with.folder else { throw door.refusal(.noQuestion) }
            hub.clearError()
            try await door.mark(\.starting, room.id) {
                guard let work = hub.initializeRepository(room.id) else { throw door.refusal(.notStarted) }
                await work.value
            }
            try checkStart(of: room.id)
            return Nothing()
        }
        commands.on("commandRooms.leaveUninitialized") { (with: CommandRoomDoor.Which) in
            guard hub.pendingRepository == with.room else { throw door.refusal(.noQuestion) }
            hub.cancelRepositoryInitialization()
        }
        commands.on("commandRooms.pause") { (with: CommandRoomDoor.Which) in
            let room = try door.liveRoom(with.room, pausing: true)
            guard room.status == .running, hub.isOpen(room.id) else { throw door.refusal(.notRunning) }
            hub.pause(room.id)
            guard hub.room(room.id)?.status == .paused else { throw door.refusal(.notChanged) }
        }
        commands.on("commandRooms.stop") { (with: CommandRoomDoor.Which) in
            let room = try door.roomToInterrupt(with.room)
            guard hub.hasWorkToStop(room.id) else { throw door.refusal(.nothingToStop) }
            hub.stop(room.id)
        }
        commands.on("commandRooms.end") { (with: CommandRoomDoor.Which) in
            let room = try door.liveRoom(with.room)
            hub.end(room.id)
            guard hub.room(room.id)?.status == .stopped else { throw door.refusal(.notChanged) }
        }
        commands.on("commandRooms.send") { (with: Text) in
            let room = try door.liveRoom(with.room)
            guard !with.text.allSatisfy(\.isWhitespace) else { throw door.refusal(.nothingToSay) }
            hub.send(room.id, with.text)
            guard let now = hub.room(room.id), now.entries.count > room.entries.count else { throw door.refusal(.notSent) }
        }
        commands.on("commandRooms.setBudget") { (with: Budget) in
            let room = try door.liveRoom(with.room)
            hub.setBudget(room.id, limit: with.limit)
            guard hub.room(room.id)?.budget.limit == with.limit else { throw door.refusal(.notChanged) }
        }
        commands.onLater("commandRooms.decide") { (with: Decision) in try await decide(with); return Nothing() }
        commands.on("commandRooms.clearError") { (_: Nothing) in hub.clearError() }
        commands.onLater("commandRooms.upgrade") { (with: CommandRoomDoor.Which) in
            let room = try door.room(with.room)
            guard !door.leaving.contains(room.id) else { throw door.refusal(.busy) }
            guard hub.canUpgrade(room.id) else { throw door.refusal(.cannotUpgrade) }
            hub.clearError()
            await door.mark(\.leaving, room.id) { await hub.upgradeToProject(room.id) }
            guard let project = hub.room(room.id)?.project else {
                try door.throwIssue()
                throw door.refusal(.cannotUpgrade)
            }
            return Upgraded(project: project)
        }
    }

    private func create(_ new: New) throws -> UUID {
        try door.canEdit()
        let goal = new.goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = (new.folder.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard !folder.isEmpty else { throw door.refusal(.noFolder) }
        // A room cannot be deleted, so one that could never start is better not made.
        var isFolder: ObjCBool = false
        guard (folder as NSString).isAbsolutePath, FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else {
            throw door.refusal(.noSuchFolder)
        }
        guard !goal.isEmpty else { throw door.refusal(.noGoal) }
        let members = hub.enabledMemberIDs.filter(new.members.contains)
        guard !members.isEmpty, members.count == Set(new.members).count else { throw door.refusal(.noMembers) }
        guard hub.enabledMemberIDs.contains(new.commander), hub.canCommand(new.commander) else { throw door.refusal(.cannotCommand) }
        hub.clearError()
        guard let id = hub.create(title: new.title, goal: goal, folder: folder, commander: new.commander, members: members, budgetLimit: max(0, new.budget)) else {
            // The form shows it. No room is there to show it as well.
            let why = hub.lastError.map(door.words.commandIssue)
            hub.clearError()
            throw why.map { HostError("notCreated", $0) } ?? door.refusal(.closed)
        }
        return id
    }

    /// Starting ends well in three ways: the room works, asks for a repository, or asks for more budget.
    private func checkStart(of id: UUID) throws {
        try door.throwIssue()
        guard hub.pendingRepository != id, let room = hub.room(id), room.status != .running,
              !room.pendingApprovals.contains(where: { $0.reason == .budgetExhausted }) else { return }
        throw door.refusal(.notStarted)
    }

    private func decide(_ with: Decision) async throws {
        let room = try door.liveRoom(with.room)
        guard let approval = room.pendingApprovals.first(where: { $0.id == with.approval }) else { throw door.refusal(.alreadyDecided) }
        guard !door.deciding.contains(approval.id) else { throw door.refusal(.busy) }
        guard CommandRoomContent.content(of: approval) == with.content else { throw door.refusal(.approvalChanged) }
        var limit: Int?
        if with.approve {
            switch approval.action {
            case .spend:
                // With no more than was used, the room would only stop again.
                guard let wanted = with.budgetLimit, wanted == 0 || wanted > room.budget.used else { throw door.refusal(.budgetTooLow) }
                limit = wanted
            case .push, .openPullRequest: throw door.refusal(.needsReview)
            case .commit, .touch: break
            }
        }
        hub.clearError()
        await door.mark(\.deciding, approval.id) {
            await hub.decide(room.id, approval: approval.id, approve: with.approve, budgetLimit: limit)
        }
        try door.throwIssue()
        guard let now = hub.room(room.id) else { throw door.refusal(.noSuchRoom) }
        // What the room wrote down meanwhile says why it went another way.
        let said = now.entries.dropFirst(room.entries.count).last { $0.kind == .system || $0.kind == .approval }
            .map { door.words.commandLine($0, of: nil) }
        let decision = now.approvals.first { $0.id == approval.id }?.decision
        guard decision == (with.approve ? .approved : .rejected) else {
            throw HostError("notDecided", said ?? door.words.commandRefusal(.notDecided))
        }
        if limit != nil, now.status != .running { throw HostError("notStarted", said ?? door.words.commandRefusal(.notStarted)) }
    }
}
