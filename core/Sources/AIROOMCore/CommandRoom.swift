import Foundation

// 指揮室 (command room): a commander member dispatches work to other members,
// who edit an AIROOM-owned git worktree on a `command-room/…` branch.
// Design: docs/COMMAND_ROOM.md. These are the saved records only.
//
// Fields added later must decode with `decodeIfPresent` and a default. A room
// that still fails to decode is kept as raw JSON by `CommandRoomList`.

public enum CommandRoomStatus: String, Codable, Sendable {
    case preparing, running, paused, finished, stopped
}

public enum CommandTaskStatus: String, Codable, CaseIterable, Sendable {
    case queued, running, waitingQuota, done, failed, cancelled
    /// Was running when the app quit; never re-sent by itself.
    case interrupted

    public var isFinished: Bool { [.done, .failed, .cancelled, .interrupted].contains(self) }
}

/// How many CLI calls the room may make. `limit == 0` means no limit.
public struct CommandBudget: Codable, Equatable, Sendable {
    /// Never negative: a negative entry means no limit, like 0.
    public var limit: Int { didSet { if limit < 0 { limit = 0 } } }
    public private(set) var used: Int

    public init(limit: Int = 0, used: Int = 0) {
        self.limit = max(0, limit)
        self.used = max(0, used)
    }

    private enum CodingKeys: String, CodingKey { case limit, used }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(limit: try container.decodeIfPresent(Int.self, forKey: .limit) ?? 0,
                  used: try container.decodeIfPresent(Int.self, forKey: .used) ?? 0)
    }

    public var isUnlimited: Bool { limit == 0 }
    /// Calls left, or nil when there is no limit.
    public var remaining: Int? { isUnlimited ? nil : max(0, limit - used) }
    public func allows(_ calls: Int = 1) -> Bool { isUnlimited || used + calls <= limit }
    public mutating func spend(_ calls: Int = 1) { used += max(0, calls) }
    mutating func refundCall() { used = max(0, used - 1) }
}

public struct CommandTask: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var member: MemberID
    public var instruction: String
    /// Files the commander expects this task to change (required for members
    /// without MCP tools: the app claims them before the task starts).
    public var declaredFiles: [String]
    public var status: CommandTaskStatus
    public var result: String
    /// Commit hashes made for this task, oldest first.
    public var commits: [String]
    /// Files changed without a claim; never committed by themselves.
    public var unclaimedChanges: [String]
    public var createdAt: Date
    public var finishedAt: Date?

    public init(id: UUID = UUID(), member: MemberID, instruction: String, declaredFiles: [String] = [],
                status: CommandTaskStatus = .queued, result: String = "", commits: [String] = [],
                unclaimedChanges: [String] = [], createdAt: Date = .now, finishedAt: Date? = nil) {
        self.id = id
        self.member = member
        self.instruction = instruction
        self.declaredFiles = declaredFiles
        self.status = status
        self.result = result
        self.commits = commits
        self.unclaimedChanges = unclaimedChanges
        self.createdAt = createdAt
        self.finishedAt = finishedAt
    }
}

public enum CommandEntryKind: String, Codable, Sendable {
    case owner, commander, dispatch, taskResult, approval, system
}

/// One line of the room's shared log, which is what the owner reads.
public struct CommandEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var kind: CommandEntryKind
    public var author: MemberID?
    public var body: String
    public var taskID: UUID?
    public var at: Date

    public init(id: UUID = UUID(), kind: CommandEntryKind, author: MemberID? = nil, body: String,
                taskID: UUID? = nil, at: Date = .now) {
        self.id = id
        self.kind = kind
        self.author = author
        self.body = body
        self.taskID = taskID
        self.at = at
    }
}

public enum CommandApprovalDecision: String, Codable, Sendable { case approved, rejected, expired }

/// Git object IDs and file modes for the exact change on a commit approval.
public struct CommandApprovalSnapshot: Codable, Equatable, Sendable {
    let before: String
    let after: String
}

/// An action the risk policy stopped, waiting for the owner.
public struct CommandApproval: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var action: CommandAction
    public var reason: CommandRiskReason
    public var taskID: UUID?
    public var decision: CommandApprovalDecision?
    public var requestedAt: Date
    public var decidedAt: Date?
    /// For a commit: the member's own message, used once the owner approves.
    public var message: String?
    public var snapshot: CommandApprovalSnapshot?

    public init(id: UUID = UUID(), action: CommandAction, reason: CommandRiskReason, taskID: UUID? = nil,
                decision: CommandApprovalDecision? = nil, requestedAt: Date = .now, decidedAt: Date? = nil,
                message: String? = nil, snapshot: CommandApprovalSnapshot? = nil) {
        self.id = id
        self.action = action
        self.reason = reason
        self.taskID = taskID
        self.decision = decision
        self.requestedAt = requestedAt
        self.decidedAt = decidedAt
        self.message = message
        self.snapshot = snapshot
    }
}

