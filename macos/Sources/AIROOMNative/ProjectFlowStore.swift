import Combine
import Foundation
import AIROOMCore

@MainActor
final class ProjectFlowStore: ObservableObject {
    private let archiveStore: ArchiveStore
    private let activity: AgentActivity
    private let status: WorkbenchStatus
    private let runner: any CLIRunning
    private let workspace: URL
    private let notify: @MainActor (String, String) -> Void
    private var sharedChanges: AnyCancellable?
    let quotas: AccountQuotaStore
    let lounge: LoungeStore

    @Published var selectedFlowID: UUID?
    /// What the project room is doing right now, shown inline.
    @Published private(set) var flowActivity: String?
    /// Disputed tasks the lead is ruling on right now (task → lead); the owner's card waits.
    @Published private(set) var leadRulings: [UUID: MemberID] = [:]
    private var flowRunIDs: Set<UUID> = []
    private var cancelFlow = false
    /// What each running task is doing; joined into `flowActivity`.
    private var flowActivities: [UUID: String] = [:]
    /// A round to pick up again once the current flow job ends (a ruling arrived meanwhile).
    private var pendingFlowRun: UUID?

    init(archiveStore: ArchiveStore, activity: AgentActivity, status: WorkbenchStatus,
         runner: any CLIRunning, workspace: URL, quotas: AccountQuotaStore, lounge: LoungeStore,
         notify: @escaping @MainActor (String, String) -> Void) {
        self.archiveStore = archiveStore
        self.activity = activity
        self.status = status
        self.runner = runner
        self.workspace = workspace
        self.quotas = quotas
        self.lounge = lounge
        self.notify = notify
        sharedChanges = Publishers.Merge3(archiveStore.objectWillChange, activity.objectWillChange, quotas.objectWillChange)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private var archive: SavedState {
        get { archiveStore.archive }
        set { archiveStore.archive = newValue }
    }
    private var storageAvailable: Bool { archiveStore.storageAvailable }
    private var persistence: LocalStateStore? { archiveStore.persistence }
    private var statusMessage: String? {
        get { status.message }
        set { status.message = newValue }
    }
    var language: InterfaceLanguage { archive.settings.language }

    private(set) var flowRunning: Bool {
        get { activity.flowRunning }
        set { activity.flowRunning = newValue }
    }
    var roomRunning: Bool { activity.roomRunning }
    var flows: [ProjectFlow] { archive.projectFlows }
    var members: [MemberCard] { archive.members }
    var enabledMemberIDs: [MemberID] { archiveStore.enabledMemberIDs }

    func room(for flow: ProjectFlow) -> TeamRoom? {
        flow.roomID.flatMap { id in archive.rooms.first { $0.id == id } }
    }

    func memberName(_ agent: MemberID) -> String { archive.memberName(agent) }
    func executor(of agent: MemberID) -> Executor { archiveStore.executor(of: agent) }
    private func t(_ key: String) -> String { status.text(key, language: language) }
    private func persist() { archiveStore.persist() }

    private func flowIndex(_ id: UUID) -> Int? { archive.projectFlows.firstIndex { $0.id == id } }
    private func flowWorkspace(_ id: UUID) -> ProjectWorkspace? {
        persistence.flatMap { try? ProjectWorkspace(root: $0.root, flowID: id) }
    }
    private var memberNames: [MemberID: String] { MemberPersona.names(in: archive) }

    func createFlow(title: String, folder: String, members: [MemberID], reviewLevel: ReviewLevel) {
        guard storageAvailable else { return }
        let path = (folder as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            statusMessage = t("請選擇存在的專案資料夾。"); return
        }
        let chosen = enabledMemberIDs.filter(members.contains)
        guard chosen.count >= 2 else { statusMessage = t("專案至少需要兩位已啟用的成員。"); return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var flow = ProjectFlow(title: name.isEmpty ? (path as NSString).lastPathComponent : name,
                               folder: path, members: chosen, reviewLevel: reviewLevel)
        var lounge = LoungeState(style: .meeting)
        lounge.handRaise = false
        let room = TeamRoom(title: "專案：\(flow.title)", participants: chosen, lounge: lounge,
                            projectID: flow.id, readFolder: path)
        flow.roomID = room.id
        archive.rooms.append(room)
        archive.projectFlows.insert(flow, at: 0)
        selectedFlowID = flow.id
        persist()
    }

    /// Step 1: talk it through. Members may read the project files but not change them.
    /// A line in the project's meeting room: the plan, the owner's decisions and the round
    /// reports are recorded there as the original does, so the room reads as one history.
    private func postFlowRecord(_ id: UUID, from agent: MemberID?, _ text: String) {
        guard let index = flowIndex(id), let roomID = archive.projectFlows[index].roomID,
              let room = archive.rooms.firstIndex(where: { $0.id == roomID }) else { return }
        let entry = agent.map { RoomEntry(speaker: .assistant, agent: $0, displayName: memberName($0), body: text) }
            ?? RoomEntry(speaker: .user, displayName: t("你"), body: text)
        archive.rooms[room].entries.append(entry)
        archive.rooms[room].updatedAt = .now
        persist()
    }

    func sayInProject(_ id: UUID, text: String) {
        guard let index = flowIndex(id), let roomID = archive.projectFlows[index].roomID, !roomRunning, !flowRunning else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 8_000 else { return }
        lounge.dispatchRoomMessage(roomID: roomID, question: value, target: nil, displayName: t("你"))
    }

    /// Step 2 → 3: the chosen lead drafts the plan.
    func chooseFlowLead(_ id: UUID, agent: MemberID) {
        guard let index = flowIndex(id), !flowRunning, archive.projectFlows[index].members.contains(agent) else { return }
        archive.projectFlows[index].lead = agent
        archive.projectFlows[index].step = .leader
        persist()
        draftPlan(id)
    }

    func requestPlanChange(_ id: UUID, note: String) {
        guard let index = flowIndex(id), !flowRunning else { return }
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
        flowTask(id, activity: t("\(memberName(lead)) 正在寫方案……")) { [self] in
            let text = try await flowCall(id, agent: lead, prompt: prompt, folder: flow.folder, access: .readFiles)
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
            postFlowRecord(id, from: lead, ProjectFlowEngine.planCard(plan))
            notify(t("方案寫好了"), flow.title)
        }
    }

    /// Step 3 → 4: the user confirms the plan and starts work.
    func confirmPlan(_ id: UUID, reviewLevel: ReviewLevel, note: String = "") {
        guard let index = flowIndex(id), !flowRunning, archive.projectFlows[index].plan != nil,
              archive.projectFlows[index].step == .plan else { return }
        archive.projectFlows[index].reviewLevel = reviewLevel
        startRound(id, note: note)
    }

    /// 按原計劃開始 (with an optional 附言 for this round).
    func startRound(_ id: UUID, note: String) {
        guard let index = flowIndex(id), !flowRunning, var plan = archive.projectFlows[index].plan else { return }
        let roundIndex = archive.projectFlows[index].currentRound
        guard plan.rounds.indices.contains(roundIndex) else { return }
        plan.rounds[roundIndex].startNote = String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4_000))
        plan.rounds[roundIndex].status = .executing
        postFlowRecord(id, from: nil, ProjectFlowEngine.startCard(version: plan.version, level: archive.projectFlows[index].reviewLevel,
                                                                  round: plan.rounds[roundIndex], note: plan.rounds[roundIndex].startNote))
        archive.projectFlows[index].plan = plan
        archive.projectFlows[index].step = .executing
        archive.projectFlows[index].paused = false
        archive.projectFlows[index].quotaWaits = []
        persist()
        runRound(id)
    }

