import Foundation

// MARK: Call usage — counted receipts, as upstream AIROOM shows them:
// "累計嘗試 N 次 · 已發出 N 次 · 已完成 N 次", plus not-sent and unknown results.

/// `notReached`: it was handed to the CLI, which refused it before reaching the model
/// (e.g. a conversation that can no longer be continued) — counted as not sent.
public enum CallEvent: Sendable { case attempt, delivered, completed, notSent, unknown, notReached }

public struct CallUsage: Codable, Equatable, Sendable {
    public var total = 0
    public var delivered = 0
    public var completed = 0
    public var notSent = 0
    public var unknown = 0
    public init() {}

    public mutating func record(_ event: CallEvent) {
        switch event {
        case .attempt: total += 1
        case .delivered: delivered += 1
        case .completed: completed += 1
        case .notSent: notSent += 1
        case .unknown: unknown += 1
        case .notReached: delivered = max(0, delivered - 1); notSent += 1
        }
    }

    public static func + (a: CallUsage, b: CallUsage) -> CallUsage {
        var sum = CallUsage()
        sum.total = a.total + b.total; sum.delivered = a.delivered + b.delivered
        sum.completed = a.completed + b.completed; sum.notSent = a.notSent + b.notSent
        sum.unknown = a.unknown + b.unknown
        return sum
    }

    /// AIROOM's own request count — not the subscription bill.
    public func label(_ language: InterfaceLanguage) -> String {
        var text = language == .english
            ? "Attempted \(total) · Sent \(delivered) · Completed \(completed)"
            : "累計嘗試 \(total) 次 · 已發出 \(delivered) 次 · 已完成 \(completed) 次"
        if notSent > 0 { text += language == .english ? " · Not sent \(notSent)" : " · 未發出失敗 \(notSent) 次" }
        if unknown > 0 { text += language == .english ? " · Unknown \(unknown)" : " · 結果未知 \(unknown) 次" }
        return text
    }
}

/// Per member, per day; old days are pruned so the state file stays small.
public struct CallLedger: Codable, Equatable, Sendable {
    public var days: [String: [String: CallUsage]] = [:] // agent → day → usage
    public init() {}

    public mutating func record(_ event: CallEvent, agent: MemberID, day: String, keepDays: Int = 60) {
        days[agent.rawValue, default: [:]][day, default: CallUsage()].record(event)
        if let byDay = days[agent.rawValue], byDay.count > keepDays {
            for key in byDay.keys.sorted().prefix(byDay.count - keepDays) { days[agent.rawValue]?[key] = nil }
        }
    }

    public func usage(_ agent: MemberID, day: String? = nil) -> CallUsage {
        let byDay = days[agent.rawValue] ?? [:]
        if let day { return byDay[day] ?? CallUsage() }
        return byDay.values.reduce(CallUsage(), +)
    }
}

// MARK: Needs-attention list (navigation only; opening an item never answers,
// resends, merges or accepts anything).

public enum AttentionKind: String, Sendable { case question, decision, unknown, login, missing, acceptance }

public struct AttentionItem: Identifiable, Equatable, Sendable {
    public enum Target: Equatable, Sendable { case room(UUID), roundtable(UUID), project(UUID), settings, member(MemberID), memberCard(MemberID) }
    public var id: String
    public var reason: AttentionReason
    public var target: Target

    public init(id: String, reason: AttentionReason, target: Target) {
        self.id = id; self.reason = reason; self.target = target
    }

    public var kind: AttentionKind { reason.kind }

    /// The version shown now. An ignored item comes back once this changes; switching the
    /// interface language does not change it.
    public var fingerprint: String { "\(kind.rawValue)|\(reason.chinese.title)|\(reason.chinese.detail)" }

    func isDismissed(as saved: String?) -> Bool {
        saved != nil && (saved == fingerprint || saved == reason.olderFingerprint)
    }
}

public enum AttentionBuilder {
    /// Items not ignored in their current version.
    public static func visible(_ items: [AttentionItem], dismissed: [String: String]) -> [AttentionItem] {
        items.filter { !$0.isDismissed(as: dismissed[$0.id]) }
    }

    /// Ignoring only hides the reminder; the work it points to is unchanged. Records of
    /// items that no longer exist are dropped.
    public static func dismissing(_ item: AttentionItem, among items: [AttentionItem], dismissed: [String: String]) -> [String: String] {
        let live = Set(items.map(\.id))
        var next = dismissed.filter { live.contains($0.key) }
        if live.contains(item.id) { next[item.id] = item.fingerprint }
        return next
    }

