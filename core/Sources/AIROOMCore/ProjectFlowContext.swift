import AIROOMFiles
import Foundation

/// The saved projects as every part of a project flow reads and changes them.
@MainActor
protocol ProjectFlowRecords: SavedStateBacked {}

extension ProjectFlowRecords {
    var memberNames: [MemberID: String] { MemberPersona.names(in: archive) }
    func flowIndex(_ id: UUID) -> Int? { archive.projectFlows.firstIndex { $0.id == id } }
    func flowWorkspace(_ id: UUID) -> ProjectWorkspace? {
        // Opening a workspace for execution may create its directories.
        guard state.storageAvailable, let store = state.persistence else { return nil }
        return try? ProjectWorkspace(root: store.root, flowID: id)
    }

    /// Inspection must leave a missing location vacant for a copy that can
    /// still be restored from AI Room Trash. Do not reserve a short name.
    func reviewWorkspace(_ id: UUID) throws -> ProjectWorkspace? {
        guard state.storageAvailable, let store = state.persistence else { return nil }
        let project = try WorkspacePaths.project(store.root, id)
        func stage(tasks: Bool) -> WorkspaceStaging {
            WorkspaceStaging(reading: WorkspacePaths.stages(in: project, tasks: tasks),
                             copies: WorkspaceCopies(), shortNames: true)
        }
        return ProjectWorkspace(rounds: stage(tasks: false), tasks: stage(tasks: true))
    }

    #if os(Windows)
    /// Opening an acceptance card after a state restore must leave the original
    /// project location vacant for the copy still in AI Room Trash. Reading
    /// does not create the project, reserve a name or initialize either stage.
    private func existingRound(_ id: UUID, round: UUID) throws -> WorkspaceStaging? {
        guard state.storageAvailable, let store = state.persistence else { throw WorkspaceError.invalidPhase }
        let project = try WorkspacePaths.project(store.root, id)
        let storage = WorkspacePaths.stages(in: project, tasks: false)
        let location = try WorkspacePaths.resolve(storage, round)
        guard try TransactionFiles().entry(at: location) != nil else { return nil }
        return WorkspaceStaging(reading: storage, copies: WorkspaceCopies(), shortNames: true)
    }
    #endif

    func reportedChanges(_ id: UUID, round: FlowRound) -> [FileChange] {
        #if os(Windows)
        do { return try existingRound(id, round: round.id)?.changes(id: round.id) ?? round.changes }
        catch { return [] }
        #else
        guard let workspace = flowWorkspace(id) else { return [] }
        return workspace.hasRound(round.id) ? workspace.roundChanges(round.id) : round.changes
        #endif
    }

    func reportedPreview(_ id: UUID, round: UUID, path: String) -> (before: String, after: String)? {
        #if os(Windows)
        return try? existingRound(id, round: round)?.preview(id: round, file: path)
        #else
        return try? flowWorkspace(id)?.preview(round: round, path: path)
        #endif
    }

    func task(_ id: UUID, _ taskID: UUID) -> FlowTask? {
        flowIndex(id).flatMap { archive.projectFlows[$0].plan?.tasks.first { $0.id == taskID } }
    }

    func updateTask(_ id: UUID, _ taskID: UUID, _ change: (inout FlowTask) -> Void) {
        if editTask(id, taskID, change) { persist() }
    }

    /// An owner's decision saves its task and meeting record together.
    func editTask(_ id: UUID, _ taskID: UUID, _ change: (inout FlowTask) -> Void) -> Bool {
        guard let index = flowIndex(id), let task = archive.projectFlows[index].plan?.tasks.firstIndex(where: { $0.id == taskID }) else { return false }
        change(&archive.projectFlows[index].plan!.tasks[task])
        return true
    }

    /// A line in the project's meeting room: the plan, the owner's decisions and the round
    /// reports are recorded there as the original does, so the room reads as one history.
    /// It does not save: a step changes the project and its record together, then saves once. Saving here would
    /// keep a project that is half-way through the step, and that is what opens if the app stops right then.
    func addRecord(_ id: UUID, from agent: MemberID?, _ text: String) {
        guard let index = flowIndex(id), let roomID = archive.projectFlows[index].roomID,
              let room = archive.rooms.firstIndex(where: { $0.id == roomID }) else { return }
        let entry = agent.map { RoomEntry(speaker: .assistant, agent: $0, displayName: memberName($0), body: text) }
            ?? RoomEntry(speaker: .user, displayName: archiveText(.owner), body: text)
        archive.rooms[room].entries.append(entry)
        archive.rooms[room].updatedAt = .now
    }
}

/// The CLI calls a flow job makes, so they can be cancelled together, and the progress
/// line shown meanwhile (which also names the stage a quota failure stopped at).
@MainActor
final class ProjectFlowContext: ProjectFlowRecords {
    let state: any SavedStateHolding
    let services: ProjectFlowServices
    private var runIDs: Set<UUID> = []
    /// Set by `cancel()`; the job stops at its next call.
    private(set) var cancelled = false
    private var activities: [UUID: ProjectTaskActivity] = [:]
    /// Per-task calls pass an explicit quota stage. Job-wide calls use the
    /// latest stage, including a pause requested while the call was pending.
    private var jobStage: ProjectStage?