    func pauseFlow(_ id: UUID) {
        guard let index = flowIndex(id) else { return }
        archive.projectFlows[index].paused = true
        flowActivity = t("目前的任務做完後就暫停，不再派新任務。")
        persist()
    }

    /// 繼續 / 接著做: failed tasks go again (a fix or review resumes on its copy); quota waits are cleared.
    func resumeFlow(_ id: UUID) {
        guard let index = flowIndex(id), !flowRunning else { return }
        archive.projectFlows[index].paused = false
        for executor in Set(archive.projectFlows[index].quotaWaits.map { executor(of: $0.agent) }) { quotas.refresh(for: executor) }
        archive.projectFlows[index].quotaWaits = []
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

    func stopFlow() {
        cancelFlow = true
        for runID in flowRunIDs { _ = runner.cancel(id: runID) }
    }

    func setFlowParallel(_ id: UUID, _ value: Int) {
        guard let index = flowIndex(id) else { return }
        archive.projectFlows[index].maxParallel = min(3, max(1, value))
        persist()
    }

    private func setFlowActivity(_ key: UUID, _ text: String?) {
        flowActivities[key] = text
        if !flowActivities.isEmpty { flowActivity = flowActivities.values.sorted().joined(separator: "\n") }
    }

    /// Step 4: ready tasks run side by side (one per member, files not overlapping, up to
    /// the flow's limit), each in its own copy. A failure doesn't stop the others.
    private func runRound(_ id: UUID) {
        guard let index = flowIndex(id), let round = archive.projectFlows[index].activeRound,
              let workspace = flowWorkspace(id) else { return }
        flowTask(id, activity: t("第 \(archive.projectFlows[index].currentRound + 1) 輪執行中……")) { [self] in
            _ = try workspace.roundFolder(round.id, original: archive.projectFlows[index].folder)
            var failures: [String] = []
            await withTaskGroup(of: (UUID, String?).self) { group in
                var active: Set<UUID> = []
                while true {
                    if let current = flowIndex(id), !archive.projectFlows[current].paused, !cancelFlow,
                       let plan = archive.projectFlows[current].plan {
                        let ready = ProjectFlowEngine.readyTasks(in: round, plan: plan, active: active,
                                                                 maxParallel: archive.projectFlows[current].maxParallel,
                                                                 unavailable: unavailableMembers(id))
                        for task in ready {
                            active.insert(task.id)
                            group.addTask { @MainActor [self] in
                                do { try await runTask(id, taskID: task.id, round: round, workspace: workspace); return (task.id, nil) }
                                catch { return (task.id, error.localizedDescription) }
                            }
                        }
                    }
                    guard let (taskID, failure) = await group.next() else { break }
                    active.remove(taskID)
                    setFlowActivity(taskID, nil)
                    if let failure {
                        updateTask(id, taskID) { task in
                            if task.status != .failed { task.failedAt = task.status; task.status = .failed }
                            task.error = failure
                        }
                        failures.append(failure)
                    }
                }
            }
            flowActivities = [:]
            guard let current = flowIndex(id), let plan = archive.projectFlows[current].plan else { return }
            if cancelFlow { archive.projectFlows[current].paused = true; return }
            let tasks = plan.tasks(in: round)
            if tasks.allSatisfy({ $0.status == .done }) {
                try await checkRound(id, round: round, workspace: workspace)
            } else if let failure = failures.first {
                archive.projectFlows[current].paused = true
                statusMessage = "\(t("專案工作暫停")): \(failure)"
            } else if tasks.contains(where: { $0.status != .done && $0.status != .disputed }) {
                // Only tasks of members out of quota are left; a disputed one waits for its ruling.
                archive.projectFlows[current].paused = true
                let names = archive.projectFlows[current].quotaWaits.map { memberName($0.agent) }
                statusMessage = t("專案工作暫停：等 \(Set(names).sorted().joined(separator: "、")) 的額度恢復，再按「接著做」。")
            }
        }
    }

    /// Members who get no new task: out of quota (a wait not yet recovered, or a fresh sample at 100%).
    private func unavailableMembers(_ id: UUID) -> Set<MemberID> {
        guard let index = flowIndex(id) else { return [] }
        let waits = archive.projectFlows[index].quotaWaits
        // Members on the same program share its account, so one member's wait holds them all.
        let waiting = Set(waits.filter { !$0.ready }.map { executor(of: $0.agent) })
        var out = Set(waits.filter { !$0.ready }.map(\.agent))
        out.formUnion(archive.projectFlows[index].members.filter { waiting.contains(executor(of: $0)) })
        for agent in archive.projectFlows[index].members where !out.contains(agent) && QuotaSignal.blocks(quotas.quota(of: agent)) {
            if !waits.contains(where: { $0.agent == agent }) {
                addQuotaWait(id, agent: agent, stage: t("派新任務前"), message: t("最新的官方額度顯示已用完，沒有派新任務給 TA。"))
            }
            out.insert(agent)
        }
        return out
    }

    private func updateTask(_ id: UUID, _ taskID: UUID, _ change: (inout FlowTask) -> Void) {
        guard let index = flowIndex(id), let task = archive.projectFlows[index].plan?.tasks.firstIndex(where: { $0.id == taskID }) else { return }
        change(&archive.projectFlows[index].plan!.tasks[task])
        persist()
    }

    private func task(_ id: UUID, _ taskID: UUID) -> FlowTask? {
        flowIndex(id).flatMap { archive.projectFlows[$0].plan?.tasks.first { $0.id == taskID } }
    }

    /// One task: work → (深入複核) review → fix …, then merge into the round copy.
    /// Starts from where the task stands, so a ruled dispute or a failed fix resumes on its copy.
    private func runTask(_ id: UUID, taskID: UUID, round: FlowRound, workspace: ProjectWorkspace) async throws {
        guard let index = flowIndex(id), let lead = archive.projectFlows[index].lead, let start = task(id, taskID) else { return }
        let members = archive.projectFlows[index].members
        let level = archive.projectFlows[index].reviewLevel
        let folder: URL
        var needsWork = true
        if start.status != .pending, let existing = workspace.existingTaskFolder(taskID) {
            folder = existing
            needsWork = start.status != .reviewing
        } else {
            folder = try workspace.taskFolder(taskID, round: round.id)
            updateTask(id, taskID) { $0.status = .running }
        }
        updateTask(id, taskID) { $0.error = nil; $0.failedAt = nil }
        while true {
            guard let current = task(id, taskID), let flow = flowIndex(id).map({ archive.projectFlows[$0] }) else { return }
            if needsWork && unavailableMembers(id).contains(current.member) {
                // Out of quota: the task waits where it stands; nothing is sent.
                if current.status == .running { updateTask(id, taskID) { $0.status = .pending } }
                return
            }
            if needsWork {
                setFlowActivity(taskID, current.status == .fixing ? t("\(memberName(current.member)) 正在修正「\(current.title)」……")
                                                                : t("\(memberName(current.member)) 正在做「\(current.title)」……"))
                let reply = try await flowCall(id, agent: current.member,
                    prompt: ProjectFlowEngine.taskPrompt(current, flow: flow, round: round, names: memberNames, ownerName: archive.settings.ownerName,
                                                         profile: MemberPersona.workPersona(for: current.member, in: archive)),
                    folder: folder.path, access: .stagedWrite, inPlace: true, stage: t("執行任務「\(current.title)」"))
                let parsed = level == .deep && current.status == .fixing
                    ? ProjectFlowEngine.parseDisputes(reply, open: current.openFindings, ruled: current.rulings)
                    : (summary: reply, disputes: [])
                updateTask(id, taskID) { $0.summary = parsed.summary; $0.changes = workspace.taskChanges(taskID) }
                if !parsed.disputes.isEmpty {
                    // The copy waits as it is. With three or more members the lead (neither author
                    // nor reviewer) rules first; what the lead can't settle goes to the owner.
                    updateTask(id, taskID) { $0.status = .disputed; $0.disputes = parsed.disputes }
                    if await leadRules(id, taskID: taskID, round: round, folder: folder),
                       let ruled = task(id, taskID), ruled.status != .disputed {
                        needsWork = ruled.status == .fixing
                        continue
                    }
                    notify(t("有複核異議等你裁定"), "\(flow.title)：\(current.title)")
                    return
                }
            }
            needsWork = true
            // 深入複核: another member checks each task; up to two returns.
            guard level == .deep, let checked = task(id, taskID) else { break }
            let reviewer = ProjectFlowEngine.reviewer(for: checked, lead: lead, members: members,
                                                      assigned: flow.plan?.tasks ?? [], unavailable: unavailableMembers(id))
            updateTask(id, taskID) { $0.status = .reviewing; $0.reviewer = reviewer }
            if unavailableMembers(id).contains(reviewer) { return }
            setFlowActivity(taskID, t("\(memberName(reviewer)) 正在複核「\(checked.title)」……"))
            let review = ProjectFlowEngine.parseReview(try await flowCall(id, agent: reviewer,
                prompt: ProjectFlowEngine.taskReviewPrompt(checked, reviewer: reviewer, names: memberNames, ownerName: archive.settings.ownerName,
                                                   round: flow.plan?.rounds.first { $0.id == round.id } ?? round,
                                                   persona: MemberPersona.workPersona(for: reviewer, in: archive)),
                folder: folder.path, access: .readFiles, inPlace: true, stage: t("複核「\(checked.title)」")))
            if review.pass || checked.returns >= ProjectFlowEngine.maxReturns {
                updateTask(id, taskID) { $0.findings = review.pass ? "" : review.text; $0.openFindings = review.pass ? [] : review.findings }
                break
            }
            updateTask(id, taskID) { $0.status = .fixing; $0.findings = review.text; $0.openFindings = review.findings; $0.returns += 1 }
        }
        do {
            try workspace.mergeTask(taskID, round: round.id)
        } catch WorkspaceError.conflict(let files) {
            // Another task in this round changed the same file. 繼續 redoes this one on the latest copy.
            let message = t("和同一輪另一項任務改到同一個檔案（\(files.prefix(5).joined(separator: "、"))），沒有合併。按「繼續」會在最新的副本上重做這項任務。")
            updateTask(id, taskID) { $0.status = .failed; $0.failedAt = nil; $0.error = message }
            throw NativeCLIError.processFailed(message)
        }
        updateTask(id, taskID) { $0.status = .done }
    }

    /// The lead rules on the author's disputes when the lead is neither author nor reviewer
    /// (only possible with three or more members). True when every dispute was settled; false
    /// leaves them to the owner, with the lead's notes on any the lead couldn't decide.
    private func leadRules(_ id: UUID, taskID: UUID, round: FlowRound, folder: URL) async -> Bool {
        guard let index = flowIndex(id), let lead = archive.projectFlows[index].lead, let current = task(id, taskID),
              archive.projectFlows[index].members.contains(lead), ProjectFlowEngine.leadCanRule(current, lead: lead) else { return false }
        func handBack(_ note: String) {
            updateTask(id, taskID) { task in
                for d in task.disputes.indices where task.disputes[d].leadNote == nil { task.disputes[d].leadNote = note }
            }
        }
        if unavailableMembers(id).contains(lead) {
            handBack(t("負責人 \(memberName(lead)) 的額度用完了，沒有裁定。")); return false
        }
        leadRulings[taskID] = lead
        defer { leadRulings[taskID] = nil }
        setFlowActivity(taskID, t("負責人 \(memberName(lead)) 正在裁定「\(current.title)」的複核異議……"))
        let reply: String
        do {
            reply = try await flowCall(id, agent: lead,
                prompt: ProjectFlowEngine.adjudicationPrompt(current, lead: lead, names: memberNames, ownerName: archive.settings.ownerName,
                                                            round: archive.projectFlows[index].plan?.rounds.first { $0.id == round.id } ?? round,
                                                            persona: MemberPersona.workPersona(for: lead, in: archive)),
                folder: folder.path, access: .readFiles, inPlace: true, stage: t("裁定「\(current.title)」的複核異議"))
        } catch {
            handBack(t("負責人 \(memberName(lead)) 沒有完成裁定：\(error.localizedDescription)")); return false
        }
        // The owner may have ruled meanwhile; the lead's answer then no longer applies.
        guard let latest = task(id, taskID), latest.status == .disputed, latest.disputes == current.disputes else { return false }
        guard let rulings = ProjectFlowEngine.parseAdjudication(reply, disputes: current.disputes) else {
            handBack(t("負責人 \(memberName(lead)) 的裁定讀不出來，請你裁定。")); return false
        }
        if rulings.contains(where: { $0.verdict == nil }) {
            // Upstream hands the whole set to the owner when any one is unsure; the lead's view stays as a note.
            updateTask(id, taskID) { task in
                for d in task.disputes.indices {
                    guard let r = rulings.first(where: { $0.findingID == task.disputes[d].findingID }) else { continue }
                    let view = r.verdict == .author ? t("傾向支持作者") : r.verdict == .review ? t("傾向維持複核") : t("無法確定")
                    task.disputes[d].leadNote = "\(memberName(lead))（負責人）\(view)：\(r.reason)"
                }
            }
            return false
        }
        var ruled = latest
        ProjectFlowEngine.applyRulings(&ruled, verdicts: Dictionary(uniqueKeysWithValues: rulings.compactMap { r in r.verdict.map { (r.findingID, $0) } }),
                                       judge: lead, notes: Dictionary(uniqueKeysWithValues: rulings.map { ($0.findingID, $0.reason) }))
        guard ruled.status != .disputed else { return false }
        updateTask(id, taskID) { $0 = ruled }
        postFlowRecord(id, from: lead, ProjectFlowEngine.rulingCard(ruled, rulings: Array(ruled.rulings.dropFirst(latest.rulings.count)), names: memberNames))
        return true
    }

    /// The owner rules on an author's disputes (支持作者 / 維持複核), then the task goes on.
    func ruleDisputes(_ id: UUID, taskID: UUID, verdicts: [String: FlowVerdict]) {
        guard let current = task(id, taskID), current.status == .disputed, leadRulings[taskID] == nil else { return }
        var ruled = current
        ProjectFlowEngine.applyRulings(&ruled, verdicts: verdicts)
        guard ruled.status != .disputed else { statusMessage = t("請逐條裁定每一項異議。"); return }
        updateTask(id, taskID) { $0 = ruled }
        postFlowRecord(id, from: nil, ProjectFlowEngine.rulingCard(ruled, rulings: Array(ruled.rulings.dropFirst(current.rulings.count)), names: memberNames))
        continueRound(id)
    }

    /// 換人接手: the member out of quota hands their unfinished tasks in this round to another member.
    func handOverQuotaWork(_ id: UUID, from agent: MemberID, to other: MemberID) {
        guard let index = flowIndex(id), agent != other, archive.projectFlows[index].members.contains(other),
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
        if flowRunning { pendingFlowRun = id } else { runRound(id) }
    }

    private func addQuotaWait(_ id: UUID, agent: MemberID, stage: String, message: String) {
        guard let index = flowIndex(id) else { return }
        let reset = QuotaSignal.resetHint(message) ?? QuotaSignal.resetAt(quotas.quota(of: agent))
        let wait = FlowQuotaWait(agent: agent, stage: stage, resetAt: reset, message: message)
        archive.projectFlows[index].quotaWaits.removeAll { $0.agent == agent }
        archive.projectFlows[index].quotaWaits.append(wait)
        persist()
        notify(t("\(memberName(agent)) 的額度用完了"), t("專案「\(archive.projectFlows[index].title)」：TA 的工作先等著，不會自動重送。"))
        guard reset == nil else { return }
        // Ask the official quota when it resets (no prompt is sent).
        let settings = archive.settings
        let executor = executor(of: agent)
        Task { [weak self] in
            guard let self else { return }
            let latest = await self.quotas.queryForRecovery(executor, settings: settings)
            guard let reset = QuotaSignal.resetAt(latest), let f = self.flowIndex(id),
                  let w = self.archive.projectFlows[f].quotaWaits.firstIndex(where: { $0.id == wait.id }) else { return }
            self.archive.projectFlows[f].quotaWaits[w].resetAt = reset
            self.persist()
        }
    }

    /// Tells the owner when a member's quota should be back; the work still waits for 接著做.
    func flowQuotaTick(now: Date = .now) {
        var changed = false
        for f in archive.projectFlows.indices {
            for w in archive.projectFlows[f].quotaWaits.indices where !archive.projectFlows[f].quotaWaits[w].ready {
                let wait = archive.projectFlows[f].quotaWaits[w]
                guard QuotaSignal.recovered(wait, quota: quotas.quota(of: wait.agent), now: now) else { continue }
                archive.projectFlows[f].quotaWaits[w].ready = true
                changed = true
                notify(t("\(memberName(wait.agent)) 的額度應該恢復了"),
                              t("專案「\(archive.projectFlows[f].title)」：按「接著做」繼續，不會自動重送。"))
            }
        }
        if changed { persist() }
    }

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
        flowActivity = t("\(memberName(lead)) 正在整理本輪報告……")
        let report = try await flowCall(id, agent: lead,
            prompt: ProjectFlowEngine.roundCheckPrompt(plan.rounds[r], flow: flow, tasks: plan.tasks(in: round),
                                                       checker: lead, names: memberNames, verify: verify, persona: MemberPersona.workPersona(for: lead, in: archive)),
            folder: workspace.rounds.workingDirectory(round.id).path, access: .readFiles, inPlace: false)
        guard let current = flowIndex(id) else { return }
        archive.projectFlows[current].plan?.rounds[r].report = report
        archive.projectFlows[current].plan?.rounds[r].status = .awaitingAcceptance
        if let reported = archive.projectFlows[current].plan?.rounds[r] {
            postFlowRecord(id, from: lead, ProjectFlowEngine.roundReportCard(reported))
        }
        archive.projectFlows[current].step = .acceptance
        notify(t("專案等你驗收"), "\(flow.title)：\(round.title)")
    }

