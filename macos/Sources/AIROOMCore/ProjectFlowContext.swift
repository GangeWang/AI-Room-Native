import Foundation

/// The saved projects as every part of a project flow reads and changes them.
@MainActor
protocol ProjectFlowRecords: AnyObject {
    var state: any SavedStateHolding { get }
}

extension ProjectFlowRecords {
    var archive: SavedState {
        get { state.archive }
        set { state.archive = newValue }
    }
    var memberNames: [MemberID: String] { MemberPersona.names(in: archive) }
    func memberName(_ agent: MemberID) -> String { archive.memberName(agent) }
    func t(_ key: String) -> String { LocalizedUI.text(key, language: archive.settings.language) }
    func persist() { state.persist() }
    func flowIndex(_ id: UUID) -> Int? { archive.projectFlows.firstIndex { $0.id == id } }
    func flowWorkspace(_ id: UUID) -> ProjectWorkspace? {
        state.persistence.flatMap { try? ProjectWorkspace(root: $0.root, flowID: id) }
    }

    func task(_ id: UUID, _ taskID: UUID) -> FlowTask? {
        flowIndex(id).flatMap { archive.projectFlows[$0].plan?.tasks.first { $0.id == taskID } }
    }

    func updateTask(_ id: UUID, _ taskID: UUID, _ change: (inout FlowTask) -> Void) {
        guard let index = flowIndex(id), let task = archive.projectFlows[index].plan?.tasks.firstIndex(where: { $0.id == taskID }) else { return }
        change(&archive.projectFlows[index].plan!.tasks[task])
        persist()
    }

    /// A line in the project's meeting room: the plan, the owner's decisions and the round
    /// reports are recorded there as the original does, so the room reads as one history.
    func postRecord(_ id: UUID, from agent: MemberID?, _ text: String) {
        guard let index = flowIndex(id), let roomID = archive.projectFlows[index].roomID,
              let room = archive.rooms.firstIndex(where: { $0.id == roomID }) else { return }
        let entry = agent.map { RoomEntry(speaker: .assistant, agent: $0, displayName: memberName($0), body: text) }
            ?? RoomEntry(speaker: .user, displayName: t("你"), body: text)
        archive.rooms[room].entries.append(entry)
        archive.rooms[room].updatedAt = .now
        persist()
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
    /// What each running task is doing; joined into the progress line.
    private var activities: [UUID: String] = [:]
    /// The progress line shown now.
    private var progressLine: String?

    init(state: any SavedStateHolding, services: ProjectFlowServices) {
        self.state = state
        self.services = services
    }

    func show(_ text: String?) {
        progressLine = text
        services.progress(text)
    }

    func setActivity(_ key: UUID, _ text: String?) {
        activities[key] = text
        if !activities.isEmpty { show(activities.values.sorted().joined(separator: "\n")) }
    }

    func clearActivities() { activities = [:] }

    /// A flow job starts: an earlier stop no longer applies.
    func begin(_ activity: String) {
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
              access: ExecutionAccess, stage: String = "") async throws -> String {
        if cancelled { throw NativeCLIError.processFailed(t("已停止")) }
        let runID = UUID()
        services.runner.reserve(runID)
        runIDs.insert(runID)
        defer { runIDs.remove(runID) }
        if let index = flowIndex(id) { archive.projectFlows[index].calls += 1 }
        var settings = archive.settings
        settings.workspacePath = folder
        do {
            let original = flowIndex(id).map { archive.projectFlows[$0].folder } ?? ""
            let prompt = original.isEmpty ? prompt : await WorkspaceStaging.promptWithWithheldFiles(prompt, folder: original)
            return try await services.runner.runDetailed(id: runID, agent: agent, prompt: String(prompt.prefix(30_000)), settings: settings,
                                                         fallbackWorkspace: services.workspace, access: access,
                                                         options: CLIRunOptions(), onUpdate: { _ in }).text
        } catch {
            // Out of quota: the member waits for a reset; nothing is re-sent by itself.
            if QuotaSignal.isQuotaFailure(error.localizedDescription) {
                services.quotaWaits.recordWait(id, agent: agent, stage: stage.isEmpty ? progressLine ?? t("專案工作") : stage,
                                               message: error.localizedDescription)
            }
            throw error
        }
    }
}
