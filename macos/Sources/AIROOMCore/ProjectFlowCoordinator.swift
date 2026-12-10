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
    public var isRunning: @MainActor () -> Bool
    public var setRunning: @MainActor (Bool) -> Void
    /// A lounge or meeting room is answering now.
    public var roomRunning: @MainActor () -> Bool
    /// Posts the owner's message to the project's meeting room and lets the members answer.
    public var post: @MainActor (_ roomID: UUID, _ text: String, _ displayName: String) -> Void
    /// A line for the status bar; nil clears it.
    public var report: @MainActor (String?) -> Void
    /// What the project room is doing right now; nil when it is idle.
    public var progress: @MainActor (String?) -> Void
    /// Something the owner should see now: a title and a line.
    public var notify: @MainActor (String, String) -> Void

    public init(runner: any CLITaskRunning, workspace: URL, quotaWaits: any FlowQuotaWaiting,
                isRunning: @escaping @MainActor () -> Bool, setRunning: @escaping @MainActor (Bool) -> Void,
                roomRunning: @escaping @MainActor () -> Bool,
                post: @escaping @MainActor (UUID, String, String) -> Void = { _, _, _ in },
                report: @escaping @MainActor (String?) -> Void = { _ in },
                progress: @escaping @MainActor (String?) -> Void = { _ in },
                notify: @escaping @MainActor (String, String) -> Void = { _, _ in }) {
        self.runner = runner
        self.workspace = workspace
        self.quotaWaits = quotaWaits
        self.isRunning = isRunning
        self.setRunning = setRunning
        self.roomRunning = roomRunning
        self.post = post
        self.report = report
        self.progress = progress
        self.notify = notify
    }
}

/// Runs project flows: discussion, the lead's plan, rounds of tasks in their own copies
/// (with review, disputes and rulings), the owner's acceptance and the closing summary.
@MainActor
public final class ProjectFlowCoordinator {
    private let state: any SavedStateHolding
    private let services: ProjectFlowServices
    private var runIDs: Set<UUID> = []
    private var cancelled = false
    /// What each running task is doing; joined into the progress line.
    private var activities: [UUID: String] = [:]
    /// A round to pick up again once the current flow job ends (a ruling arrived meanwhile).
    private var pendingRun: UUID?

    /// Disputed tasks the lead is ruling on right now (task → lead); the owner's card waits.
    public private(set) var leadRulings: [UUID: MemberID] = [:] { didSet { onLeadRulingsChange?(leadRulings) } }
    public var onLeadRulingsChange: (([UUID: MemberID]) -> Void)?

    public init(state: any SavedStateHolding, services: ProjectFlowServices) {
        self.state = state
        self.services = services
    }

    private var archive: SavedState {
        get { state.archive }
        set { state.archive = newValue }
    }
    private var running: Bool {
        get { services.isRunning() }
        set { services.setRunning(newValue) }
    }
    private var quotaWaits: any FlowQuotaWaiting { services.quotaWaits }
    private var memberNames: [MemberID: String] { MemberPersona.names(in: archive) }
    private func memberName(_ agent: MemberID) -> String { archive.memberName(agent) }
    private func t(_ key: String) -> String { LocalizedUI.text(key, language: archive.settings.language) }
    private func persist() { state.persist() }
    private func flowIndex(_ id: UUID) -> Int? { archive.projectFlows.firstIndex { $0.id == id } }
    private func flowWorkspace(_ id: UUID) -> ProjectWorkspace? {
        state.persistence.flatMap { try? ProjectWorkspace(root: $0.root, flowID: id) }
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
            services.report(t("請選擇存在的專案資料夾。"))
            return nil
        }
        let chosen = archive.members.filter(\.enabled).map(\.agent).filter(members.contains)
        guard chosen.count >= 2 else {
            services.report(t("專案至少需要兩位已啟用的成員。"))
            return nil
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var flow = ProjectFlow(title: name.isEmpty ? (path as NSString).lastPathComponent : name,
                               folder: path, members: chosen, reviewLevel: reviewLevel)
        var lounge = LoungeState(style: .meeting)
        lounge.handRaise = false
        let room = TeamRoom(title: "專案：\(flow.title)", participants: chosen, lounge: lounge,
                            projectID: flow.id, readFolder: path)
        flow.roomID = room.id
        return ProjectFlowDraft(flow: flow, room: room)
    }

