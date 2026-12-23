import AIROOMFiles
import Foundation

/// A project and its meeting room, prepared together before saving.
public struct ProjectFlowDraft {
    public let flow: ProjectFlow
    public let room: TeamRoom

    public init(flow: ProjectFlow, room: TeamRoom) {
        self.flow = flow
        self.room = room
    }
}

/// Members out of quota in a project, and the waits recorded for them.
/// The app's quota waits are the real one; tests use a stand-in.
@MainActor
public protocol FlowQuotaWaiting: AnyObject {
    func clear(_ id: UUID, refreshingAccounts: Bool)
    /// Members who get no new task now.
    func unavailableMembers(_ id: UUID) -> Set<MemberID>
    func recordWait(_ id: UUID, agent: MemberID, stage: String, message: String)
}

/// Everything a project flow uses from outside itself, passed in so tests can use stand-ins.
public struct ProjectFlowServices {
    public var runner: any CLITaskRunning
    /// The working folder calls fall back to when the settings name none.
    public var workspace: URL
    public var quotaWaits: any FlowQuotaWaiting
    /// What is running across the app; features that must not overlap check it here.
    public var activity: ActivityState
    /// Posts the owner's message to the project's meeting room and lets the members answer.
    public var post: @MainActor (_ roomID: UUID, _ text: String, _ displayName: String) -> Bool
    /// An action outcome. Nil clears the status on cancellation.
    public var report: @MainActor (ProjectReport?) -> Void
    /// What the project room is doing right now; nil when it is idle.
    public var progress: @MainActor (ProjectProgress?) -> Void
    /// Structured notice for the host to present.
    public var notify: @MainActor (ProjectNotice) -> Void
    /// Moves a deleted project's copies out of the way; the Trash unless a test puts them elsewhere.
    public var moveToTrash: (URL) throws -> Void

    public init(runner: any CLITaskRunning, workspace: URL, quotaWaits: any FlowQuotaWaiting,
                activity: ActivityState,
                post: @escaping @MainActor (UUID, String, String) -> Bool = { _, _, _ in false },
                report: @escaping @MainActor (ProjectReport?) -> Void = { _ in },
                progress: @escaping @MainActor (ProjectProgress?) -> Void = { _ in },
                notify: @escaping @MainActor (ProjectNotice) -> Void = { _ in },
                moveToTrash: @escaping (URL) throws -> Void = { _ = try SystemTrash().move($0) }) {
        self.runner = runner
        self.workspace = workspace
        self.quotaWaits = quotaWaits
        self.activity = activity
        self.post = post
        self.report = report
        self.progress = progress
        self.notify = notify
        self.moveToTrash = moveToTrash
    }
}

package enum ProjectDismissalError: Error {
    case projectRunning
}

/// Runs project flows: discussion, the lead's plan, rounds of tasks in their own copies,
/// the owner's acceptance and the closing summary. Each task's work, review and disputes
/// are `FlowTaskRunner`'s; the CLI calls and progress line are `ProjectFlowContext`'s.
@MainActor
public final class ProjectFlowCoordinator: ProjectFlowRecords, StoppableWork {
    let state: any SavedStateHolding
    private let context: ProjectFlowContext
    private let tasks: FlowTaskRunner
    /// A round to pick up again once the current flow job ends (a ruling arrived meanwhile).
    private var pendingRun: UUID?

    /// Disputed tasks the lead is ruling on right now (task → lead); the owner's card waits.
    public var leadRulings: [UUID: MemberID] { tasks.leadRulings }
    public var onLeadRulingsChange: (([UUID: MemberID]) -> Void)? {
        get { tasks.onLeadRulingsChange }
        set { tasks.onLeadRulingsChange = newValue }
    }

    public init(state: any SavedStateHolding, services: ProjectFlowServices) {
        self.state = state
        context = ProjectFlowContext(state: state, services: services)
        tasks = FlowTaskRunner(context: context)
    }

    private var services: ProjectFlowServices { context.services }
    public var isRunning: Bool { running }

    private var running: Bool {
        get { services.activity.flowRunning }
        set { services.activity.flowRunning = newValue }
    }
    private var quotaWaits: any FlowQuotaWaiting { services.quotaWaits }

