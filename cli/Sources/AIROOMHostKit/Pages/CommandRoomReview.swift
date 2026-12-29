import AIROOMCore
import AIROOMIdentity
import AIROOMWording
import Foundation

/// Handing a branch back. The owner first sees what would go; the plan they saw stays here and is
/// the one that is carried out, or refused when the branch has moved on since.
@MainActor
final class CommandRoomReview {
    struct Commit: Encodable, Equatable { let hash: String, subject: String, member: String }
    struct Plan: Encodable, Equatable {
        let branch: String, destinations: [String], commits: [Commit], files: [String]
        let branchExists: Bool, uncommitted: [String], ignoredNotice: String?
        let canPush: Bool, canOpenPullRequest: Bool, cleanupOnly: Bool, gitDataOnly: Bool
    }
    struct Content: Encodable, Equatable {
        /// Names what is shown. An answer to an older one is refused.
        let number: Int
        let plan: Plan?, problem: String?
        /// What is different from what the owner confirmed. Nothing was handed back yet.
        let changes: String?
        /// The branch would go somewhere else now, so whether to push has to be chosen again.
        let asksAboutPushAgain: Bool
        let title: String, body: String, isLoading: Bool, isDelivering: Bool
    }

    private struct Session {
        var number: Int
        var plan: CommandDeliveryPlan?, problem: String?, changes: String?
        var asksAboutPushAgain = false
        var title = "", body = ""
        var isLoading = true
    }
    private struct Answer: Decodable {
        let room: UUID, number: Int, push: Bool, openPullRequest: Bool, title: String, body: String
        let gitDataOnly: Bool?
    }
    private struct Outcome: Encodable { let isDelivered: Bool }

    private let door: CommandRoomDoor
    private var sessions: [UUID: Session] = [:]
    private var lastNumber = 0
    private var hub: CommandRoomHub { door.hub }

    init(door: CommandRoomDoor) { self.door = door }

    func add(to commands: HostCommands) {
        commands.onLater("commandRooms.review") { [self] (with: CommandRoomDoor.Which) in try await look(with.room); return Nothing() }
        commands.on("commandRooms.closeReview") { [self] (with: CommandRoomDoor.Which) in
            guard sessions[with.room] != nil else { throw door.refusal(.reviewChanged) }
            guard !door.leaving.contains(with.room) else { throw door.refusal(.busy) }
            sessions[with.room] = nil
            door.changed()
        }
        commands.onLater("commandRooms.deliver") { [self] (with: Answer) in Outcome(isDelivered: try await deliver(with)) }
    }

    /// Nil while the owner is not looking at what the room would hand back.
    func content(_ room: CommandRoom) -> Content? {
        guard let session = sessions[room.id] else { return nil }
        let words = door.words
        return Content(number: session.number, plan: session.plan.map { plan in
            Plan(branch: plan.branch, destinations: plan.pushDestinations,
                 commits: plan.commits.map { Commit(hash: String($0.hash.prefix(8)), subject: $0.subject, member: $0.member) }, files: plan.files,
                 branchExists: plan.branchExists, uncommitted: plan.uncommitted,
                 ignoredNotice: plan.ignored.isEmpty ? nil : CommandRoomReplies.ignoredWorktreeNotice(plan.ignored, english: words.language == .english),
                 canPush: plan.remote != nil, canOpenPullRequest: plan.canOpenPullRequest, cleanupOnly: plan.cleanupOnly,
                 gitDataOnly: plan.gitDataOnly)
        }, problem: session.problem, changes: session.changes, asksAboutPushAgain: session.asksAboutPushAgain,
        title: session.title, body: session.body, isLoading: session.isLoading, isDelivering: door.leaving.contains(room.id))
    }

    private func nextNumber() -> Int { lastNumber += 1; return lastNumber }

    private func look(_ id: UUID) async throws {
        let room = try door.room(id)
        guard !door.leaving.contains(id) else { throw door.refusal(.busy) }
        guard hub.canDeliver(id) else { throw door.refusal(.nothingToDeliver) }
        let number = nextNumber()
        sessions[id] = Session(number: number)
        door.changed()
        let result = await hub.deliveryPlan(id)
        // Closed or asked for again meanwhile.
        guard sessions[id]?.number == number else { return }
        defer { door.changed() }
        sessions[id]?.isLoading = false
        switch result {
        case .success(let plan):
            sessions[id]?.plan = plan
            sessions[id]?.title = NamePresentation(language: door.words.language).commandRoom(room.title)
            sessions[id]?.body = hub.pullRequestBody(id, plan: plan)
        case .failure(let error):
            let words = door.words.commandFailure(error)
            sessions[id]?.problem = words
            throw HostError("shownInRoom", words)
        }
    }

    /// False when the branch is not what the owner saw. The new state is shown and nothing went out.
    private func deliver(_ with: Answer) async throws -> Bool {
        _ = try door.room(with.room)
        guard !door.leaving.contains(with.room) else { throw door.refusal(.busy) }
        guard let session = sessions[with.room], session.number == with.number, let plan = session.plan else { throw door.refusal(.reviewChanged) }
        guard plan.gitDataOnly == (with.gitDataOnly == true) else { throw door.refusal(.reviewChanged) }
        guard hub.canDeliver(with.room), !plan.commits.isEmpty else { throw door.refusal(.nothingToDeliver) }
        guard !with.push || plan.remote != nil else { throw door.refusal(.noRemote) }
        guard !with.openPullRequest || with.push && plan.canOpenPullRequest else { throw door.refusal(.noPullRequest) }
        let title = with.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !with.openPullRequest || !title.isEmpty else { throw door.refusal(.noTitle) }
        sessions[with.room]?.problem = nil
        let result = await door.mark(\.leaving, with.room) {
            await hub.deliver(with.room, approved: plan, push: with.push, openPullRequest: with.openPullRequest, title: title, body: with.body)
        }
        defer { door.changed() }
        switch result {
        case .delivered:
            sessions[with.room] = nil
            return true
        case .previewChanged(let updated):
            sessions[with.room]?.number = nextNumber()
            sessions[with.room]?.plan = updated
            sessions[with.room]?.changes = door.words.commandChanges(from: plan, to: updated)
            sessions[with.room]?.asksAboutPushAgain = updated.pushDestinations != plan.pushDestinations
            return false
        case .failed(let issue):
            let words = door.words.commandIssue(issue)
            sessions[with.room]?.problem = words
            throw HostError("shownInRoom", words)
        }
    }
}