    init(state: any SavedStateHolding, services: ProjectFlowServices) {
        self.state = state
        self.services = services
    }

    func show(_ stage: ProjectStage?) {
        jobStage = stage
        services.progress(stage.map(ProjectProgress.stage))
    }

    func setActivity(_ key: UUID, _ activity: ProjectTaskActivity?) {
        activities[key] = activity
        if !activities.isEmpty { services.progress(.tasks(activities)) }
    }

    func clearActivities() { activities = [:] }

    /// A report handoff must not recreate the copy and dispatch finished tasks again.
    func reportWorkspace(_ id: UUID, round: FlowRound) -> ProjectWorkspace? {
        guard let workspace = flowWorkspace(id), workspace.hasWholeRound(round.id) else {
            services.report(.applyFailed(WorkspaceError.missing(round.title)))
            return nil
        }
        return workspace
    }

    /// Finishing more tasks does not clear the lead's quota wait. Save a
    /// resumable state before notifying the owner, and allow explicit delegates.
    func pauseForLeadQuota(_ id: UUID, delegate: MemberID?) -> Bool {
        guard delegate == nil, let index = flowIndex(id), let lead = archive.projectFlows[index].lead,
              archive.projectFlows[index].quotaWaits.contains(where: { $0.agent == lead && !$0.ready }) else { return false }
        archive.projectFlows[index].paused = true
        persist()
        services.report(.waitingForQuota(members: [memberName(lead)]))
        return true
    }

    /// A flow job starts: an earlier stop no longer applies.
    func begin(_ activity: ProjectStage) {
        cancelled = false
        show(activity)
    }

    /// The job ended: its calls are gone and the progress line clears.
    func end() {
        runIDs = []
        activities = [:]
        show(nil)
    }

    func cancel() {
        cancelled = true
        for runID in runIDs { _ = services.runner.cancel(id: runID) }
    }

    /// `.stagedWrite` edits `folder` in place (always an AIROOM-owned copy);
    /// read modes work on a filtered temporary copy of it.
    func call(_ id: UUID, agent: MemberID, prompt: String, folder: String,
              access: ExecutionAccess, stage: String = "", requireComplete: Bool = false) async throws -> String {
        try await call(id, agent: agent, folder: folder, access: access, stage: stage) { space in
            guard !requireComplete || prompt.count <= space else {
                throw NativeCLIError.processFailed(FailureNote.projectPromptTooLong.text())
            }
            return String(prompt.prefix(space))
        }
    }

    /// Budget the note before building a task request. Appending it afterwards could silently
    /// cut off the last requirement, even when the original request was within the CLI limit.
    func call(_ id: UUID, agent: MemberID, folder: String, access: ExecutionAccess, stage: String,
              build: (Int) throws -> String) async throws -> String {
        if cancelled { throw NativeCLIError.processFailed(FailureNote.stopped.text()) }
        // A saved project may predate the change of program. Refuse before reserving
        // work or counting a call, and never treat a program name as a quota failure.
        if let card = archive.members.first(where: { $0.agent == agent }), card.executor == .unavailable {
            throw UnavailableProgramError(name: card.executorName, language: archive.settings.language)
        }
        let original = flowIndex(id).map { archive.projectFlows[$0].folder } ?? ""
        let note = await WorkspaceStaging.withheldNote(folder: original)
        if cancelled { throw NativeCLIError.processFailed(FailureNote.stopped.text()) }
        let suffix = note.isEmpty ? "" : "\n\n" + note
        let prompt = try build(max(0, CLIRunOptions.promptLimit - suffix.count)) + suffix
        guard prompt.count <= CLIRunOptions.promptLimit else {
            throw NativeCLIError.processFailed(FailureNote.projectPromptTooLong.text())
        }
        let runID = UUID()
        services.runner.reserve(runID)
        runIDs.insert(runID)
        defer { runIDs.remove(runID) }
        if let index = flowIndex(id) { archive.projectFlows[index].calls += 1 }
        var settings = archive.settings
        settings.workspacePath = folder
        do {
            return try await services.runner.runDetailed(id: runID, agent: agent, prompt: prompt, settings: settings,
                                                         fallbackWorkspace: services.workspace, access: access,
                                                         options: CLIRunOptions(), onUpdate: { _ in }).text
        } catch {
            // Out of quota: the member waits for a reset; nothing is re-sent by itself.
            if QuotaSignal.isQuotaFailure(error.localizedDescription) {
                services.quotaWaits.recordWait(id, agent: agent, stage: stage.isEmpty ? jobStage?.quotaLabel ?? "專案工作" : stage,
                                               message: error.localizedDescription)
            }
            throw error
        }
    }
}