    // MARK: Setting up

    /// Saves a new project and its meeting room. Returns the project's id, or nil (with a
    /// status line saying why) when it could not be created.
    @discardableResult
    public func create(title: String, folder: String, members: [MemberID], reviewLevel: ReviewLevel) -> UUID? {
        guard let draft = prepare(title: title, folder: folder, members: members, reviewLevel: reviewLevel) else { return nil }
        archive.rooms.append(draft.room)
        archive.projectFlows.insert(draft.flow, at: 0)
        persist()
        return draft.flow.id
    }

    /// Validates the inputs and prepares the records without publishing or saving them.
    public func prepare(title: String, folder: String, members: [MemberID], reviewLevel: ReviewLevel) -> ProjectFlowDraft? {
        guard state.storageAvailable else { return nil }
        let path = (folder as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            services.report(.missingFolder)
            return nil
        }
        let chosen = archive.members.filter(\.enabled).map(\.agent).filter(members.contains)
        guard chosen.count >= 2 else {
            services.report(.tooFewMembers)
            return nil
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var flow = ProjectFlow(title: name.isEmpty ? (path as NSString).lastPathComponent : name,
                               folder: path, members: chosen, reviewLevel: reviewLevel)
        var lounge = LoungeState(style: .meeting)
        lounge.handRaise = false
        let room = TeamRoom(title: AppName.projectRoom.text(flow.title), participants: chosen, lounge: lounge,
                            projectID: flow.id, readFolder: path)
        flow.roomID = room.id
        return ProjectFlowDraft(flow: flow, room: room)
    }

    /// Step 1: talk it through. Members may read the project files but not change them.
    @discardableResult
    public func say(_ id: UUID, text: String) -> Bool {
        guard state.storageAvailable, let index = flowIndex(id), let roomID = archive.projectFlows[index].roomID,
              !services.activity.roomRunning, !running else { return false }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = 8_000
        guard !value.isEmpty, value.count <= limit else {
            services.report(.invalidMessage(limit: limit))
            return false
        }
        return services.post(roomID, value, archiveText(.owner))
    }

    // MARK: Plan

    /// Step 2 → 3: the chosen lead drafts the plan.
    public func chooseLead(_ id: UUID, agent: MemberID) {
        guard state.storageAvailable, let index = flowIndex(id), !running, archive.projectFlows[index].members.contains(agent) else { return }
        archive.projectFlows[index].lead = agent
        archive.projectFlows[index].step = .leader
        persist()
        draftPlan(id)
    }

    public func requestPlanChange(_ id: UUID, note: String) {
        guard state.storageAvailable, let index = flowIndex(id), !running else { return }
        let value = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        archive.projectFlows[index].planRequests.append(String(value.prefix(4_000)))
        persist()
        draftPlan(id)
    }

    private func draftPlan(_ id: UUID) {
        guard let index = flowIndex(id), let lead = archive.projectFlows[index].lead else { return }
        let flow = archive.projectFlows[index]
        let discussion = flow.roomID.flatMap { roomID in archive.rooms.first { $0.id == roomID } }
            .map { RoomPromptBuilder.snapshot(room: $0, maxEntries: 60, maxCharacters: 14_000, language: archive.settings.language).transcript } ?? ""
        let prompt = ProjectFlowEngine.planPrompt(flow, discussion: discussion, names: memberNames, ownerName: archive.settings.ownerName,
                                                  persona: MemberPersona.workPersona(for: lead, in: archive))
        job(id, activity: .planning(lead: memberName(lead))) { [self] in
            let text = try await context.call(id, agent: lead, prompt: prompt, folder: flow.folder, access: .readFiles)
            guard let current = flowIndex(id) else { return }
            let version = (archive.projectFlows[current].plan?.version ?? 0) + 1
            var plan = try ProjectFlowEngine.parsePlan(text, members: flow.members, version: version)
            // A revision keeps accepted rounds; the new plan replaces what is left.
            if let old = archive.projectFlows[current].plan {
                let done = old.rounds.filter { $0.status == .accepted }
                let doneKeys = Set(done.map(\.key))
                let prefix = "v\(version)-"
                plan.rounds = done + plan.rounds.map { var r = $0; r.key = prefix + r.key; return r }
                plan.tasks = old.tasks.filter { doneKeys.contains($0.roundKey) } + plan.tasks.map { task in
                    var t = task; t.key = prefix + t.key; t.roundKey = prefix + t.roundKey
                    t.dependencies = t.dependencies.map { prefix + $0 }; return t
                }
                archive.projectFlows[current].currentRound = done.count
            }
            archive.projectFlows[current].plan = plan
            archive.projectFlows[current].step = .plan
            postRecord(id, from: lead, ProjectFlowEngine.planCard(plan))
            services.notify(.planReady(project: flow.title))
        }
    }

    /// Step 3 → 4: the user confirms the plan and starts work.
    public func confirmPlan(_ id: UUID, reviewLevel: ReviewLevel, note: String = "") {
        guard state.storageAvailable, let index = flowIndex(id), !running, archive.projectFlows[index].plan != nil,
              archive.projectFlows[index].step == .plan else { return }
        archive.projectFlows[index].reviewLevel = reviewLevel
        startRound(id, note: note)
    }

    /// 按原計劃開始 (with an optional 附言 for this round).
    public func startRound(_ id: UUID, note: String) {
        guard state.storageAvailable, let index = flowIndex(id), !running, var plan = archive.projectFlows[index].plan else { return }
        let roundIndex = archive.projectFlows[index].currentRound
        guard plan.rounds.indices.contains(roundIndex) else { return }
        plan.rounds[roundIndex].startNote = String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4_000))
        plan.rounds[roundIndex].status = .executing
        postRecord(id, from: nil, ProjectFlowEngine.startCard(version: plan.version, level: archive.projectFlows[index].reviewLevel,
                                                              round: plan.rounds[roundIndex], note: plan.rounds[roundIndex].startNote))
        archive.projectFlows[index].plan = plan
        archive.projectFlows[index].step = .executing
        archive.projectFlows[index].paused = false
        quotaWaits.clear(id, refreshingAccounts: false)
        persist()
        runRound(id)
    }

    // MARK: Running

    public func pause(_ id: UUID) {
        guard state.canEdit, let index = flowIndex(id) else { return }
        archive.projectFlows[index].paused = true
        context.show(.pauseRequested)
        persist()
    }

    /// 繼續 / 接著做: failed tasks go again (a fix or review resumes on its copy); quota waits are cleared.
    public func resume(_ id: UUID) {
        guard state.storageAvailable, let index = flowIndex(id), !running else { return }
        archive.projectFlows[index].paused = false
        quotaWaits.clear(id, refreshingAccounts: true)
        // A round report that stopped part-way is written again from the finished tasks.
        if archive.projectFlows[index].activeRound?.status == .checking {
            archive.projectFlows[index].plan?.rounds[archive.projectFlows[index].currentRound].status = .executing
        }
        // A failed task is retried only because the user pressed Continue.
        if let round = archive.projectFlows[index].activeRound, var plan = archive.projectFlows[index].plan,
           let workspace = flowWorkspace(id) {
            for t in plan.tasks.indices where plan.tasks[t].roundKey == round.key
                && ![.done, .disputed, .pending].contains(plan.tasks[t].status) {
                let step = plan.tasks[t].status == .failed ? plan.tasks[t].failedAt : plan.tasks[t].status
                let keepsCopy = (step == .fixing || step == .reviewing) && workspace.existingTaskFolder(plan.tasks[t].id) != nil
                plan.tasks[t].status = keepsCopy ? step! : .pending
                plan.tasks[t].failedAt = nil
            }
            archive.projectFlows[index].plan = plan
        }
        persist()
        if archive.projectFlows[index].activeRound?.status == .executing { runRound(id) }
    }

    public func stop() { context.cancel() }

    public func setParallel(_ id: UUID, _ value: Int) {
        guard state.canEdit, let index = flowIndex(id) else { return }
        archive.projectFlows[index].maxParallel = min(3, max(1, value))
        persist()
    }

    /// Step 4: ready tasks run side by side (one per member, files not overlapping, up to
    /// the flow's limit), each in its own copy. A failure doesn't stop the others.
    private func runRound(_ id: UUID) {
        guard let index = flowIndex(id), let round = archive.projectFlows[index].activeRound,
              let workspace = flowWorkspace(id) else { return }
        job(id, activity: .runningRound(archive.projectFlows[index].currentRound + 1)) { [self] in
            _ = try workspace.roundFolder(round.id, original: archive.projectFlows[index].folder)
            var failures: [String] = []
            await withTaskGroup(of: (UUID, (any Error)?).self) { group in
                var active: Set<UUID> = []
                while true {
                    if let current = flowIndex(id), !archive.projectFlows[current].paused, !context.cancelled,
                       let plan = archive.projectFlows[current].plan {
                        let ready = ProjectFlowEngine.readyTasks(in: round, plan: plan, active: active,
                                                                 maxParallel: archive.projectFlows[current].maxParallel,
                                                                 unavailable: quotaWaits.unavailableMembers(id))
                        for task in ready {
                            active.insert(task.id)
                            group.addTask { @MainActor [self] in
                                do { try await tasks.run(id, taskID: task.id, round: round, workspace: workspace); return (task.id, nil) }
                                catch { return (task.id, error) }
                            }
                        }
                    }
                    guard let (taskID, failure) = await group.next() else { break }
                    active.remove(taskID)
                    context.setActivity(taskID, nil)
                    if let failure {
                        let reply = (failure as? FlowTaskRunner.UnreadableReview)?.reply
                        let message = reply == nil ? failure.localizedDescription : archiveText(.reviewFailed)
                        updateTask(id, taskID) { task in
                            if task.status != .failed { task.failedAt = task.status; task.status = .failed }
                            // Keep the verbatim reply in the existing error field until
                            // retry. Findings and room history feed later model prompts.
                            task.error = reply.map { message + "\n" + $0 } ?? message
                        }
                        failures.append(message)
                    }
                }
            }
            context.clearActivities()
            guard let current = flowIndex(id), let plan = archive.projectFlows[current].plan else { return }
            if context.cancelled { archive.projectFlows[current].paused = true; return }
            let roundTasks = plan.tasks(in: round)
            if roundTasks.allSatisfy({ $0.status == .done }) {
                try await checkRound(id, round: round, workspace: workspace)
            } else if let failure = failures.first {
                archive.projectFlows[current].paused = true
                services.report(.paused(detail: failure))
            } else if roundTasks.contains(where: { $0.status != .done && $0.status != .disputed }) {
                // Only tasks of members out of quota are left; a disputed one waits for its ruling.
                archive.projectFlows[current].paused = true
                let names = archive.projectFlows[current].quotaWaits.map { memberName($0.agent) }
                services.report(.waitingForQuota(members: Set(names)))
            }
        }
    }

    /// The owner rules on an author's disputes (支持作者 / 維持複核), then the task goes on.
    public func ruleDisputes(_ id: UUID, taskID: UUID, verdicts: [String: FlowVerdict]) {
        guard state.storageAvailable, let current = task(id, taskID), current.status == .disputed, leadRulings[taskID] == nil else { return }
        var ruled = current
        ProjectFlowEngine.applyRulings(&ruled, verdicts: verdicts)
        guard ruled.status != .disputed else { services.report(.unresolvedDisputes); return }
        updateTask(id, taskID) { $0 = ruled }
        postRecord(id, from: nil, ProjectFlowEngine.rulingCard(ruled, rulings: Array(ruled.rulings.dropFirst(current.rulings.count)), names: memberNames))
        continueRound(id)
    }

    /// 換人接手: the member out of quota hands their unfinished tasks in this round to another member.
    public func handOverQuotaWork(_ id: UUID, from agent: MemberID, to other: MemberID) {
        guard state.storageAvailable, let index = flowIndex(id), agent != other, archive.projectFlows[index].members.contains(other),
              let round = archive.projectFlows[index].activeRound, var plan = archive.projectFlows[index].plan else { return }
        for t in plan.tasks.indices where plan.tasks[t].roundKey == round.key && plan.tasks[t].member == agent
            && [.pending, .failed, .fixing].contains(plan.tasks[t].status) {
            plan.tasks[t].member = other
            // A fix carries on in its copy; anything else starts over.
            if plan.tasks[t].status != .fixing { plan.tasks[t].status = .pending }
            plan.tasks[t].failedAt = nil
            plan.tasks[t].error = nil
        }
        archive.projectFlows[index].plan = plan
        // The member is still out of quota: reviews that need them keep waiting.
        archive.projectFlows[index].paused = false
        persist()
        continueRound(id)
    }

    private func continueRound(_ id: UUID) {
        guard let index = flowIndex(id), archive.projectFlows[index].activeRound?.status == .executing,
              !archive.projectFlows[index].paused else { return }
        if running { pendingRun = id } else { runRound(id) }
    }

    // MARK: Acceptance

    /// Round report (checked against the files unless 快速推進), then the user's acceptance.
    private func checkRound(_ id: UUID, round: FlowRound, workspace: ProjectWorkspace) async throws {
        guard let index = flowIndex(id), let lead = archive.projectFlows[index].lead,
              var plan = archive.projectFlows[index].plan,
              let r = plan.rounds.firstIndex(where: { $0.id == round.id }) else { return }
        plan.rounds[r].status = .checking
        plan.rounds[r].changes = workspace.roundChanges(round.id)
        archive.projectFlows[index].plan = plan
        persist()
        let flow = archive.projectFlows[index]
        let verify = flow.reviewLevel != .fast
        context.show(.reporting(lead: memberName(lead)))
        let report = try await context.call(id, agent: lead,
            prompt: ProjectFlowEngine.roundCheckPrompt(plan.rounds[r], flow: flow, tasks: plan.tasks(in: round),
                                                       checker: lead, names: memberNames, verify: verify, persona: MemberPersona.workPersona(for: lead, in: archive)),
            folder: workspace.rounds.workingDirectory(round.id).path, access: .readFiles)
        guard let current = flowIndex(id) else { return }
        archive.projectFlows[current].plan?.rounds[r].report = report
        archive.projectFlows[current].plan?.rounds[r].status = .awaitingAcceptance
        if let reported = archive.projectFlows[current].plan?.rounds[r] {
            postRecord(id, from: lead, ProjectFlowEngine.roundReportCard(reported))
        }
        archive.projectFlows[current].step = .acceptance
        services.notify(.awaitingAcceptance(project: flow.title, round: round.title))
    }

    public func roundChanges(_ id: UUID) -> [FileChange] {
        guard let flow = flowIndex(id).map({ archive.projectFlows[$0] }), let round = flow.activeRound else { return [] }
        return flowWorkspace(id)?.roundChanges(round.id) ?? []
    }

    public func preview(_ id: UUID, path: String) -> (before: String, after: String)? {
        guard let flow = flowIndex(id).map({ archive.projectFlows[$0] }), let round = flow.activeRound else { return nil }
        return try? flowWorkspace(id)?.preview(round: round.id, path: path)
    }

    /// Step 5: 通過 writes the round into the project folder (conflict-checked).
    public func acceptRound(_ id: UUID) {
        guard state.storageAvailable, !running, let index = flowIndex(id), let round = archive.projectFlows[index].activeRound,
              round.status == .awaitingAcceptance, let workspace = flowWorkspace(id) else { return }
        do {
            try workspace.acceptRound(round.id, original: archive.projectFlows[index].folder)
        } catch {
            services.report(.applyFailed(error)); return
        }
        let r = archive.projectFlows[index].currentRound
        archive.projectFlows[index].plan?.rounds[r].status = .accepted
        postRecord(id, from: nil, ProjectFlowEngine.acceptanceCard(round, accepted: true))
        let rounds = archive.projectFlows[index].plan?.rounds.count ?? 0
        if r + 1 < rounds {
            archive.projectFlows[index].currentRound = r + 1
            archive.projectFlows[index].step = .executing // waits for 按原計劃開始 / 要求修改方案
            persist()
        } else {
            persist()
            writeCompletion(id)
        }
    }

    /// 駁回: the round goes back with the user's opinion; each member gets a fix task on the same copy.
    public func returnRound(_ id: UUID, opinion: String) {
        guard state.storageAvailable, !running, let index = flowIndex(id), var plan = archive.projectFlows[index].plan,
              let round = archive.projectFlows[index].activeRound, round.status == .awaitingAcceptance else { return }
        let text = opinion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { services.report(.revisionRequired); return }
        let r = archive.projectFlows[index].currentRound
        plan.rounds[r].userOpinion = String(text.prefix(4_000))
        plan.rounds[r].status = .executing
        postRecord(id, from: nil, ProjectFlowEngine.acceptanceCard(round, accepted: false, opinion: text))
        let owners = Array(Set(plan.tasks(in: round).map(\.member))).sorted { $0.rawValue < $1.rawValue }
        for (n, member) in owners.enumerated() {
            // A fix covers the files this member's tasks listed, so fixes by different members can run at once.
            let mine = plan.tasks(in: round).filter { $0.member == member }
            let files = mine.contains { $0.files.isEmpty } ? [] : mine.flatMap(\.files)
            plan.tasks.append(FlowTask(key: "\(round.key)-fix\(plan.tasks.count + n)", roundKey: round.key,
                                       title: AppName.revisionTask.text(), member: member, goal: text,
                                       criteria: ["驗收意見中提到的問題都已處理"], files: files))
        }
        archive.projectFlows[index].plan = plan
        archive.projectFlows[index].step = .executing
        persist()
        runRound(id)
    }

    /// Step 6: the lead writes the whole-work summary.
    private func writeCompletion(_ id: UUID) {
        guard let index = flowIndex(id), let lead = archive.projectFlows[index].lead else { return }
        let flow = archive.projectFlows[index]
        job(id, activity: .summarizing(lead: memberName(lead))) { [self] in
            let summary = try await context.call(id, agent: lead, prompt: ProjectFlowEngine.completionPrompt(flow, names: memberNames, writer: lead,
                                                                                                   persona: MemberPersona.workPersona(for: lead, in: archive)),
                                         folder: flow.folder, access: .readOnly)
            guard let current = flowIndex(id) else { return }
            archive.projectFlows[current].completionReport = summary
            archive.projectFlows[current].step = .completed
            postRecord(id, from: lead, ProjectFlowEngine.completionCard(summary))
            services.notify(.completed(project: flow.title))
        }
    }

    /// 開始新的一段工作: keeps the room and carries this segment's summary forward.
    public func startNewSegment(_ id: UUID) {
        guard state.storageAvailable, let index = flowIndex(id), !running, archive.projectFlows[index].step == .completed else { return }
        archive.projectFlows[index].previousSummary = archive.projectFlows[index].completionReport
        archive.projectFlows[index].completionReport = ""
        archive.projectFlows[index].plan = nil
        archive.projectFlows[index].planRequests = []
        archive.projectFlows[index].currentRound = 0
        archive.projectFlows[index].lead = nil
        archive.projectFlows[index].segment += 1
        archive.projectFlows[index].step = .discussion
        persist()
    }

    // MARK: Talking to members at work

    /// @ a member at work: 安排新任務.
    @discardableResult
    public func addTask(_ id: UUID, member: MemberID, goal: String) -> Bool {
        guard state.storageAvailable, let index = flowIndex(id), var plan = archive.projectFlows[index].plan,
              let round = archive.projectFlows[index].activeRound, round.status != .accepted else { return false }
        let text = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = 4_000
        guard !text.isEmpty, text.count <= limit else {
            services.report(.invalidTask(limit: limit))
            return false
        }
        plan.tasks.append(FlowTask(key: "\(round.key)-add\(plan.tasks.count)", roundKey: round.key,
                                   title: String(text.prefix(40)), member: member, goal: text))
        archive.projectFlows[index].plan = plan
        persist()
        return true
    }

    /// @ a member at work: 補充到他目前的任務.
    @discardableResult
    public func supplementTask(_ id: UUID, member: MemberID, text: String) -> Bool {
        guard state.storageAvailable else { return false }
        let limit = 2_000
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= limit else {
            services.report(.invalidSupplement(limit: limit))
            return false
        }
        guard let index = flowIndex(id), let plan = archive.projectFlows[index].plan,
              let target = plan.tasks.first(where: { $0.member == member && [.running, .fixing, .reviewing].contains($0.status) })
                ?? plan.tasks.first(where: { $0.member == member && $0.status == .pending }) else {
            services.report(.noTargetTask); return false
        }
        updateTask(id, target.id) { $0.supplements.append(text) }
        return true
    }

    /// 成員匯報: ask a member about their work (read-only, no task changes).
    public func ask(_ id: UUID, member: MemberID, question: String, answer: @escaping (String) -> Void) {
        guard state.storageAvailable, let flow = flowIndex(id).map({ archive.projectFlows[$0] }), !running else { return }
        job(id, activity: .answering(member: memberName(member))) { [self] in
            answer(try await context.call(id, agent: member, prompt: ProjectFlowEngine.askMemberPrompt(question, member: member, flow: flow, names: memberNames,
                                                                                               persona: MemberPersona.workPersona(for: member, in: archive)),
                                  folder: flow.folder, access: .readFiles))
        }
    }

    private var writableStore: LocalStateStore? { state.storageAvailable ? state.persistence : nil }
    public var canDelete: Bool { !running && writableStore != nil }

    public func interruptedProjects() throws -> [InterruptedProject] {
        try writableStore?.projectJournal.pending(in: archive) ?? []
    }

    public func dismissInterruptedProject(_ item: InterruptedProject) throws {
        guard !running else { throw ProjectDismissalError.projectRunning }
        guard let store = writableStore else { throw CocoaError(.fileWriteNoPermission) }
        try store.projectJournal.dismiss(item, in: archive)
    }

    public func restoreInterruptedProject(_ id: UUID) throws {
        guard !running, let store = writableStore else { throw CocoaError(.fileWriteNoPermission) }
        let updated = try store.projectJournal.restoring(id, into: archive)
        try store.save(updated)
        archive = updated
        try? store.projectJournal.clear(id)
    }

    /// Save the proposed removal before moving any unaccepted work. The usual
    /// persist() can skip a write and does not tell us whether it succeeded.
    @discardableResult
    public func delete(_ id: UUID) -> Bool {
        guard !running, let index = flowIndex(id) else { return false }
        guard let store = writableStore else {
            services.report(.storageUnavailable)
            return false
        }
        let journal = store.projectJournal
        let copies = journal.copies(id)
        let hasCopies: Bool
        let flow = archive.projectFlows[index]
        do { hasCopies = try journal.begin(flow, room: archive.rooms.first { $0.id == flow.roomID }) }
        catch {
            services.report(.locatingCopiesFailed(error))
            return false
        }
        var updated = archive
        let removed = updated.projectFlows.remove(at: index)
        if let roomID = removed.roomID { updated.rooms.removeAll { $0.id == roomID } }
        do { try store.save(updated) }
        catch {
            if hasCopies { try? journal.clear(id) }
            services.report(.savingDeletionFailed(error))
            return false
        }
        do {
            if hasCopies { try services.moveToTrash(journal.verifiedCopies(id)) }
        } catch let moveError {
            // The in-memory archive still holds the project and its room.
            do { try store.save(archive) }
            catch {
                services.report(.restoringDeletionFailed(copies: copies, cause: error))
                return false
            }
            try? journal.clear(id)
            services.report(.movingCopiesFailed(moveError))
            return false
        }
        archive = updated
        if hasCopies { try? journal.clear(id) }
        return true
    }

    // MARK: Plumbing

    /// Runs one flow job; errors stop the job and are shown, never retried automatically.
    private func job(_ id: UUID, activity: ProjectStage, _ body: @escaping () async throws -> Void) {
        guard !running else { return }
        running = true
        context.begin(activity)
        Task {
            do { try await body() }
            catch {
                if let index = flowIndex(id) { archive.projectFlows[index].paused = true }
                services.report(context.cancelled ? nil : .paused(detail: error.localizedDescription))
            }
            running = false
            context.end()
            persist()
            if let next = pendingRun {
                pendingRun = nil
                continueRound(next)
            }
        }
    }
}
