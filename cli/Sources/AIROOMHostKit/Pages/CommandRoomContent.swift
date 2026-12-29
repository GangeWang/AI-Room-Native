import AIROOMCore
import AIROOMIdentity
import AIROOMWording
import Foundation

/// To put a saved line into words, it is compared with every line the app can write. A long log
/// would do that again at every change anywhere, so what was read before is remembered.
@MainActor
final class CommandRoomLines {
    private struct Known { let entry: CommandEntry, task: CommandTask?, language: InterfaceLanguage, text: String }
    private var known: [UUID: Known] = [:]

    func text(_ entry: CommandEntry, of task: CommandTask?, _ words: HostWords) -> String {
        if let before = known[entry.id], before.entry == entry, before.task == task, before.language == words.language { return before.text }
        let text = words.commandLine(entry, of: task)
        known[entry.id] = Known(entry: entry, task: task, language: words.language, text: text)
        return text
    }
}

/// One command room as the client draws it: its state, the log, the tasks and what waits for the owner.
@MainActor
struct CommandRoomContent {
    let door: CommandRoomDoor
    private let lines = CommandRoomLines()
    private var hub: CommandRoomHub { door.hub }

    init(door: CommandRoomDoor) { self.door = door }

    struct Room: Encodable, Equatable {
        /// preparing, running, paused, finished or stopped.
        let id: UUID, title: String, goal: String, status: String
        let commander: MemberID, branch: String, used: Int, limit: Int
        let hasEnded: Bool, isUpgraded: Bool
    }
    struct Controls: Encodable, Equatable {
        /// Working since the app was opened; without it, starting begins a new conversation.
        let isOpen: Bool
        let canPause: Bool, canStart: Bool, isStarting: Bool, canStop: Bool, canDeliver: Bool, canUpgrade: Bool
        let cleanupOnly: Bool
    }
    struct Delivery: Encodable, Equatable {
        let branch: String, head: String, isPushed: Bool, pullRequest: String?, compare: String?, isRetired: Bool, problems: [String]
    }
    /// Someone the room names. A member who is gone has a name but no look.
    struct Person: Encodable, Equatable { let id: MemberID, name: String, look: MemberLook? }
    struct Line: Encodable, Equatable, Identifiable {
        /// owner, commander, dispatch, taskResult, approval or system.
        let id: UUID, kind: String, author: MemberID?, body: String, at: Date
        /// How the task this line reports ended.
        let taskStatus: String?
    }
    struct Task: Encodable, Equatable, Identifiable {
        let id: UUID, member: MemberID, status: String, isFinished: Bool, instruction: String
        let held: [String], expected: [String], commits: [String], unclaimed: [String], result: String
    }
    struct Approval: Encodable, Equatable, Identifiable {
        /// `content` is everything the request says. The answer brings it back, and one that
        /// was given to something else is refused.
        let id: UUID, content: String
        /// commit, budget, handBack or other.
        let kind: String, title: String, reason: String, message: String?, member: MemberID?, isDeciding: Bool
    }
    struct Decided: Encodable, Equatable, Identifiable {
        /// approved, rejected or expired.
        let id: UUID, title: String, decision: String, at: Date?
    }