public struct CommandRoom: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var goal: String
    /// The owner's folder (a git repository once the room starts).
    public var folder: String
    /// The room's branch, e.g. `command-room/20261204-notes`; empty until created.
    public var branch: String
    public var commander: MemberID
    public var members: [MemberID]
    public var budget: CommandBudget
    public var status: CommandRoomStatus
    public var entries: [CommandEntry]
    public var tasks: [CommandTask]
    public var approvals: [CommandApproval]
    public var createdAt: Date
    public var updatedAt: Date
    /// The room's last commit as AI Room made or recorded it; commits go on top
    /// of exactly this one. Nil until the workspace exists.
    public var head: String?
    /// The recorded local hand-back, with the outcome of any remote steps.
    public var delivery: CommandDeliveryOutcome?
    /// The project this room was upgraded to, if any.
    public var project: UUID?

    public init(id: UUID = UUID(), title: String, goal: String, folder: String, branch: String = "",
                commander: MemberID, members: [MemberID], budget: CommandBudget = CommandBudget(),
                status: CommandRoomStatus = .preparing, entries: [CommandEntry] = [], tasks: [CommandTask] = [],
                approvals: [CommandApproval] = [], createdAt: Date = .now, updatedAt: Date = .now) {
        self.id = id
        self.title = title
        self.goal = goal
        self.folder = folder
        self.branch = branch
        self.commander = commander
        self.members = members
        self.budget = budget
        self.status = status
        self.entries = entries
        self.tasks = tasks
        self.approvals = approvals
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Keeps the first task for every saved ID so existing log and approval links still resolve.
    func reassigningDuplicateTaskIDs(makeID: () -> UUID = UUID.init) -> Self {
        var reservedIDs = Set(tasks.map(\.id))
        guard reservedIDs.count < tasks.count else { return self }

        // Don't bind an existing unresolved reference to a different task.
        reservedIDs.formUnion(entries.compactMap(\.taskID))
        reservedIDs.formUnion(approvals.compactMap(\.taskID))
        var repaired = self
        var seen: Set<UUID> = []
        for index in tasks.indices where !seen.insert(tasks[index].id).inserted {
            var replacement = makeID()
            while !reservedIDs.insert(replacement).inserted {
                replacement = makeID()
            }
            repaired.tasks[index].id = replacement
        }
        return repaired
    }

    public var pendingApprovals: [CommandApproval] { approvals.filter { $0.decision == nil } }

    func isTaskRunning(_ id: UUID) -> Bool {
        tasks.contains { $0.id == id && $0.status == .running }
    }
    public var activeTasks: [CommandTask] { tasks.filter { !$0.status.isFinished } }

    enum TaskRunEdit {
        case append(CommandTask)
        case update(at: Int, TaskRunUpdate)
        case spendCall
        case refundCall
    }

    enum TaskRunUpdate {
        case status(CommandTaskStatus)
        case result(String)
        case finishedAt(Date)
        case unclaimedChanges([String])
    }

    mutating func applyTaskRunEdit(_ edit: TaskRunEdit) {
        switch edit {
        case .append(let task):
            tasks.append(task)
        case .update(let index, let update):
            guard tasks.indices.contains(index) else { return }
            switch update {
            case .status(let status): tasks[index].status = status
            case .result(let result): tasks[index].result = result
            case .finishedAt(let date): tasks[index].finishedAt = date
            case .unclaimedChanges(let changes): tasks[index].unclaimedChanges = changes
            }
        case .spendCall:
            budget.spend(1)
        case .refundCall:
            budget.refundCall()
        }
    }

    mutating func decideApproval(_ id: UUID, as decision: CommandApprovalDecision, at date: Date) {
        guard let index = approvals.firstIndex(where: { $0.id == id }) else { return }
        approvals[index].decision = decision
        approvals[index].decidedAt = date
    }

    /// Close pending cards when a room reaches a terminal state. The hand-back
    /// card carries the historical `.openPullRequest` action and follows local
    /// delivery. The push card follows the actual remote result.
    mutating func closeApprovals(at date: Date) {
        for index in approvals.indices where approvals[index].decision == nil {
            let decision: CommandApprovalDecision
            switch approvals[index].action {
            case .push where delivery?.pushed == true:
                decision = .approved
            case .openPullRequest(let branch) where delivery?.branch == branch:
                decision = .approved
            case .push where delivery?.pushRequested == false:
                decision = .rejected
            default:
                decision = .expired
            }
            approvals[index].decision = decision
            approvals[index].decidedAt = date
        }
    }

    /// After a relaunch nothing resumes by itself: running work is marked
    /// interrupted and the room waits for the owner.
    public mutating func markInterrupted(at now: Date = .now) {
        if status == .finished || status == .stopped {
            guard !pendingApprovals.isEmpty else { return }
            closeApprovals(at: now)
            updatedAt = now
            return
        }
        let interrupted = tasks.indices.filter { [.queued, .running, .waitingQuota].contains(tasks[$0].status) }
        guard status == .running || status == .preparing || !interrupted.isEmpty else { return }
        for index in interrupted {
            tasks[index].status = .interrupted
            tasks[index].finishedAt = now
        }
        if status == .running || status == .preparing { status = .paused }
        updatedAt = now
    }
}
