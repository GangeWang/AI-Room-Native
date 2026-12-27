import AIROOMCore
import AIROOMIdentity
import Foundation

/// The next step of a project, always one of: choose a lead, agree on the plan, carry out a round
/// (with the disputes and quota waits in it), or read the summary and go on. Accepting a round
/// writes to the owner's folder and has its own type.
@MainActor
struct ProjectWork {
    let door: ProjectDoor
    private var host: WorkstationHost { door.host }

    struct Plan: Encodable, Equatable {
        struct Task: Encodable, Equatable { let title: String, member: MemberID, goal: String, files: [String] }
        struct Round: Encodable, Equatable { let title: String, goal: String, tasks: [Task] }
        let version: Int, lead: String?, objective: String, scope: String, deliverables: [String], acceptance: [String], rounds: [Round]
    }
    struct Round: Encodable, Equatable {
        /// `isPending`: the owner has not started it.
        let number: Int, title: String, goal: String, isPending: Bool, done: Int, total: Int
    }
    struct Wait: Encodable, Equatable {
        let agent: MemberID, name: String, isReady: Bool, stoppedAt: String, resetAt: Date?, message: String
        let canHandOver: Bool, isChecking: Bool
        let writing: ProjectWriters.Offer?
    }
    struct Dispute: Encodable, Equatable {
        struct Point: Encodable, Equatable { let id: String, location: String, request: String, reason: String, leadNote: String? }
        let task: UUID, title: String, author: String, reviewer: String?, waivers: Int
        /// The lead who rules on it now; until then the owner waits.
        let ruling: String?
        let points: [Point], hasReport: Bool
    }

    private struct Lead: Decodable { let project: UUID, member: MemberID }
    private struct Start: Decodable { let project: UUID, level: ReviewLevel, note: String }
    private struct Note: Decodable { let project: UUID, note: String }
    private struct Parallel: Decodable { let project: UUID, count: Int }
    private struct Rulings: Decodable { let project: UUID, task: UUID, verdicts: [String: FlowVerdict] }
    private struct HandOver: Decodable { let project: UUID, from: MemberID, to: MemberID }

    // MARK: What is shown

    func plan(_ flow: ProjectFlow) -> Plan? {
        guard flow.step == .plan, let plan = flow.plan else { return nil }
        let names = door.words.projectNames
        return Plan(version: plan.version, lead: flow.lead.map(host.archive.memberName), objective: plan.objective, scope: plan.scope,
                    deliverables: plan.deliverables, acceptance: plan.acceptance, rounds: plan.rounds.map { round in
            Plan.Round(title: names.round(round.title), goal: round.goal, tasks: plan.tasks(in: round).map {
                Plan.Task(title: names.task($0.title), member: $0.member, goal: String($0.goal.prefix(400)), files: Array($0.files.prefix(8)))
            })
        })
    }

    func round(_ flow: ProjectFlow) -> Round? {
        guard flow.step == .executing, let round = flow.activeRound else { return nil }
        let tasks = flow.plan?.tasks(in: round) ?? []
        return Round(number: flow.currentRound + 1, title: door.words.projectNames.round(round.title), goal: round.goal,
                     isPending: round.status == .pending, done: tasks.filter { $0.status == .done }.count, total: tasks.count)
    }

    func waits(_ flow: ProjectFlow) -> [Wait] {
        guard flow.step == .executing || flow.lacksSummary else { return [] }
        let words = door.words.projects, writers = ProjectWriters(door: door)
        return flow.quotaWaits.map { wait in
            Wait(agent: wait.agent, name: host.archive.memberName(wait.agent), isReady: wait.ready, stoppedAt: words.stoppedAt(wait.stage),
                 resetAt: wait.resetAt, message: wait.message.isEmpty ? "" : words.savedQuotaMessage(wait.message),
                 canHandOver: Self.canHandOver(wait.agent, in: flow), isChecking: host.quotas.refreshing.contains(host.executor(of: wait.agent)),
                 writing: writers.offer(wait, in: flow))
        }
    }

    func disputes(_ flow: ProjectFlow) -> [Dispute] {
        guard flow.step == .executing, let round = flow.activeRound else { return [] }
        let words = door.words, rulings = host.projectFlow.leadRulings
        return (flow.plan?.tasks(in: round) ?? []).filter { $0.status == .disputed }.map { task in
            Dispute(task: task.id, title: words.projectNames.task(task.title), author: host.archive.memberName(task.member),
                    reviewer: task.reviewer.map(host.archive.memberName), waivers: task.waivers, ruling: rulings[task.id].map(host.archive.memberName),
                    points: task.disputes.map { dispute in
                        // Without the finding the point is still shown: every one needs a ruling.
                        let finding = task.openFindings.first { $0.id == dispute.findingID }
                        return Dispute.Point(id: dispute.findingID, location: finding?.location ?? "", request: finding?.request ?? "",
                                             reason: dispute.reason, leadNote: dispute.leadNote.map(words.leadNote))
                    }, hasReport: !task.summary.isEmpty)
        }
    }

    /// The work the core hands over: what the member has not finished in this round and is not doing right now.
    private static func canHandOver(_ agent: MemberID, in flow: ProjectFlow) -> Bool {
        guard let round = flow.activeRound, let plan = flow.plan else { return false }
        return plan.tasks(in: round).contains { $0.member == agent && [.pending, .failed, .fixing].contains($0.status) }
    }