    /// While a project runs, its saved state looks like that of one the app was closed in. Without knowing that none
    /// does, a stopped project is not reported.
    public static func items(state: SavedState, cli: [Executor: OfficialCLIStatus], projectRunning: Bool = true) -> [AttentionItem] {
        var items: [AttentionItem] = []
        let name = { (agent: MemberID) in state.members.first(where: { $0.agent == agent })?.name ?? agent.rawValue }
        let add = { (id: String, reason: AttentionReason, target: AttentionItem.Target) in
            items.append(AttentionItem(id: id, reason: reason, target: target))
        }
        // One reminder per program, naming every enabled member who runs on it.
        for executor in Executor.allCases {
            let names = state.members.filter { $0.executor == executor && $0.enabled }.map(\.name)
            guard !names.isEmpty else { continue }
            switch cli[executor] {
            case .unreadableSignIn: add("login-\(executor.rawValue)", .signInUnsupported(members: names), .settings)
            case .notLoggedIn: add("login-\(executor.rawValue)", .signInNeeded(members: names), .settings)
            case .missingExecutable: add("missing-\(executor.rawValue)", .programMissing(members: names), .settings)
            default: break
            }
        }
        for member in state.members {
            guard let first = member.memoryProposals.first else { continue }
            add("memory-\(member.agent.rawValue)",
                .memoryProposed(member: member.name, count: member.memoryProposals.count, first: first.text), .memberCard(member.agent))
        }
        for room in state.rooms {
            let target: AttentionItem.Target = room.roundtableID.map { .roundtable($0) }
                ?? room.projectID.map { .project($0) } ?? .room(room.id)
            for question in room.lounge.pendingQuestions {
                add("q-\(question.id)", .question(member: name(question.from), room: room.title, text: String(question.text.prefix(140))), target)
            }
            if room.lounge.phase == .awaitingHost { add("pick-\(room.id)", .handRaised(room: room.title), target) }
            // Only the latest member reply counts: an older failure was already seen.
            if let last = room.entries.last(where: { $0.speaker == .assistant }), last.delivery == .failed {
                add("unknown-\(last.id)", .replyUnconfirmed(member: last.displayName, room: room.title), target)
            }
        }
        for topic in state.roundtableTopics {
            if topic.status == .prepared {
                add("rt-reveal-\(topic.id)", .roundtablePrepared(topic: topic.title), .roundtable(topic.id))
            } else if topic.status == .conclusion {
                add("rt-confirm-\(topic.id)", .conclusionReady(topic: topic.title), .roundtable(topic.id))
            }
        }
        for flow in state.projectFlows {
            let target = AttentionItem.Target.project(flow.id)
            if flow.step == .plan {
                add("flow-plan-\(flow.id)", .planReady(project: flow.title), target)
            } else if let round = flow.activeRound, round.status == .awaitingAcceptance {
                add("flow-accept-\(round.id)", .roundFinished(project: flow.title, round: round.title), target)
            } else if flow.step == .executing, let round = flow.activeRound, round.status == .pending {
                add("flow-next-\(round.id)", .nextRound(project: flow.title), target)
            } else if let task = flow.plan?.tasks.first(where: { $0.status == .disputed }) {
                add("flow-dispute-\(task.id)", .reviewDisputed(project: flow.title, task: task.title), target)
            } else if let wait = flow.quotaWaits.first {
                add("flow-quota-\(wait.id)-\(wait.ready)", wait.ready ? .quotaRecovered(project: flow.title, member: name(wait.agent))
                    : .quotaExhausted(project: flow.title, member: name(wait.agent)), target)
            } else if flow.paused, flow.lacksSummary || flow.plan?.tasks.contains(where: { $0.status == .failed }) == true {
                add("flow-failed-\(flow.id)", .taskUnfinished(project: flow.title), target)
            } else if !projectRunning, flow.canContinue {
                add("flow-stopped-\(flow.id)", .projectStopped(project: flow.title), target)
            }
        }
        for project in state.projects where project.phase == .reviewing || project.phase == .failed {
            add("project-\(project.id)", project.phase == .reviewing ? .changesToReview(project: project.title)
                : .runFailed(project: project.title), .project(project.id))
        }
        return items
    }
}
