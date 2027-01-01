import AIROOMCore
import AIROOMIdentity
import Foundation

/// The projects and one of them in full. The key is the project's id, `new` for the form, `older`
/// (and an id) for the records of the earlier project page, or empty for the one shown last.
/// What follows the id says which part the client opens, and is no concern of the host.
@MainActor
final class ProjectsPage: HostPage {
    private let host: WorkstationHost
    private let reports: HostReports
    private let door: ProjectDoor
    private let talk: ProjectTalk
    private let work: ProjectWork
    private let board: ProjectBoard
    private let acceptance: ProjectAcceptance
    private let writes: ProjectWritePanel
    private let handoffs: ProjectTaskOffers
    private let deletions: ProjectDeletions
    private let older: OlderProjects
    private let limits = ProjectLimitPrompt()
    private var lastShown: UUID?
    private var progress: ProjectProgress?

    init(host: WorkstationHost, reports: HostReports) {
        self.host = host
        self.reports = reports
        door = ProjectDoor(host: host, reports: reports)
        talk = ProjectTalk(door: door)
        work = ProjectWork(door: door)
        board = ProjectBoard(door: door)
        acceptance = ProjectAcceptance(door: door)
        writes = ProjectWritePanel(door: door, coordinator: host.projectFlow)
        handoffs = ProjectTaskOffers(door: door)
        deletions = ProjectDeletions(door: door)
        older = OlderProjects(door: door)
    }

    struct Row: Encodable, Equatable, Identifiable { let id: UUID, title: String, folder: String, step: String, hasPendingWrite: Bool }
    struct RunningProject: Encodable, Equatable { let id: UUID, title: String }
    struct Member: Encodable, Equatable { let look: MemberLook, isBusy: Bool, isEnabled: Bool }
    struct Level: Encodable, Equatable { let id: String, title: String, detail: String }
    struct Project: Encodable, Equatable {
        let id: UUID, title: String, folder: String
        /// discussion, leader, plan, executing, acceptance or completed.
        let step: String
        let isPaused: Bool, canContinue: Bool, lacksSummary: Bool, segment: Int, calls: Int, level: String, maxParallel: Int, members: [MemberID]
        let pendingPlanChange: String?
    }
    private struct New: Decodable { let title: String, folder: String, members: [MemberID], level: ReviewLevel }
    private struct Created: Encodable { let id: UUID }

    func add(to views: HostViews, _ commands: HostCommands) {
        views.add("projects", onClose: { [writes, handoffs, acceptance, limits, reopening = door.reopening] key in
            acceptance.close()
            limits.close()
            reopening.close(key)
            writes.close(key)
            handoffs.close(key)
        }) { [self] key in content(key) }
        handoffs.add(to: commands)
        door.reopening.add(to: commands, door: door)
        limits.add(to: commands, door: door) { [weak views] in views?.changed() }
        writes.add(to: commands) { [weak views] in views?.changed() }
        reports.listen { [weak self, weak views] report in
            switch report {
            case .projectProgress(let progress): self?.progress = progress
            case .project: break // A blocked or interrupted write may leave the saved plan unchanged.
            default: return
            }
            views?.changed()
        }
        commands.onAsk("projects.create") { [self] (with: New) in
            try host.mustBePersistent()
            var id: UUID?
            try door.carryOut { id = host.projectFlow.create(title: with.title, folder: with.folder, members: with.members, reviewLevel: with.level) }
            guard let id else { throw door.refusal(.notCarriedOut) }
            return Created(id: id)
        }
        talk.add(to: commands)
        work.add(to: commands)
        board.add(to: commands)
        acceptance.add(to: commands) { views.changed() }
        deletions.add(to: commands) { views.changed() }
        older.add(to: commands)
    }

    private func content(_ key: String) -> ViewContent {
        let parts = key.split(separator: "/").map(String.init), words = door.words
        if parts.first == "older" { return older.content(parts.dropFirst().first.flatMap(UUID.init(uuidString:))) }
        let isForm = parts.first == "new", flow = isForm ? nil : shown(parts.first.flatMap(UUID.init(uuidString:)))
        let write = writes.content(flow?.id, key: key)
        let offers = handoffs.offers(flow, key: key)
        let running = host.activity.flowRunning ? host.projectFlow.runningProjectID : nil
        let current = running.flatMap { id in host.archive.projectFlows.first { $0.id == id } }
        var content = ViewContent(values: [
            "canRun": host.storage.canPersist, "canEdit": host.storage.canEdit, "canDelete": host.projectFlow.canDelete,
            "isRunning": host.activity.flowRunning, "isTalking": host.roomRunning,
            "runningProject": current.map { RunningProject(id: $0.id, title: $0.title) },
            "deletionProblem": deletions.problem, "olderCount": host.archive.projects.count,
            "steps": FlowStep.allCases.map(words.projectLabels.step),
            "levels": ReviewLevel.allCases.map { Level(id: $0.rawValue, title: words.projectLabels.review($0).title, detail: words.projectLabels.review($0).detail) },
            "maxWaivers": ProjectFlowEngine.maxWaivers
        ], lists: [
            "projects": ViewContent.list(host.archive.projectFlows.map {
                Row(id: $0.id, title: $0.title, folder: ($0.folder as NSString).lastPathComponent, step: words.projectLabels.step($0.step),
                    hasPendingWrite: $0.id == flow?.id ? write != nil : host.projectFlow.hasPendingWrite($0.id))
            }),
            "interrupted": deletions.entries(),
            "members": host.archive.members.filter { isForm ? $0.enabled : flow?.members.contains($0.agent) == true }.map {
                ViewContent.Entry($0.agent.rawValue, Member(look: MemberLook($0), isBusy: host.busyAgents.contains($0.agent), isEnabled: $0.enabled))
            }
        ])
        guard let flow else { return content }
        content.values.merge([
            "project": Project(id: flow.id, title: flow.title, folder: flow.folder, step: flow.step.rawValue, isPaused: flow.paused,
                               canContinue: write == nil && !host.activity.flowRunning && flow.canContinue, lacksSummary: flow.lacksSummary, segment: flow.segment,
                               calls: flow.calls, level: flow.reviewLevel.rawValue, maxParallel: flow.maxParallel, members: flow.members,
                               pendingPlanChange: write == nil && !host.activity.flowRunning ? flow.pendingPlanChange : nil),
            "activity": current?.id == flow.id ? progress.map(words.projects.progress) : nil,
            "plan": work.plan(flow), "round": work.round(flow), "waits": work.waits(flow, offers: offers), "disputes": work.disputes(flow),
            "writeRecovery": write, "acceptance": acceptance.content(flow, blocked: write != nil),
            "summary": flow.step == .completed ? flow.completionReport : nil
        ]) { $1 }
        content.lists["tasks"] = ViewContent.list(board.cards(flow))
        content.lists["messages"] = ViewContent.list(talk.messages(flow))
        content.lists["answers"] = talk.answers(flow)
        return content
    }

    /// A project that is gone gives way to the first one, as after deleting it.
    private func shown(_ id: UUID?) -> ProjectFlow? {
        let flows = host.archive.projectFlows
        let flow = flows.first { $0.id == id ?? lastShown } ?? flows.first
        lastShown = flow?.id
        return flow
    }
}