    static func content(of approval: CommandApproval) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return (try? encoder.encode(approval)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    func content(_ room: CommandRoom, review: CommandRoomReview.Content?) -> ViewContent {
        ViewContent(values: [
            "room": Room(id: room.id, title: NamePresentation(language: door.words.language).commandRoom(room.title), goal: room.goal,
                         status: room.status.rawValue, commander: room.commander, branch: room.branch, used: room.budget.used, limit: room.budget.limit,
                         hasEnded: CommandRoomDoor.hasEnded(room), isUpgraded: room.project != nil),
            "controls": controls(room), "delivery": room.delivery.map(delivery), "review": review,
            "people": people(room), "ownerName": hub.ownerName, "error": hub.lastError.map(door.words.commandIssue),
            "canEdit": door.permitsWork
        ], lists: [
            "log": ViewContent.list(log(room)), "tasks": ViewContent.list(tasks(room)),
            "approvals": ViewContent.list(room.pendingApprovals.map(approval(in: room))),
            "decided": ViewContent.list(decided(room))
        ])
    }

    private func controls(_ room: CommandRoom) -> Controls {
        let isOpen = hub.isOpen(room.id), hasEnded = CommandRoomDoor.hasEnded(room), isLeaving = door.leaving.contains(room.id)
        let isStarting = door.starting.contains(room.id) || hub.isInitializing(room.id)
        let runs = room.status == .running && isOpen
        return Controls(isOpen: isOpen, canPause: runs && !isLeaving,
                        canStart: !hasEnded && !runs && !isStarting && !isLeaving && !(room.status == .preparing && !room.branch.isEmpty),
                        isStarting: isStarting, canStop: !hasEnded && hub.hasWorkToStop(room.id),
                        canDeliver: hub.canDeliver(room.id), canUpgrade: hub.canUpgrade(room.id), cleanupOnly: room.isRetryingRecycle)
    }

    private func delivery(_ outcome: CommandDeliveryOutcome) -> Delivery {
        let log = CommandLogPresentation(language: door.words.language)
        return Delivery(branch: outcome.branch, head: String(outcome.head.prefix(8)), isPushed: outcome.pushed, pullRequest: outcome.pullRequestURL,
                        compare: outcome.compareURL, isRetired: outcome.retired, problems: outcome.problems.map(log.text))
    }

    private func people(_ room: CommandRoom) -> [Person] {
        var seen: Set<MemberID> = []
        let named = [room.commander] + room.members + room.tasks.map(\.member) + room.entries.compactMap(\.author)
        return named.filter { seen.insert($0).inserted }.map { Person(id: $0, name: hub.memberName($0), look: door.host.member($0).map(MemberLook.init)) }
    }

    private func log(_ room: CommandRoom) -> [Line] {
        let tasks = Dictionary(room.tasks.map { ($0.id, $0) }) { first, _ in first }
        let words = door.words
        return room.entries.map { entry in
            let task = entry.kind == .taskResult ? entry.taskID.flatMap { tasks[$0] } : nil
            return Line(id: entry.id, kind: entry.kind.rawValue, author: entry.author, body: lines.text(entry, of: task, words), at: entry.at, taskStatus: task?.status.rawValue)
        }
    }

    /// Open work first, then what ended last.
    private func tasks(_ room: CommandRoom) -> [Task] {
        let finished = room.tasks.filter(\.status.isFinished).sorted { ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt) }
        let log = CommandLogPresentation(language: door.words.language)
        return (room.tasks.filter { !$0.status.isFinished } + finished).map { task in
            Task(id: task.id, member: task.member, status: task.status.rawValue, isFinished: task.status.isFinished, instruction: task.instruction,
                 held: hub.heldFiles(room.id, task: task.id), expected: task.status.isFinished ? [] : task.declaredFiles,
                 commits: task.commits.map { String($0.prefix(7)) }, unclaimed: task.unclaimedChanges,
                 result: task.result.isEmpty ? "" : log.result(task.result, of: task))
        }
    }

    private func approval(in room: CommandRoom) -> (CommandApproval) -> Approval {
        let words = door.words
        return { approval in
            let kind = switch approval.action {
            case .commit: "commit"
            case .spend: "budget"
            case .push, .openPullRequest: "handBack"
            case .touch: "other"
            }
            return Approval(id: approval.id, content: Self.content(of: approval), kind: kind, title: words.commandApprovalTitle(approval),
                            reason: words.commandApprovalReason(approval), message: approval.message,
                            member: room.tasks.first { $0.id == approval.taskID }?.member, isDeciding: door.deciding.contains(approval.id))
        }
    }

    private func decided(_ room: CommandRoom) -> [Decided] {
        room.approvals.filter { $0.decision != nil }.sorted { ($0.decidedAt ?? $0.requestedAt) > ($1.decidedAt ?? $1.requestedAt) }.map {
            Decided(id: $0.id, title: door.words.commandApprovalTitle($0), decision: $0.decision?.rawValue ?? "", at: $0.decidedAt)
        }
    }
}