    /// Step 1: talk it through. Members may read the project files but not change them.
    /// A line in the project's meeting room: the plan, the owner's decisions and the round
    /// reports are recorded there as the original does, so the room reads as one history.
    private func postRecord(_ id: UUID, from agent: MemberID?, _ text: String) {
        guard let index = flowIndex(id), let roomID = archive.projectFlows[index].roomID,
              let room = archive.rooms.firstIndex(where: { $0.id == roomID }) else { return }
        let entry = agent.map { RoomEntry(speaker: .assistant, agent: $0, displayName: memberName($0), body: text) }
            ?? RoomEntry(speaker: .user, displayName: t("你"), body: text)
        archive.rooms[room].entries.append(entry)
        archive.rooms[room].updatedAt = .now
        persist()
    }

    public func say(_ id: UUID, text: String) {
        guard let index = flowIndex(id), let roomID = archive.projectFlows[index].roomID,
              !services.roomRunning(), !running else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 8_000 else { return }
        services.post(roomID, value, t("你"))
    }

    // MARK: Plan

    /// Step 2 → 3: the chosen lead drafts the plan.
    public func chooseLead(_ id: UUID, agent: MemberID) {
        guard let index = flowIndex(id), !running, archive.projectFlows[index].members.contains(agent) else { return }
        archive.projectFlows[index].lead = agent
        archive.projectFlows[index].step = .leader
        persist()
        draftPlan(id)
    }

    public func requestPlanChange(_ id: UUID, note: String) {
        guard let index = flowIndex(id), !running else { return }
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
        job(id, activity: t("\(memberName(lead)) 正在寫方案……")) { [self] in
            let text = try await call(id, agent: lead, prompt: prompt, folder: flow.folder, access: .readFiles)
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
            services.notify(t("方案寫好了"), flow.title)
        }
    }

    /// Step 3 → 4: the user confirms the plan and starts work.
    public func confirmPlan(_ id: UUID, reviewLevel: ReviewLevel, note: String = "") {
        guard let index = flowIndex(id), !running, archive.projectFlows[index].plan != nil,
              archive.projectFlows[index].step == .plan else { return }
        archive.projectFlows[index].reviewLevel = reviewLevel
        startRound(id, note: note)
    }

    /// 按原計劃開始 (with an optional 附言 for this round).
    public func startRound(_ id: UUID, note: String) {
        guard let index = flowIndex(id), !running, var plan = archive.projectFlows[index].plan else { return }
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
        guard let index = flowIndex(id) else { return }
        archive.projectFlows[index].paused = true
        show(t("目前的任務做完後就暫停，不再派新任務。"))
        persist()
    }