    func flowRoundChanges(_ id: UUID) -> [FileChange] {
        guard let flow = flowIndex(id).map({ archive.projectFlows[$0] }), let round = flow.activeRound else { return [] }
        return flowWorkspace(id)?.roundChanges(round.id) ?? []
    }

    func flowPreview(_ id: UUID, path: String) -> (before: String, after: String)? {
        guard let flow = flowIndex(id).map({ archive.projectFlows[$0] }), let round = flow.activeRound else { return nil }
        return try? flowWorkspace(id)?.preview(round: round.id, path: path)
    }

    /// Step 5: 通過 writes the round into the project folder (conflict-checked).
    func acceptRound(_ id: UUID) {
        guard !flowRunning, let index = flowIndex(id), let round = archive.projectFlows[index].activeRound,
              round.status == .awaitingAcceptance, let workspace = flowWorkspace(id) else { return }
        do {
            try workspace.acceptRound(round.id, original: archive.projectFlows[index].folder)
        } catch {
            statusMessage = "\(t("拒絕寫入，請檢查差異及衝突")): \(error.localizedDescription)"; return
        }
        let r = archive.projectFlows[index].currentRound
        archive.projectFlows[index].plan?.rounds[r].status = .accepted
        postFlowRecord(id, from: nil, ProjectFlowEngine.acceptanceCard(round, accepted: true))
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
    func returnRound(_ id: UUID, opinion: String) {
        guard !flowRunning, let index = flowIndex(id), var plan = archive.projectFlows[index].plan,
              let round = archive.projectFlows[index].activeRound, round.status == .awaitingAcceptance else { return }
        let text = opinion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { statusMessage = t("請寫下要修改什麼。"); return }
        let r = archive.projectFlows[index].currentRound
        plan.rounds[r].userOpinion = String(text.prefix(4_000))
        plan.rounds[r].status = .executing
        postFlowRecord(id, from: nil, ProjectFlowEngine.acceptanceCard(round, accepted: false, opinion: text))
        let owners = Array(Set(plan.tasks(in: round).map(\.member))).sorted { $0.rawValue < $1.rawValue }
        for (n, member) in owners.enumerated() {
            // A fix covers the files this member's tasks listed, so fixes by different members can run at once.
            let mine = plan.tasks(in: round).filter { $0.member == member }
            let files = mine.contains { $0.files.isEmpty } ? [] : mine.flatMap(\.files)
            plan.tasks.append(FlowTask(key: "\(round.key)-fix\(plan.tasks.count + n)", roundKey: round.key,
                                       title: t("依驗收意見修正"), member: member, goal: text,
                                       criteria: [t("驗收意見中提到的問題都已處理")], files: files))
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
        flowTask(id, activity: t("\(memberName(lead)) 正在寫整段工作總結……")) { [self] in
            let summary = try await flowCall(id, agent: lead, prompt: ProjectFlowEngine.completionPrompt(flow, names: memberNames, writer: lead,
                                                                                                       persona: MemberPersona.workPersona(for: lead, in: archive)),
                                             folder: flow.folder, access: .readOnly, inPlace: false)
            guard let current = flowIndex(id) else { return }
            archive.projectFlows[current].completionReport = summary
            archive.projectFlows[current].step = .completed
            postFlowRecord(id, from: lead, ProjectFlowEngine.completionCard(summary))
            notify(t("專案完成"), flow.title)
        }
    }

    /// 開始新的一段工作: keeps the room and carries this segment's summary forward.
    func startNewSegment(_ id: UUID) {
        guard let index = flowIndex(id), !flowRunning, archive.projectFlows[index].step == .completed else { return }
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

    /// @ a member at work: 只是問問 / 安排新任務 / 補充到他目前的任務.
    func addFlowTask(_ id: UUID, member: MemberID, goal: String) {
        guard let index = flowIndex(id), var plan = archive.projectFlows[index].plan,
              let round = archive.projectFlows[index].activeRound, round.status != .accepted else { return }
        let text = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        plan.tasks.append(FlowTask(key: "\(round.key)-add\(plan.tasks.count)", roundKey: round.key,
                                   title: String(text.prefix(40)), member: member, goal: text))
        archive.projectFlows[index].plan = plan
        persist()
    }

    func supplementFlowTask(_ id: UUID, member: MemberID, text: String) {
        guard let index = flowIndex(id), let plan = archive.projectFlows[index].plan,
              let target = plan.tasks.first(where: { $0.member == member && [.running, .fixing, .reviewing].contains($0.status) })
                ?? plan.tasks.first(where: { $0.member == member && $0.status == .pending }) else {
            statusMessage = t("這位成員目前沒有進行中或待開始的任務。"); return
        }
        updateTask(id, target.id) { $0.supplements.append(String(text.prefix(2_000))) }
    }

    /// 成員匯報: ask a member about their work (read-only, no task changes).
    func askFlowMember(_ id: UUID, member: MemberID, question: String, answer: @escaping (String) -> Void) {
        guard let flow = flowIndex(id).map({ archive.projectFlows[$0] }), !flowRunning else { return }
        flowTask(id, activity: t("\(memberName(member)) 正在回答……")) { [self] in
            answer(try await flowCall(id, agent: member, prompt: ProjectFlowEngine.askMemberPrompt(question, member: member, flow: flow, names: memberNames,
                                                                                     persona: MemberPersona.workPersona(for: member, in: archive)),
                                      folder: flow.folder, access: .readFiles, inPlace: false))
        }
    }

    func deleteFlow(_ id: UUID) {
        guard !flowRunning, let index = flowIndex(id) else { return }
        if let roomID = archive.projectFlows[index].roomID { archive.rooms.removeAll { $0.id == roomID } }
        if let root = persistence?.root {
            try? FileManager.default.removeItem(at: root.appendingPathComponent("flows/\(id.uuidString)"))
        }
        archive.projectFlows.remove(at: index)
        if selectedFlowID == id { selectedFlowID = archive.projectFlows.first?.id }
        persist()
    }

    // MARK: plumbing

    /// Runs one flow job; errors stop the job and are shown, never retried automatically.
    private func flowTask(_ id: UUID, activity: String, _ body: @escaping () async throws -> Void) {
        guard !flowRunning else { return }
        flowRunning = true
        cancelFlow = false
        flowActivity = activity
        Task {
            do { try await body() }
            catch {
                if let index = flowIndex(id) { archive.projectFlows[index].paused = true }
                statusMessage = cancelFlow ? nil : "\(t("專案工作暫停")): \(error.localizedDescription)"
            }
            flowRunning = false
            flowRunIDs = []
            flowActivities = [:]
            flowActivity = nil
            persist()
            if let next = pendingFlowRun {
                pendingFlowRun = nil
                continueRound(next)
            }
        }
    }

    private func flowCall(_ id: UUID, agent: MemberID, prompt: String, folder: String,
                          access: ExecutionAccess, inPlace: Bool = false, stage: String = "") async throws -> String {
        if cancelFlow { throw NativeCLIError.processFailed(t("已停止")) }
        let runID = UUID()
        runner.reserve(runID)
        flowRunIDs.insert(runID)
        defer { flowRunIDs.remove(runID) }
        if let index = flowIndex(id) { archive.projectFlows[index].calls += 1 }
        var settings = archive.settings
        settings.workspacePath = folder
        // .stagedWrite edits `folder` in place (always an AIROOM-owned copy);
        // read modes work on a filtered temporary copy of it.
        do {
            let original = flowIndex(id).map { archive.projectFlows[$0].folder } ?? ""
            let prompt = original.isEmpty ? prompt : await WorkspaceStaging.promptWithWithheldFiles(prompt, folder: original)
            return try await runner.run(id: runID, agent: agent, prompt: String(prompt.prefix(30_000)), settings: settings,
                                        fallbackWorkspace: workspace, access: access, onUpdate: { _ in })
        } catch {
            // Out of quota: the member waits for a reset; nothing is re-sent by itself.
            if QuotaSignal.isQuotaFailure(error.localizedDescription) {
                addQuotaWait(id, agent: agent, stage: stage.isEmpty ? flowActivity ?? t("專案工作") : stage, message: error.localizedDescription)
            }
            throw error
        }
    }
}