    // MARK: What the owner does

    func add(to commands: HostCommands) {
        let engine = host.projectFlow
        ProjectWriters(door: door).add(to: commands)
        commands.on("projects.chooseLead") { [self] (with: Lead) in
            let flow = try at([.discussion, .leader], door.quiet(with.project))
            try door.member(with.member, of: flow)
            try door.carryOut { engine.chooseLead(flow.id, agent: with.member) }
            guard host.activity.flowRunning else { throw door.refusal(.notCarriedOut) }
        }
        commands.on("projects.confirmPlan") { [self] (with: Start) in
            let flow = try at([.plan], door.quiet(with.project))
            try start { engine.confirmPlan(flow.id, reviewLevel: with.level, note: with.note) }
        }
        commands.on("projects.changePlan") { [self] (with: Note) in
            let flow = try at([.plan, .executing], door.quiet(with.project))
            // A round that was started is finished first.
            if flow.step == .executing, flow.activeRound?.status != .pending { throw door.refusal(.otherStep) }
            guard !with.note.allSatisfy(\.isWhitespace) else { throw HostError("nothingWritten", door.words.project(.revisionRequired)) }
            try start { engine.requestPlanChange(flow.id, note: with.note) }
        }
        commands.on("projects.retryPlanChange") { [self] (with: Note) in
            let flow = try door.quiet(with.project)
            // A queued click may refer to a request the owner has since rewritten.
            guard let pending = flow.pendingPlanChange, pending == with.note else { throw door.refusal(.otherStep) }
            try start { engine.retryPlanChange(flow.id) }
        }
        commands.on("projects.startRound") { [self] (with: Note) in
            let flow = try at([.executing], door.quiet(with.project))
            guard flow.activeRound?.status == .pending else { throw door.refusal(.otherStep) }
            try start { engine.startRound(flow.id, note: with.note) }
        }
        commands.on("projects.pause") { [self] (with: ProjectDoor.Which) in
            let flow = try at([.executing], door.flow(with.project))
            try host.mustBeEditable()
            try door.requireClearWrite(flow.id)
            guard host.activity.flowRunning, engine.runningProjectID == flow.id, !flow.paused else { throw door.refusal(.notRunning) }
            engine.pause(flow.id)
        }
        commands.on("projects.resume") { [self] (with: ProjectDoor.Which) in
            let flow = try door.quiet(with.project)
            guard flow.canContinue else { throw door.refusal(.otherStep) }
            try door.carryOut { engine.resume(flow.id) }
        }
        commands.on("projects.stop") { [self] (with: ProjectDoor.Which) in
            guard host.activity.flowRunning, engine.runningProjectID == with.project else { throw door.refusal(.notRunning) }
            engine.stop(with.project)
        }
        commands.on("projects.setParallel") { [self] (with: Parallel) in
            let flow = try door.flow(with.project)
            try host.mustBeEditable()
            try door.requireClearWrite(flow.id)
            guard (1...3).contains(with.count) else { throw HostError.badCall }
            engine.setParallel(flow.id, with.count)
        }
        commands.on("projects.rule") { [self] (with: Rulings) in
            let flow = try door.flow(with.project), task = try door.task(with.task, of: flow)
            try host.mustBePersistent()
            try door.requireClearWrite(flow.id)
            guard task.status == .disputed else { throw door.refusal(.otherStep) }
            guard engine.leadRulings[task.id] == nil else { throw door.refusal(.leadIsRuling) }
            try door.carryOut { engine.ruleDisputes(flow.id, taskID: task.id, verdicts: with.verdicts) }
        }
        commands.on("projects.handOver") { [self] (with: HandOver) in
            let flow = try at([.executing], door.flow(with.project))
            try host.mustBePersistent()
            try door.requireClearWrite(flow.id)
            try door.member(with.from, of: flow)
            try door.member(with.to, of: flow)
            guard with.from != with.to, Self.canHandOver(with.from, in: flow) else { throw door.refusal(.nothingToHandOver) }
            try door.carryOut { engine.handOverQuotaWork(flow.id, from: with.from, to: with.to) }
        }
        commands.on("projects.checkQuota") { [self] (with: Lead) in
            try door.member(with.member, of: door.flow(with.project))
            let program = host.executor(of: with.member)
            guard !host.quotas.refreshing.contains(program) else { throw door.refusal(.alreadyChecking) }
            host.quotas.refresh(for: program)
        }
        commands.on("projects.newSegment") { [self] (with: ProjectDoor.Which) in
            let flow = try at([.completed], door.quiet(with.project))
            try door.carryOut { engine.startNewSegment(flow.id) }
        }
    }

    private func at(_ steps: [FlowStep], _ flow: ProjectFlow) throws -> ProjectFlow {
        guard steps.contains(flow.step) else { throw door.refusal(.otherStep) }
        return flow
    }

    /// A refusal must leave the submitted draft in its editor.
    private func start(_ body: () -> Bool) throws {
        var accepted = false
        try door.carryOut { accepted = body() }
        guard accepted, host.activity.flowRunning else { throw door.refusal(.notCarriedOut) }
    }
}