    /// 繼續 / 接著做: failed tasks go again (a fix or review resumes on its copy); quota waits are cleared.
    public func resume(_ id: UUID) {
        guard let index = flowIndex(id), !running else { return }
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

    public func stop() {
        cancelled = true
        for runID in runIDs { _ = services.runner.cancel(id: runID) }
    }

    public func setParallel(_ id: UUID, _ value: Int) {
        guard let index = flowIndex(id) else { return }
        archive.projectFlows[index].maxParallel = min(3, max(1, value))
        persist()
    }

    /// The progress line shown now; it also names the stage a quota failure stopped at.
    private var progressLine: String?
    private func show(_ text: String?) {
        progressLine = text
        services.progress(text)
    }

    private func setActivity(_ key: UUID, _ text: String?) {
        activities[key] = text
        if !activities.isEmpty { show(activities.values.sorted().joined(separator: "\n")) }
    }

    /// Step 4: ready tasks run side by side (one per member, files not overlapping, up to
    /// the flow's limit), each in its own copy. A failure doesn't stop the others.
    private func runRound(_ id: UUID) {
        guard let index = flowIndex(id), let round = archive.projectFlows[index].activeRound,
              let workspace = flowWorkspace(id) else { return }
        job(id, activity: t("第 \(archive.projectFlows[index].currentRound + 1) 輪執行中……")) { [self] in
            _ = try workspace.roundFolder(round.id, original: archive.projectFlows[index].folder)
            var failures: [String] = []
            await withTaskGroup(of: (UUID, String?).self) { group in
                var active: Set<UUID> = []
                while true {
                    if let current = flowIndex(id), !archive.projectFlows[current].paused, !cancelled,
                       let plan = archive.projectFlows[current].plan {
                        let ready = ProjectFlowEngine.readyTasks(in: round, plan: plan, active: active,
                                                                 maxParallel: archive.projectFlows[current].maxParallel,
                                                                 unavailable: quotaWaits.unavailableMembers(id))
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
                    setActivity(taskID, nil)
                    if let failure {
                        updateTask(id, taskID) { task in
                            if task.status != .failed { task.failedAt = task.status; task.status = .failed }
                            task.error = failure
                        }
                        failures.append(failure)
                    }
                }
            }
            activities = [:]
            guard let current = flowIndex(id), let plan = archive.projectFlows[current].plan else { return }
            if cancelled { archive.projectFlows[current].paused = true; return }
            let tasks = plan.tasks(in: round)
            if tasks.allSatisfy({ $0.status == .done }) {
                try await checkRound(id, round: round, workspace: workspace)
            } else if let failure = failures.first {
                archive.projectFlows[current].paused = true
                services.report("\(t("專案工作暫停")): \(failure)")
            } else if tasks.contains(where: { $0.status != .done && $0.status != .disputed }) {
                // Only tasks of members out of quota are left; a disputed one waits for its ruling.
                archive.projectFlows[current].paused = true
                let names = archive.projectFlows[current].quotaWaits.map { memberName($0.agent) }
                services.report(t("專案工作暫停：等 \(Set(names).sorted().joined(separator: "、")) 的額度恢復，再按「接著做」。"))
            }
        }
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
            if needsWork && quotaWaits.unavailableMembers(id).contains(current.member) {
                // Out of quota: the task waits where it stands; nothing is sent.
                if current.status == .running { updateTask(id, taskID) { $0.status = .pending } }
                return
            }
            if needsWork {
                setActivity(taskID, current.status == .fixing ? t("\(memberName(current.member)) 正在修正「\(current.title)」……")
                                                              : t("\(memberName(current.member)) 正在做「\(current.title)」……"))
                let reply = try await call(id, agent: current.member,
                    prompt: ProjectFlowEngine.taskPrompt(current, flow: flow, round: round, names: memberNames, ownerName: archive.settings.ownerName,
                                                         profile: MemberPersona.workPersona(for: current.member, in: archive)),
                    folder: folder.path, access: .stagedWrite, stage: t("執行任務「\(current.title)」"))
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
                    services.notify(t("有複核異議等你裁定"), "\(flow.title)：\(current.title)")
                    return
                }
            }
            needsWork = true
            // 深入複核: another member checks each task; up to two returns.
            guard level == .deep, let checked = task(id, taskID) else { break }
            let reviewer = ProjectFlowEngine.reviewer(for: checked, lead: lead, members: members,
                                                      assigned: flow.plan?.tasks ?? [], unavailable: quotaWaits.unavailableMembers(id))
            updateTask(id, taskID) { $0.status = .reviewing; $0.reviewer = reviewer }
            if quotaWaits.unavailableMembers(id).contains(reviewer) { return }
            setActivity(taskID, t("\(memberName(reviewer)) 正在複核「\(checked.title)」……"))
            let review = ProjectFlowEngine.parseReview(try await call(id, agent: reviewer,
                prompt: ProjectFlowEngine.taskReviewPrompt(checked, reviewer: reviewer, names: memberNames, ownerName: archive.settings.ownerName,
                                                   round: flow.plan?.rounds.first { $0.id == round.id } ?? round,
                                                   persona: MemberPersona.workPersona(for: reviewer, in: archive)),
                folder: folder.path, access: .readFiles, stage: t("複核「\(checked.title)」")))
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
        if quotaWaits.unavailableMembers(id).contains(lead) {
            handBack(t("負責人 \(memberName(lead)) 的額度用完了，沒有裁定。")); return false
        }
        leadRulings[taskID] = lead
        defer { leadRulings[taskID] = nil }
        setActivity(taskID, t("負責人 \(memberName(lead)) 正在裁定「\(current.title)」的複核異議……"))
        let reply: String
        do {
            reply = try await call(id, agent: lead,
                prompt: ProjectFlowEngine.adjudicationPrompt(current, lead: lead, names: memberNames, ownerName: archive.settings.ownerName,
                                                            round: archive.projectFlows[index].plan?.rounds.first { $0.id == round.id } ?? round,
                                                            persona: MemberPersona.workPersona(for: lead, in: archive)),
                folder: folder.path, access: .readFiles, stage: t("裁定「\(current.title)」的複核異議"))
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
        postRecord(id, from: lead, ProjectFlowEngine.rulingCard(ruled, rulings: Array(ruled.rulings.dropFirst(latest.rulings.count)), names: memberNames))
        return true
    }

    /// The owner rules on an author's disputes (支持作者 / 維持複核), then the task goes on.
    public func ruleDisputes(_ id: UUID, taskID: UUID, verdicts: [String: FlowVerdict]) {
        guard let current = task(id, taskID), current.status == .disputed, leadRulings[taskID] == nil else { return }
        var ruled = current
        ProjectFlowEngine.applyRulings(&ruled, verdicts: verdicts)
        guard ruled.status != .disputed else { services.report(t("請逐條裁定每一項異議。")); return }
        updateTask(id, taskID) { $0 = ruled }
        postRecord(id, from: nil, ProjectFlowEngine.rulingCard(ruled, rulings: Array(ruled.rulings.dropFirst(current.rulings.count)), names: memberNames))
        continueRound(id)
    }

    /// 換人接手: the member out of quota hands their unfinished tasks in this round to another member.
    public func handOverQuotaWork(_ id: UUID, from agent: MemberID, to other: MemberID) {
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
        show(t("\(memberName(lead)) 正在整理本輪報告……"))
        let report = try await call(id, agent: lead,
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
        services.notify(t("專案等你驗收"), "\(flow.title)：\(round.title)")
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
        guard !running, let index = flowIndex(id), let round = archive.projectFlows[index].activeRound,
              round.status == .awaitingAcceptance, let workspace = flowWorkspace(id) else { return }
        do {
            try workspace.acceptRound(round.id, original: archive.projectFlows[index].folder)
        } catch {
            services.report("\(t("拒絕寫入，請檢查差異及衝突")): \(error.localizedDescription)"); return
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
        guard !running, let index = flowIndex(id), var plan = archive.projectFlows[index].plan,
              let round = archive.projectFlows[index].activeRound, round.status == .awaitingAcceptance else { return }
        let text = opinion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { services.report(t("請寫下要修改什麼。")); return }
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
        job(id, activity: t("\(memberName(lead)) 正在寫整段工作總結……")) { [self] in
            let summary = try await call(id, agent: lead, prompt: ProjectFlowEngine.completionPrompt(flow, names: memberNames, writer: lead,
                                                                                                   persona: MemberPersona.workPersona(for: lead, in: archive)),
                                         folder: flow.folder, access: .readOnly)
            guard let current = flowIndex(id) else { return }
            archive.projectFlows[current].completionReport = summary
            archive.projectFlows[current].step = .completed
            postRecord(id, from: lead, ProjectFlowEngine.completionCard(summary))
            services.notify(t("專案完成"), flow.title)
        }
    }

    /// 開始新的一段工作: keeps the room and carries this segment's summary forward.
    public func startNewSegment(_ id: UUID) {
        guard let index = flowIndex(id), !running, archive.projectFlows[index].step == .completed else { return }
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
    public func addTask(_ id: UUID, member: MemberID, goal: String) {
        guard let index = flowIndex(id), var plan = archive.projectFlows[index].plan,
              let round = archive.projectFlows[index].activeRound, round.status != .accepted else { return }
        let text = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        plan.tasks.append(FlowTask(key: "\(round.key)-add\(plan.tasks.count)", roundKey: round.key,
                                   title: String(text.prefix(40)), member: member, goal: text))
        archive.projectFlows[index].plan = plan
        persist()
    }

    /// @ a member at work: 補充到他目前的任務.
    public func supplementTask(_ id: UUID, member: MemberID, text: String) {
        guard let index = flowIndex(id), let plan = archive.projectFlows[index].plan,
              let target = plan.tasks.first(where: { $0.member == member && [.running, .fixing, .reviewing].contains($0.status) })
                ?? plan.tasks.first(where: { $0.member == member && $0.status == .pending }) else {
            services.report(t("這位成員目前沒有進行中或待開始的任務。")); return
        }
        updateTask(id, target.id) { $0.supplements.append(String(text.prefix(2_000))) }
    }

    /// 成員匯報: ask a member about their work (read-only, no task changes).
    public func ask(_ id: UUID, member: MemberID, question: String, answer: @escaping (String) -> Void) {
        guard let flow = flowIndex(id).map({ archive.projectFlows[$0] }), !running else { return }
        job(id, activity: t("\(memberName(member)) 正在回答……")) { [self] in
            answer(try await call(id, agent: member, prompt: ProjectFlowEngine.askMemberPrompt(question, member: member, flow: flow, names: memberNames,
                                                                                               persona: MemberPersona.workPersona(for: member, in: archive)),
                                  folder: flow.folder, access: .readFiles))
        }
    }

    /// Removes the project, its meeting room and its working copies. Returns false when busy or gone.
    @discardableResult
    public func delete(_ id: UUID) -> Bool {
        guard !running, let index = flowIndex(id) else { return false }
        if let roomID = archive.projectFlows[index].roomID { archive.rooms.removeAll { $0.id == roomID } }
        if let root = state.persistence?.root {
            try? FileManager.default.removeItem(at: root.appendingPathComponent("flows/\(id.uuidString)"))
        }
        archive.projectFlows.remove(at: index)
        persist()
        return true
    }

    // MARK: Plumbing

    /// Runs one flow job; errors stop the job and are shown, never retried automatically.
    private func job(_ id: UUID, activity: String, _ body: @escaping () async throws -> Void) {
        guard !running else { return }
        running = true
        cancelled = false
        show(activity)
        Task {
            do { try await body() }
            catch {
                if let index = flowIndex(id) { archive.projectFlows[index].paused = true }
                services.report(cancelled ? nil : "\(t("專案工作暫停")): \(error.localizedDescription)")
            }
            running = false
            runIDs = []
            activities = [:]
            show(nil)
            persist()
            if let next = pendingRun {
                pendingRun = nil
                continueRound(next)
            }
        }
    }

    /// `.stagedWrite` edits `folder` in place (always an AIROOM-owned copy);
    /// read modes work on a filtered temporary copy of it.
    private func call(_ id: UUID, agent: MemberID, prompt: String, folder: String,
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
                quotaWaits.recordWait(id, agent: agent, stage: stage.isEmpty ? progressLine ?? t("專案工作") : stage,
                                      message: error.localizedDescription)
            }
            throw error
        }
    }
}
