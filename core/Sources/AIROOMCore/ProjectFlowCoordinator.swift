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

package enum ProjectDismissalError: Error {
    case projectRunning
}

/// Runs project flows: discussion, the lead's plan, rounds of tasks in their own copies,
/// the owner's acceptance and the closing summary. Each task's work, review and disputes
/// are `FlowTaskRunner`'s; the CLI calls and progress line are `ProjectFlowContext`'s;
/// deleting a project and recovering a half-deleted one are `ProjectRemoval`'s.
@MainActor
public final class ProjectFlowCoordinator: ProjectFlowRecords, StoppableWork {
    let state: any SavedStateHolding
    private let context: ProjectFlowContext
    private let tasks: FlowTaskRunner
    private let removal: ProjectRemoval
    /// Rounds to pick up again once the current flow job ends (a ruling or a new task arrived meanwhile).
    private var pendingRuns: [UUID] = []
    /// The project whose lead is rewriting the plan: what is added to its open rounds now would go with the old plan.
    private var drafting: UUID?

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
        removal = ProjectRemoval(state: state, report: services.report, moveToTrash: services.moveToTrash)
    }

    private var services: ProjectFlowServices { context.services }
    var canReviewLimit: Bool { state.storageAvailable && !running && !services.activity.roomRunning && drafting == nil }
    var lastLimitReview: RoundLimitReview?
    public var isRunning: Bool { running }
    public private(set) var runningProjectID: UUID?

    private var running: Bool {
        get { services.activity.flowRunning }
        set { services.activity.flowRunning = newValue }
    }
    private var quotaWaits: any FlowQuotaWaiting { services.quotaWaits }

    // MARK: A round interrupted during acceptance

    private func writeRecovery(_ id: UUID) -> ProjectWriteRecovery? {
        guard let index = flowIndex(id), let store = state.persistence else { return nil }
        return ProjectWriteRecovery(root: store.root, flow: archive.projectFlows[index])
    }

    package func hasPendingWrite(_ id: UUID) -> Bool {
        writeRecovery(id)?.hasPendingWrite ?? false
    }

    package func writeCheck(_ id: UUID) -> ProjectWriteCheck? {
        writeRecovery(id)?.check()
    }

    public func pendingWrite(_ id: UUID) -> ProjectWriteNotice? {
        writeRecovery(id)?.notice()
    }

    private func canChangeRound(_ id: UUID) -> Bool {
        do {
            #if os(Windows)
            try state.persistence?.projectJournal.requireRestoredCopies(id, in: archive)
            #endif
            try writeRecovery(id)?.requireClear()
            return true
        } catch { services.report(.applyFailed(error)); return false }
    }

    private func resolveWrite(_ notice: ProjectWriteNotice, manual: Bool) throws {
        guard state.storageAvailable, !running, !services.activity.roomRunning,
              let recovery = writeRecovery(notice.projectID) else { throw WorkspaceError.invalidPhase }
        try recovery.resolve(notice, manual: manual, onRetained: { files in
            services.report(.retainedPreparations(files))
        }, trash: services.moveToTrash)
    }

    public func recoverWrite(_ notice: ProjectWriteNotice) throws {
        try resolveWrite(notice, manual: false)
    }

    public func finishManualWrite(_ notice: ProjectWriteNotice) throws {
        try resolveWrite(notice, manual: true)
    }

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

    /// Decisions and meeting entries are made synchronously together. A failed
    /// first write can still be rolled back without replaying a member's work.
    private func saveDecision(revertingTo previous: SavedState, onFailure report: ProjectReport? = nil) -> Bool {
        guard let save = services.saveOwnerDecision else { persist(); return true }
        guard save() else {
            archive = previous
            if let report { services.report(report) }
            return false
        }
        return true
    }

    /// Step 2 → 3: the chosen lead drafts the plan.
    public func chooseLead(_ id: UUID, agent: MemberID) {
        guard state.storageAvailable, canChangeRound(id), let index = flowIndex(id), !running, archive.projectFlows[index].members.contains(agent) else { return }
        let previous = archive
        archive.projectFlows[index].lead = agent
        archive.projectFlows[index].step = .leader
        guard saveDecision(revertingTo: previous) else { return }
        draftPlan(id)
    }

    /// Check the whole owner input before changing the review level, reopening
    /// a copy, or appending a request. The UI keeps the draft on refusal.
    private func ownerInput(_ text: String) -> String? {
        let limit = 4_000
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count <= limit else {
            services.report(.ownerInputTooLong(limit: limit))
            return nil
        }
        return value
    }

    @discardableResult
    public func requestPlanChange(_ id: UUID, note: String) -> Bool {
        guard state.storageAvailable, canChangeRound(id), let index = flowIndex(id), !running,
              archive.projectFlows[index].canRevisePlan else { return false }
        guard let value = ownerInput(note), !value.isEmpty else { return false }
        let previous = archive
        if archive.projectFlows[index].pendingPlanChange != value {
            archive.projectFlows[index].planRequests.append(value)
        }
        archive.projectFlows[index].revisionPending = true
        guard saveDecision(revertingTo: previous) else { return false }
        draftPlan(id)
        return true
    }

    @discardableResult
    public func retryPlanChange(_ id: UUID) -> Bool {
        guard let index = flowIndex(id), let text = archive.projectFlows[index].pendingPlanChange else { return false }
        return requestPlanChange(id, note: text)
    }

    private func draftPlan(_ id: UUID) {
        guard let index = flowIndex(id), let lead = archive.projectFlows[index].lead else { return }
        let flow = archive.projectFlows[index]
        let discussion = flow.roomID.flatMap { roomID in archive.rooms.first { $0.id == roomID } }
            .map { RoomPromptBuilder.snapshot(room: $0, maxEntries: 60, maxCharacters: 14_000, language: archive.settings.language).transcript } ?? ""
        let prompt = ProjectPlanPrompt(flow, discussion: discussion, names: memberNames, ownerName: archive.settings.ownerName,
                                       persona: MemberPersona.workPersona(for: lead, in: archive))
        drafting = id
        job(id, activity: .planning(lead: memberName(lead))) { [self] in
            defer { drafting = nil }
            let text = try await context.call(id, agent: lead, folder: flow.folder, access: .readFiles,
                                              stage: "", build: prompt.request(limit:))
            guard !context.cancelled, let current = flowIndex(id) else { return }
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
            archive.projectFlows[current].revisionPending = nil
            archive.projectFlows[current].paused = false
            addRecord(id, from: lead, ProjectFlowEngine.planCard(plan))
            persist()
            services.notify(.planReady(project: flow.title))
        }
    }

    /// Step 3 → 4: the user confirms the plan and starts work.
    @discardableResult
    public func confirmPlan(_ id: UUID, reviewLevel: ReviewLevel, note: String = "") -> Bool {
        beginRound(id, note: note, reviewLevel: reviewLevel)
    }

    /// 按原計劃開始 (with an optional 附言 for this round).
    @discardableResult
    public func startRound(_ id: UUID, note: String) -> Bool {
        beginRound(id, note: note, reviewLevel: nil)
    }

    private func beginRound(_ id: UUID, note: String, reviewLevel: ReviewLevel?) -> Bool {
        guard state.storageAvailable, canChangeRound(id), let index = flowIndex(id), !running,
              reviewLevel == nil || archive.projectFlows[index].step == .plan,
              var plan = archive.projectFlows[index].plan else { return false }
        let roundIndex = archive.projectFlows[index].currentRound
        guard plan.rounds.indices.contains(roundIndex), let note = ownerInput(note) else { return false }
        let previous = archive
        if let reviewLevel { archive.projectFlows[index].reviewLevel = reviewLevel }
        plan.rounds[roundIndex].startNote = note
        plan.rounds[roundIndex].status = .executing
        addRecord(id, from: nil, ProjectFlowEngine.startCard(version: plan.version, level: archive.projectFlows[index].reviewLevel,
                                                             round: plan.rounds[roundIndex], note: plan.rounds[roundIndex].startNote))
        archive.projectFlows[index].plan = plan
        archive.projectFlows[index].step = .executing
        archive.projectFlows[index].revisionPending = nil
        archive.projectFlows[index].paused = false
        quotaWaits.clear(id, refreshingAccounts: false)
        guard saveDecision(revertingTo: previous) else { return false }
        runRound(id)
        return true
    }

    // MARK: Running

    public func pause(_ id: UUID) {
        guard runningProjectID == id, running, state.canEdit, let index = flowIndex(id) else { return }
        archive.projectFlows[index].paused = true
        context.show(.pauseRequested)
        persist()
    }

    /// 繼續 / 接著做: failed tasks go again (a fix or review resumes on its copy); quota waits are cleared.
    /// A segment whose rounds are all accepted only lacks its summary, which is asked for again.
    public func resume(_ id: UUID, decision: MissingRoundCopy.Decision? = nil) {
        guard state.storageAvailable, canChangeRound(id), let index = flowIndex(id), !running else { return }
        let previous = archive
        if archive.projectFlows[index].awaitsWithOpenTasks {
            return finishOpenTasks(id, decision: decision, clearQuota: true)
        }
        guard decision == nil else { services.report(.applyFailed(WorkspaceError.invalidPhase)); return }
        archive.projectFlows[index].paused = false
        quotaWaits.clear(id, refreshingAccounts: true)
        if archive.projectFlows[index].lacksSummary {
            guard saveDecision(revertingTo: previous, onFailure: .storageUnavailable) else { return }
            writeCompletion(id)
            return
        }
        // A round report that stopped part-way is written again from the finished tasks.
        if archive.projectFlows[index].activeRound?.status == .checking {
            archive.projectFlows[index].plan?.rounds[archive.projectFlows[index].currentRound].status = .executing
        }
        // A failed task is retried only because the user pressed Continue.
        if let round = archive.projectFlows[index].activeRound, round.status == .executing, var plan = archive.projectFlows[index].plan,
           let workspace = flowWorkspace(id) {
            for t in plan.tasks.indices where plan.tasks[t].roundKey == round.key
                && ![.done, .disputed, .pending].contains(plan.tasks[t].status) { FlowMergeRecovery.resume(&plan.tasks[t], in: workspace) }
            archive.projectFlows[index].plan = plan
        }
        guard saveDecision(revertingTo: previous, onFailure: .storageUnavailable) else { return }
        if archive.projectFlows[index].activeRound?.status == .executing { runRound(id) }
    }

    /// Project controls are scoped. The unqualified stop remains for Stop All.
    public func stop(_ id: UUID) { if runningProjectID == id { stop() } }

    public func stop() {
        context.cancel()
        // The round stays executable, but only a new, explicit Continue may start it.
        pendingRuns.removeAll()
    }

    public func setParallel(_ id: UUID, _ value: Int) {
        guard state.canEdit, let index = flowIndex(id) else { return }
        archive.projectFlows[index].maxParallel = min(3, max(1, value))
        persist()
    }

    /// Step 4: ready tasks run side by side (one per member, files not overlapping, up to
    /// the flow's limit), each in its own copy. A failure doesn't stop the others.
    private func runRound(_ id: UUID) {
        guard canChangeRound(id), let started = flowIndex(id), let round = archive.projectFlows[started].activeRound,
              let workspace = flowWorkspace(id) else { return }
        job(id, activity: .runningRound(archive.projectFlows[started].currentRound + 1)) { [self] in
            guard let index = flowIndex(id) else { return }
            // Finished work is in the round's copy. Without one, as in a state opened on another computer, it is done again.
            let whole = try workspace.hasWorkToResume(in: round, plan: archive.projectFlows[index].plan)
            if !whole { archive.projectFlows[index].plan?.repeatTasks(in: round) }
            // The saved state can be older than the round's copy: what was merged into it is done. No job was running, so
            // a task that still says it is was cut off, also when a ruling and not 繼續 brought the round back.
            guard var restored = archive.projectFlows[index].plan else { return }
            let recovery = FlowMergeRecovery(workspace: workspace, round: round)
            let recoveredMerges = try recovery.restore(&restored, whole: whole)
            if !recoveredMerges.isEmpty {
                archive.projectFlows[index].plan = restored
                guard state.persistConfirmed() else {
                    archive.projectFlows[index].paused = true
                    services.report(.storageUnavailable)
                    return
                }
                for merge in recoveredMerges {
                    try merge.finish(in: workspace.tasks, onOverlap: { [self] task, files in
                        try preserveOverlappingTask(id, round: round.id, task: task, files: files, in: workspace)
                    })
                }
            } else if restored != archive.projectFlows[index].plan {
                archive.projectFlows[index].plan = restored
                persist()
            }
            var failures: [UUID: String] = [:]
            let untouched = archive.projectFlows[index].plan?.tasks(in: round).allSatisfy {
                $0.status == .pending && $0.retryOnCurrentRound == nil
            } == true
            _ = try workspace.roundFolder(round.id, original: archive.projectFlows[index].folder, fresh: untouched)
            if !untouched { _ = try workspace.rounds.inventory(workspace.rounds.workingDirectory(round.id)) }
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
                        failures[taskID] = message
                    }
                }
            }
            context.clearActivities()
            guard let current = flowIndex(id), let plan = archive.projectFlows[current].plan else { return }
            if context.cancelled { archive.projectFlows[current].paused = true; return }
            let roundTasks = plan.tasks(in: round)
            if plan.isFinished(round) {
                try await checkRound(id, round: round, workspace: workspace)
            } else if let failed = roundTasks.first(where: { $0.status == .failed }) {
                archive.projectFlows[current].paused = true
                // A saved error can have the reviewer's whole reply after its first line.
                let saved = failed.error.map { failed.failedAt == .reviewing ? String($0.prefix { !$0.isNewline }) : $0 }
                services.report(.paused(detail: failures[failed.id] ?? saved ?? failed.title))
            } else if !archive.projectFlows[current].paused, archive.projectFlows[current].canContinue {
                // Not only a ruling is missing, which would bring the round back by itself.
                archive.projectFlows[current].paused = true
                let names = Set(archive.projectFlows[current].quotaWaits.map { memberName($0.agent) })
                if !names.isEmpty { services.report(.waitingForQuota(members: names)) }
            }
        }
    }

    /// The owner rules on an author's disputes (支持作者 / 維持複核), then the task goes on.
    public func ruleDisputes(_ id: UUID, taskID: UUID, verdicts: [String: FlowVerdict]) {
        guard state.storageAvailable, canChangeRound(id), let current = task(id, taskID), current.status == .disputed, leadRulings[taskID] == nil else { return }
        var ruled = current
        ProjectFlowEngine.applyRulings(&ruled, verdicts: verdicts)
        guard ruled.status != .disputed else { services.report(.unresolvedDisputes); return }
        let previous = archive
        addRecord(id, from: nil, ProjectFlowEngine.rulingCard(ruled, rulings: Array(ruled.rulings.dropFirst(current.rulings.count)), names: memberNames))
        guard editTask(id, taskID, { $0 = ruled }),
              saveDecision(revertingTo: previous, onFailure: .storageUnavailable) else { return }
        continueRound(id)
    }

    /// Tasks can queue behind another project. A stop clears the entire queue,
    /// while a pause request applies only to the project currently running.
    package func taskHandoff(for flow: ProjectFlow, from agent: MemberID,
                             blocked: (MemberID) -> Bool = { _ in false }) -> ProjectTaskHandoff? {
        guard !running || (!context.cancelled && (runningProjectID != flow.id || !flow.paused)) else { return nil }
        return ProjectTaskHandoff(flow: flow, from: agent, archive: archive, blocked: blocked)
    }

    /// 換人接手: the member out of quota hands their unfinished tasks in this round to another member.
    public func handOverQuotaWork(_ id: UUID, from agent: MemberID, to other: MemberID) {
        guard state.storageAvailable, canChangeRound(id), let index = flowIndex(id),
              let round = archive.projectFlows[index].activeRound, var plan = archive.projectFlows[index].plan else { return }
        guard drafting != id else { services.report(.planInRevision); return }
        let flow = archive.projectFlows[index]
        if let handoff = ProjectWritingHandoff(flow: flow, from: agent, archive: archive) {
            guard !running, !services.activity.roomRunning, handoff.candidates.contains(other),
                  !quotaWaits.unavailableMembers(id).contains(other) else { return }
            switch handoff.kind {
            case .round:
                guard let workspace = context.reportWorkspace(id, round: round) else { return }
                archive.projectFlows[index].paused = false
                job(id, activity: .reporting(lead: memberName(other))) { [self] in
                    try await checkRound(id, round: round, workspace: workspace, delegate: other)
                }
            case .summary:
                archive.projectFlows[index].paused = false
                writeCompletion(id, delegate: other)
            }
            return
        }
        guard let handoff = taskHandoff(for: flow, from: agent),
              handoff.candidates.contains(other), !quotaWaits.unavailableMembers(id).contains(other) else { return }
        let workspace = round.status == .checking ? context.reportWorkspace(id, round: round) : flowWorkspace(id)
        guard round.status != .checking || workspace != nil else { return }
        plan.rounds[flow.currentRound].status = .executing
        for t in handoff.indices {
            plan.tasks[t].member = other
            FlowMergeRecovery.resume(&plan.tasks[t], in: workspace)
            plan.tasks[t].error = nil
        }
        let previous = archive
        archive.projectFlows[index].plan = plan
        // The member is still out of quota: reviews that need them keep waiting.
        archive.projectFlows[index].paused = false
        guard saveDecision(revertingTo: previous, onFailure: .storageUnavailable) else { return }
        continueRound(id)
    }

    private func continueRound(_ id: UUID) {
        guard let index = flowIndex(id), archive.projectFlows[index].activeRound?.status == .executing,
              !archive.projectFlows[index].paused else { return }
        if !running { runRound(id) }
        else if !context.cancelled, !pendingRuns.contains(id) { pendingRuns.append(id) }
    }

    // MARK: Acceptance

    /// Round report (checked against the files unless 快速推進), then the user's acceptance.
    private func checkRound(_ id: UUID, round: FlowRound, workspace: ProjectWorkspace, delegate: MemberID? = nil) async throws {
        guard let index = flowIndex(id), let writer = delegate ?? archive.projectFlows[index].lead,
              var plan = archive.projectFlows[index].plan,
              let r = plan.rounds.firstIndex(where: { $0.id == round.id }) else { return }
        plan.rounds[r].status = .checking
        try workspace.recordChanges(for: &plan.rounds[r])
        archive.projectFlows[index].plan = plan
        if context.pauseForLeadQuota(id, delegate: delegate) { return }
        persist()
        let flow = archive.projectFlows[index]
        let verify = flow.reviewLevel != .fast
        context.show(.reporting(lead: memberName(writer)))
        let request = RoundReportPrompt(plan.rounds[r], flow: flow, tasks: plan.tasks(in: round), checker: writer,
                                        names: memberNames, verify: verify, persona: MemberPersona.workPersona(for: writer, in: archive))
        var parts = [String](), offset = 0
        repeat {
            let part = try await context.call(id, agent: writer, folder: workspace.rounds.workingDirectory(round.id).path,
                                              access: .readFiles, stage: "") { space in
                let batch = try request.next(from: offset, limit: space)
                offset = batch.end
                return batch.text
            }
            guard let current = flowIndex(id) else { return }
            guard archive.projectFlows[current].plan?.isFinished(round) == true else {
                // A task added during any batch invalidates all parts of the report.
                archive.projectFlows[current].plan?.rounds[r].status = .executing
                if context.cancelled { archive.projectFlows[current].paused = true }
                continueRound(id)
                return
            }
            if context.cancelled { archive.projectFlows[current].paused = true; return }
            if offset < request.count && archive.projectFlows[current].paused { return }
            parts.append(part)
        } while offset < request.count
        guard let current = flowIndex(id) else { return }
        let report = parts.joined(separator: "\n\n")
        archive.projectFlows[current].plan?.rounds[r].report = report
        archive.projectFlows[current].plan?.rounds[r].status = .awaitingAcceptance
        archive.projectFlows[current].step = .acceptance
        if let reported = archive.projectFlows[current].plan?.rounds[r] {
            addRecord(id, from: writer, ProjectFlowEngine.roundReportCard(reported))
        }
        persist()
        services.notify(.awaitingAcceptance(project: flow.title, round: round.title))
    }

    /// The files the round changed. Without its copy, all there is to show is what the report listed.
    public func roundChanges(_ id: UUID) throws -> [FileChange] {
        guard let index = flowIndex(id), let round = archive.projectFlows[index].activeRound else { return [] }
        if round.status == .accepted { return round.changes }
        guard let workspace = try reviewWorkspace(id) else { throw WorkspaceError.invalidPhase }
        return try workspace.changesForReview(round)
    }

    public func preview(_ id: UUID, path: String) -> (before: String, after: String)? {
        guard let flow = flowIndex(id).map({ archive.projectFlows[$0] }), let round = flow.activeRound else { return nil }
        return reportedPreview(id, round: round.id, path: path)
    }

    /// Step 5: 通過 writes the round into the project folder (conflict-checked).
    public func acceptRound(_ id: UUID, decision: MissingRoundCopy.Decision? = nil) {
        acceptRound(id, review: nil, decision: decision)
    }

    package func acceptRound(_ id: UUID, review: DeletionReview?, decision: MissingRoundCopy.Decision? = nil) {
        guard state.storageAvailable, canChangeRound(id), !running, let index = flowIndex(id), let round = archive.projectFlows[index].activeRound,
              round.status == .awaitingAcceptance, let workspace = flowWorkspace(id) else { return }
        guard archive.projectFlows[index].plan?.isFinished(round) == true else {
            return finishOpenTasks(id, decision: decision, clearQuota: false)
        }
        guard decision == nil else { services.report(.applyFailed(WorkspaceError.invalidPhase)); return }
        do {
            try workspace.acceptRound(round.id, original: archive.projectFlows[index].folder, reported: round.changes, review: review)
        } catch is DeletionReview.NeedsDecision {
            return
        } catch {
            services.report(.applyFailed(error)); return
        }
        let r = archive.projectFlows[index].currentRound
        let accepted = round.accepting(review, language: archive.settings.language)
        archive.projectFlows[index].plan?.rounds[r] = accepted
        archive.projectFlows[index].paused = false // A pause asked for during the report ended with it.
        addRecord(id, from: nil, ProjectFlowEngine.acceptanceCard(accepted, accepted: true))
        let rounds = archive.projectFlows[index].plan?.rounds.count ?? 0
        let isLast = r + 1 >= rounds
        if !isLast {
            archive.projectFlows[index].currentRound = r + 1
            archive.projectFlows[index].step = .executing // waits for 按原計劃開始 / 要求修改方案
        }
        // A saved state that still says "waiting for acceptance" needs the copy to see that its files are written.
        let saved = state.persistConfirmed()
        if saved { workspace.dropRound(round.id) }
        #if os(Windows)
        if !saved, services.saveOwnerDecision != nil {
            // Files are already applied. Keep the accepted state and copy for
            // a save retry. Only an explicit resume can request the summary.
            services.report(.acceptanceNotSaved(lastRound: isLast))
            return
        }
        #endif
        if isLast { writeCompletion(id) }
    }

    public func missingCopy(_ id: UUID, for action: MissingRoundCopy.Action) throws -> MissingRoundCopy? {
        guard let index = flowIndex(id) else { throw WorkspaceError.invalidPhase }
        return try ProjectRoundReopening(flow: archive.projectFlows[index], workspace: reviewWorkspace(id), action: action).question()
    }

    private struct ReopeningNotSaved: Error {}

    private func reopenRound(_ id: UUID, for action: MissingRoundCopy.Action, decision: MissingRoundCopy.Decision?,
                             update: () -> Void = {}) -> Bool {
        guard let index = flowIndex(id), let round = archive.projectFlows[index].activeRound else { return false }
        let workspace = flowWorkspace(id)
        guard workspace != nil || state.persistence == nil else { services.report(.storageUnavailable); return false }
        let previous = archive
        do {
            let check = ProjectRoundReopening(flow: archive.projectFlows[index], workspace: workspace, action: action)
            try check.reopen(decision) { keep in
                archive.projectFlows[index].reopen(round, keepingTasks: keep)
                update()
                let failure: ProjectReport? = action == .finishTasks ? .storageUnavailable : nil
                guard saveDecision(revertingTo: previous, onFailure: failure) else { throw ReopeningNotSaved() }
            }
            return true
        } catch is ReopeningNotSaved { return false }
        catch { services.report(.applyFailed(error)); return false }
    }

    private func finishOpenTasks(_ id: UUID, decision: MissingRoundCopy.Decision?, clearQuota: Bool) {
        guard reopenRound(id, for: .finishTasks, decision: decision, update: {
            if clearQuota { quotaWaits.clear(id, refreshingAccounts: true) }
        }) else { return }
        if !clearQuota { services.report(.openTasks) }
        continueRound(id)
    }

    /// 駁回: the round goes back with the user's opinion; each member gets a fix task on the same copy.
    /// False when it could not, so the owner keeps what they wrote.
    @discardableResult
    public func returnRound(_ id: UUID, opinion: String, decision: MissingRoundCopy.Decision? = nil) -> Bool {
        guard state.storageAvailable, canChangeRound(id), !running, let index = flowIndex(id),
              let round = archive.projectFlows[index].activeRound, round.status == .awaitingAcceptance else { return false }
        guard let text = ownerInput(opinion) else { return false }
        guard !text.isEmpty else { services.report(.revisionRequired); return false }
        guard reopenRound(id, for: .revise, decision: decision, update: {
            let r = archive.projectFlows[index].currentRound
            archive.projectFlows[index].plan?.rounds[r].userOpinion = text
            addRecord(id, from: nil, ProjectFlowEngine.acceptanceCard(round, accepted: false, opinion: text))
            archive.projectFlows[index].plan?.addRevisions(for: round, opinion: text)
        }) else { return false }
        runRound(id)
        return true
    }

    /// A delegated round report does not also assign its writer to the summary.
    private func writeCompletion(_ id: UUID, delegate: MemberID? = nil) {
        guard let index = flowIndex(id), let writer = delegate ?? archive.projectFlows[index].lead else { return }
        let flow = archive.projectFlows[index]
        if context.pauseForLeadQuota(id, delegate: delegate) { return }
        job(id, activity: .summarizing(lead: memberName(writer))) { [self] in
            let prompt = ProjectFlowEngine.completionPrompt(flow, names: memberNames, writer: writer,
                                                            persona: MemberPersona.workPersona(for: writer, in: archive))
            let summary = try await context.call(id, agent: writer, prompt: prompt, folder: flow.folder, access: .readOnly)
            guard let current = flowIndex(id), archive.projectFlows[current].lacksSummary else { return }
            if context.cancelled { archive.projectFlows[current].paused = true; return }
            archive.projectFlows[current].completionReport = summary
            archive.projectFlows[current].step = .completed
            archive.projectFlows[current].quotaWaits = []
            addRecord(id, from: writer, ProjectFlowEngine.completionCard(summary))
            persist()
            services.notify(.completed(project: flow.title))
        }
    }

    /// 開始新的一段工作: keeps the room and carries this segment's summary forward.
    public func startNewSegment(_ id: UUID) {
        guard state.storageAvailable, canChangeRound(id), let index = flowIndex(id), !running, archive.projectFlows[index].step == .completed else { return }
        archive.projectFlows[index].previousSummary = archive.projectFlows[index].completionReport
        archive.projectFlows[index].completionReport = ""
        archive.projectFlows[index].plan = nil
        archive.projectFlows[index].planRequests = []
        archive.projectFlows[index].revisionPending = nil
        archive.projectFlows[index].currentRound = 0
        archive.projectFlows[index].lead = nil
        archive.projectFlows[index].segment += 1
        archive.projectFlows[index].step = .discussion
        persist()
    }

    // MARK: Talking to members at work

    /// @ a member at work: 安排新任務. A round that is being reported on or waits for the owner goes back to work first,
    /// and is reported on again afterwards.
    @discardableResult
    public func addTask(_ id: UUID, member: MemberID, goal: String, decision: MissingRoundCopy.Decision? = nil) -> Bool {
        guard state.storageAvailable, canChangeRound(id), let index = flowIndex(id) else { return false }
        guard drafting != id else { services.report(.planInRevision); return false }
        guard let round = archive.projectFlows[index].activeRound, round.status != .accepted else {
            services.report(.noOpenRound); return false
        }
        let text = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = 4_000
        guard !text.isEmpty, text.count <= limit else {
            services.report(.invalidTask(limit: limit))
            return false
        }
        guard let count = archive.projectFlows[index].plan?.tasks.count else { return false }
        let task = FlowTask(key: "\(round.key)-add\(count)", roundKey: round.key,
                            title: String(text.prefix(40)), member: member, goal: text)
        if round.status != .awaitingAcceptance {
            guard decision == nil else { return false }
            let previous = archive
            archive.projectFlows[index].plan?.tasks.append(task)
            return saveDecision(revertingTo: previous)
        }
        guard reopenRound(id, for: .addTask, decision: decision, update: { archive.projectFlows[index].plan?.tasks.append(task) }) else { return false }
        continueRound(id)
        return true
    }

    /// @ a member at work: 補充到他目前的任務.
    @discardableResult
    public func supplementTask(_ id: UUID, member: MemberID, text: String) -> Bool {
        guard state.storageAvailable, canChangeRound(id) else { return false }
        let limit = 2_000
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= limit else {
            services.report(.invalidSupplement(limit: limit))
            return false
        }
        guard drafting != id else { services.report(.planInRevision); return false }
        // Only this round's: a later one has not started, and the owner can still change its plan.
        let round = flowIndex(id).flatMap { index in archive.projectFlows[index].activeRound.flatMap { archive.projectFlows[index].plan?.tasks(in: $0) } }
        let open = (round ?? []).filter { $0.member == member && $0.status != .done }
        guard let target = open.first(where: { [.running, .fixing, .reviewing].contains($0.status) })
                ?? open.first(where: { $0.status != .pending }) ?? open.first else {
            services.report(.noTargetTask); return false
        }
        let previous = archive
        guard editTask(id, target.id, { $0.addSupplement(text) }) else { return false }
        return saveDecision(revertingTo: previous)
    }

    /// 成員匯報: ask a member about their work (read-only, no task changes).
    public func ask(_ id: UUID, member: MemberID, question: String, answer: @escaping (String) -> Void) {
        guard state.storageAvailable, let flow = flowIndex(id).map({ archive.projectFlows[$0] }), !running else { return }
        job(id, activity: .answering(member: memberName(member)), pausesOnFailure: false) { [self] in
            answer(try await context.call(id, agent: member, prompt: ProjectFlowEngine.askMemberPrompt(question, member: member, flow: flow, names: memberNames,
                                                                                               persona: MemberPersona.workPersona(for: member, in: archive)),
                                  folder: flow.folder, access: .readFiles))
        }
    }

    // MARK: Deleting

    public var canDelete: Bool { !running && removal.isAvailable }

    public func interruptedProjects() throws -> [InterruptedProject] { try removal.interrupted() }

    public func dismissInterruptedProject(_ item: InterruptedProject) throws {
        guard !running else { throw ProjectDismissalError.projectRunning }
        try removal.dismiss(item)
    }

    public func restoreInterruptedProject(_ id: UUID) throws {
        guard !running else { throw CocoaError(.fileWriteNoPermission) }
        try removal.restore(id)
    }

    @discardableResult
    public func delete(_ id: UUID) -> Bool {
        guard !running else { return false }
        return removal.delete(id)
    }

    // MARK: Plumbing

    /// Runs one flow job; errors stop the job and are shown, never retried automatically.
    /// A question to a member is no part of the work, which goes on whatever becomes of it.
    private func job(_ id: UUID, activity: ProjectStage, pausesOnFailure: Bool = true, _ body: @escaping () async throws -> Void) {
        guard !running else { return }
        runningProjectID = id
        running = true
        context.begin(activity)
        Task {
            do { try await body() }
            catch {
                if pausesOnFailure, let index = flowIndex(id) { archive.projectFlows[index].paused = true }
                let detail = error.localizedDescription
                services.report(context.cancelled ? nil : pausesOnFailure ? .paused(detail: detail) : .questionFailed(detail: detail))
            }
            runningProjectID = nil
            running = false
            context.end()
            persist()
            while !running, !pendingRuns.isEmpty { continueRound(pendingRuns.removeFirst()) }
        }
    }
}
