import AIROOMFiles
import Foundation

// MARK: Project room (項目會議室), after upstream AIROOM's project flow:
// 1 討論 → 2 定負責人 → 3 方案 (rounds + tasks, confirmed by the user) →
// 4 執行 (each task in its own copy, reviewed per the chosen level, merged into
// the round copy) → 5 驗收 (the user passes or returns each round; only a pass
// writes to the project folder) → 6 完成 (a whole-work summary).

public enum ReviewLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case deep, standard, fast
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .deep: return "深入複核"
        case .standard: return "標準複核"
        case .fast: return "快速推進"
        }
    }
    public var detail: String {
        switch self {
        case .deep: return "每項任務和每輪成果都有人檢查；重要的活，呼叫次數多"
        case .standard: return "只檢查每輪的匯總成果；大多數情況"
        case .fast: return "不安排例行複核，每輪由你決定要不要檢查；最省呼叫"
        }
    }
}

public enum FlowStep: String, Codable, CaseIterable, Sendable {
    case discussion, leader, plan, executing, acceptance, completed
    public var title: String {
        switch self {
        case .discussion: return "討論"
        case .leader: return "定負責人"
        case .plan: return "方案"
        case .executing: return "執行"
        case .acceptance: return "驗收"
        case .completed: return "完成"
        }
    }
}

public enum FlowTaskStatus: String, Codable, Sendable {
    /// `disputed`: the author disputed review findings; waits for the owner's ruling.
    case pending, running, reviewing, fixing, done, failed, disputed
    public var column: Int { self == .pending ? 0 : (self == .done ? 2 : 1) }
}

public struct FlowTask: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var key: String
    public var roundKey: String
    public var title: String
    public var member: MemberID
    public var goal: String
    public var criteria: [String]
    public var dependencies: [String]
    public var status: FlowTaskStatus
    public var summary: String
    public var reviewer: MemberID?
    public var findings: String
    public var returns: Int
    /// Extra requirements added while working (補充到他目前的任務).
    public var supplements: [String]
    public var changes: [FileChange]
    public var error: String?
    /// Files or folders the lead expects this task to change (relative paths).
    /// Tasks run side by side only when both list files and they don't overlap.
    public var files: [String]
    /// The latest review's findings, with ids the author can dispute.
    public var openFindings: [FlowFinding]
    /// Findings the author disputed on the latest attempt, waiting for a ruling.
    public var disputes: [FlowDispute]
    public var rulings: [FlowRuling]
    /// Returns given back after a ruling for the author (at most `ProjectFlowEngine.maxWaivers`).
    public var waivers: Int
    /// The step a failed task was on, so 繼續 resumes a fix or review on the same copy.
    public var failedAt: FlowTaskStatus?
    /// How many of `supplements` the member knew of when they last finished work on this copy; nil before that.
    public var supplementsSent: Int?
    /// A retried task must keep the owner's reduced round even if it is the only task.
    var retryOnCurrentRound: Data?

    /// IDs are added only to newly submitted requirements. Older documents have the original strings alone.
    var supplementIDs: [Int: UUID]?

    mutating func addSupplement(_ text: String) {
        if supplementIDs == nil { supplementIDs = [:] }
        supplementIDs?[supplements.count] = UUID()
        supplements.append(text)
    }

    func supplementIdentity(at index: Int) -> String {
        supplementIDs?[index]?.uuidString ?? ContentHash.sha256Hex(Data(supplements[index].utf8))
    }

    /// Supplements the owner added after the member was asked. The task is not finished before they are dealt with.
    public var unsentSupplements: [String] { supplementsSent.map { Array(supplements.dropFirst(max(0, $0))) } ?? [] }

    public init(id: UUID = UUID(), key: String, roundKey: String, title: String, member: MemberID, goal: String,
                criteria: [String] = [], dependencies: [String] = [], files: [String] = []) {
        self.id = id; self.key = key; self.roundKey = roundKey; self.title = String(title.prefix(120))
        self.member = member; self.goal = String(goal.prefix(4_000)); self.criteria = Array(criteria.prefix(12))
        self.dependencies = dependencies; status = .pending; summary = ""; reviewer = nil; findings = ""
        returns = 0; supplements = []; changes = []; error = nil
        self.files = ProjectFlowEngine.normalizedPaths(files); openFindings = []; disputes = []; rulings = []; waivers = 0; failedAt = nil
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(UUID.self, forKey: .id)
        key = try box.decode(String.self, forKey: .key)
        roundKey = try box.decode(String.self, forKey: .roundKey)
        title = try box.decode(String.self, forKey: .title)
        member = try box.decode(MemberID.self, forKey: .member)
        goal = try box.decode(String.self, forKey: .goal)
        criteria = try box.decode([String].self, forKey: .criteria)
        dependencies = try box.decode([String].self, forKey: .dependencies)
        status = try box.decode(FlowTaskStatus.self, forKey: .status)
        summary = try box.decode(String.self, forKey: .summary)
        reviewer = try? box.decodeIfPresent(MemberID.self, forKey: .reviewer)
        findings = try box.decode(String.self, forKey: .findings)
        returns = try box.decode(Int.self, forKey: .returns)
        supplements = try box.decode([String].self, forKey: .supplements)
        changes = try box.decode([FileChange].self, forKey: .changes)
        error = try? box.decodeIfPresent(String.self, forKey: .error)
        files = (try? box.decodeIfPresent([String].self, forKey: .files)) ?? []
        openFindings = (try? box.decodeIfPresent([FlowFinding].self, forKey: .openFindings)) ?? []
        disputes = (try? box.decodeIfPresent([FlowDispute].self, forKey: .disputes)) ?? []
        rulings = (try? box.decodeIfPresent([FlowRuling].self, forKey: .rulings)) ?? []
        waivers = (try? box.decodeIfPresent(Int.self, forKey: .waivers)) ?? 0
        failedAt = try? box.decodeIfPresent(FlowTaskStatus.self, forKey: .failedAt)
        retryOnCurrentRound = try? box.decodeIfPresent(Data.self, forKey: .retryOnCurrentRound)
        // Without them a requirement is at worst told twice. An error here would lose every project in the file.
        supplementIDs = try? box.decodeIfPresent([Int: UUID].self, forKey: .supplementIDs)
        if let sent = try? box.decode(Int.self, forKey: .supplementsSent) {
            supplementsSent = (0...supplements.count).contains(sent) ? sent : 0
        }
    }
}

public enum FlowRoundStatus: String, Codable, Sendable {
    case pending, executing, checking, awaitingAcceptance, accepted, changesRequested
}

public struct FlowRound: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var key: String
    public var title: String
    public var goal: String
    public var status: FlowRoundStatus
    /// The round report (what was done, deliverables, validation, remaining issues).
    public var report: String
    /// The owner's decision can supersede the report written before acceptance.
    /// Older projects and rounds with no exceptions have no such note.
    var retainedFilesNote: String?
    /// Note the user gave when starting this round ("附言").
    public var startNote: String
    /// Why the user returned this round, if they did.
    public var userOpinion: String
    public var changes: [FileChange]
    /// Optional for reports created before modification-only recovery checks.
    var reportedEdits: ReportedEdits?

    public init(id: UUID = UUID(), key: String, title: String, goal: String) {
        self.id = id; self.key = key; self.title = String(title.prefix(120)); self.goal = String(goal.prefix(4_000))
        status = .pending; report = ""; startNote = ""; userOpinion = ""; changes = []
    }

    func accepting(_ review: DeletionReview?, language: InterfaceLanguage) -> Self {
        var result = self
        result.status = .accepted
        result.reportedEdits = nil
        if let review, !review.kept.isEmpty {
            result.changes.removeAll { review.kept.contains($0.path) }
            result.retainedFilesNote = review.note(english: language == .english)
        }
        return result
    }

    /// Keep the actual decision within the existing per-round prompt limit,
    /// even when the report alone would consume the entire allowance.
    var summaryContext: String {
        let decision = retainedFilesNote.map { "\n" + DeletionReview.excerpt($0) } ?? ""
        return String(report.prefix(3_000 - decision.count)) + decision
    }

    package var acceptanceReport: String {
        guard status == .accepted, let retainedFilesNote else { return report }
        return retainedFilesNote + "\n\n" + report
    }
}

public struct FlowPlan: Codable, Equatable, Sendable {
    public var objective: String
    public var scope: String
    public var deliverables: [String]
    public var acceptance: [String]
    public var rounds: [FlowRound]
    public var tasks: [FlowTask]
    public var version: Int
    public init(objective: String, scope: String, deliverables: [String], acceptance: [String],
                rounds: [FlowRound], tasks: [FlowTask], version: Int = 1) {
        self.objective = objective; self.scope = scope; self.deliverables = deliverables
        self.acceptance = acceptance; self.rounds = rounds; self.tasks = tasks; self.version = version
    }

    mutating func addRevisions(for round: FlowRound, opinion: String) {
        let owners = Array(Set(tasks(in: round).map(\.member))).sorted { $0.rawValue < $1.rawValue }
        for (n, member) in owners.enumerated() {
            let mine = tasks(in: round).filter { $0.member == member }
            let files = mine.contains { $0.files.isEmpty } ? [] : mine.flatMap(\.files)
            tasks.append(FlowTask(key: "\(round.key)-fix\(tasks.count + n)", roundKey: round.key,
                                  title: AppName.revisionTask.text(), member: member, goal: opinion,
                                  criteria: ["驗收意見中提到的問題都已處理"], files: files))
        }
    }

    mutating func repeatTasks(in round: FlowRound) {
        for t in tasks.indices where tasks[t].roundKey == round.key {
            tasks[t].status = .pending
            tasks[t].failedAt = nil
            tasks[t].retryOnCurrentRound = nil
        }
    }
    public func tasks(in round: FlowRound) -> [FlowTask] { tasks.filter { $0.roundKey == round.key } }
    /// Whether nothing is left to do in the round, so that it can be reported on and accepted.
    func isFinished(_ round: FlowRound) -> Bool { tasks(in: round).allSatisfy { $0.status == .done } }
}

public struct ProjectFlow: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var folder: String
    public var members: [MemberID]
    public var lead: MemberID?
    public var reviewLevel: ReviewLevel
    public var step: FlowStep
    /// Discussion room (a hidden lounge meeting that may read the project files).
    public var roomID: UUID?
    public var plan: FlowPlan?
    /// Change requests the user made to the plan, newest last.
    public var planRequests: [String]
    /// Only mark a request when submitted. Old request history cannot tell us whether it failed.
    var revisionPending: Bool?
    var canRevisePlan: Bool {
        lead != nil && plan != nil && (step == .plan || (step == .executing && activeRound?.status == .pending))
    }
    public var pendingPlanChange: String? {
        revisionPending == true && canRevisePlan ? planRequests.last : nil
    }
    public var currentRound: Int
    public var paused: Bool
    /// Material handed over from roundtables, used by the next plan.
    public var materials: [String]
    public var completionReport: String
    /// Summary of the previous segment of work ("開始新的一段工作").
    public var previousSummary: String
    public var segment: Int
    public var calls: Int
    public var createdAt: Date
    /// How many tasks may run at the same time (1–3).
    public var maxParallel: Int
    /// Members whose quota ran out; their work waits (never re-sent by itself).
    public var quotaWaits: [FlowQuotaWait]

    public init(id: UUID = UUID(), title: String, folder: String, members: [MemberID], reviewLevel: ReviewLevel = .standard) {
        self.id = id; self.title = String(title.prefix(80)); self.folder = folder; self.members = members
        lead = nil; self.reviewLevel = reviewLevel; step = .discussion; roomID = nil; plan = nil; planRequests = []
        currentRound = 0; paused = false; materials = []; completionReport = ""; previousSummary = ""
        segment = 1; calls = 0; createdAt = .now; maxParallel = 2; quotaWaits = []
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(UUID.self, forKey: .id)
        title = try box.decode(String.self, forKey: .title)
        folder = try box.decode(String.self, forKey: .folder)
        members = try box.decode([MemberID].self, forKey: .members)
        lead = try box.decodeIfPresent(MemberID.self, forKey: .lead)
        reviewLevel = try box.decode(ReviewLevel.self, forKey: .reviewLevel)
        step = try box.decode(FlowStep.self, forKey: .step)
        roomID = try box.decodeIfPresent(UUID.self, forKey: .roomID)
        plan = try box.decodeIfPresent(FlowPlan.self, forKey: .plan)
        planRequests = try box.decode([String].self, forKey: .planRequests)
        revisionPending = try box.decodeIfPresent(Bool.self, forKey: .revisionPending)
        currentRound = try box.decode(Int.self, forKey: .currentRound)
        paused = try box.decode(Bool.self, forKey: .paused)
        materials = try box.decode([String].self, forKey: .materials)
        completionReport = try box.decode(String.self, forKey: .completionReport)
        previousSummary = try box.decode(String.self, forKey: .previousSummary)
        segment = try box.decode(Int.self, forKey: .segment)
        calls = try box.decode(Int.self, forKey: .calls)
        createdAt = try box.decode(Date.self, forKey: .createdAt)
        maxParallel = min(3, max(1, (try? box.decodeIfPresent(Int.self, forKey: .maxParallel)) ?? 2))
        quotaWaits = (try? box.decodeIfPresent([FlowQuotaWait].self, forKey: .quotaWaits)) ?? []
        settleInterruptedStep()
    }

    /// Up to 0.7.0 a round's new status was saved just before the project's step followed it. If the app stopped between
    /// the two, the owner found neither the next round nor the finished report. The step then follows the round here.
    private mutating func settleInterruptedStep() {
        if step == .acceptance, activeRound?.status == .accepted,
           let next = plan?.rounds.firstIndex(where: { $0.status != .accepted }) {
            currentRound = next
            step = .executing
        }
        if step == .executing, activeRound?.status == .awaitingAcceptance { step = .acceptance }
    }

    mutating func reopen(_ round: FlowRound, keepingTasks: Bool) {
        if !keepingTasks { plan?.repeatTasks(in: round) }
        plan?.rounds[currentRound].status = .executing
        step = .executing
        paused = false
    }

    /// Up to 0.7.0 tasks could be added to a round that waited for the owner, and stayed undone. It goes back to work first.
    var awaitsWithOpenTasks: Bool {
        guard step == .acceptance, let plan, let round = activeRound else { return false }
        return round.status == .awaitingAcceptance && !plan.isFinished(round)
    }

    /// Every round is accepted and written, but the summary that closes this segment is still missing.
    public var lacksSummary: Bool {
        guard step == .acceptance, let plan, !plan.rounds.isEmpty else { return false }
        return plan.rounds.allSatisfy { $0.status == .accepted }
    }

    /// Work that stopped part-way and goes on only when the owner continues it: after a pause or a failure, and also
    /// after the app closed in the middle of it, which leaves no mark. Read it only while no project is running.
    public var canContinue: Bool {
        guard step == .executing, let plan, let round = activeRound, [.executing, .checking].contains(round.status) else {
            return lacksSummary || awaitsWithOpenTasks
        }
        let open = plan.tasks(in: round).filter { $0.status != .done }
        // What waits for a ruling goes on by itself after it, and so does what is listed later and depends on that.
        var ruling: Set<String> = []
        for task in open where task.status == .disputed || !ruling.isDisjoint(with: task.dependencies) { ruling.insert(task.key) }
        return paused || open.isEmpty || open.contains { !ruling.contains($0.key) }
    }

    public var activeRound: FlowRound? {
        guard let plan, plan.rounds.indices.contains(currentRound) else { return nil }
        return plan.rounds[currentRound]
    }
}

// MARK: Plan parsing and validation

public enum FlowPlanError: Error, LocalizedError, Equatable {
    case unreadable, empty, unknownMember(String), unknownRound(String), tooLarge
    public var errorDescription: String? {
        switch self {
        case .unreadable: return FailureNote.planUnreadable.text()
        case .empty: return FailureNote.planEmpty.text()
        case .unknownMember(let name): return FailureNote.planUnknownMember.text(name)
        case .unknownRound(let key): return FailureNote.planUnknownRound.text(key)
        case .tooLarge: return FailureNote.planTooLarge.text()
        }
    }
}

public enum ProjectFlowEngine {
    public static let maxReturns = 2

    static func agent(_ value: Any?, members: [MemberID]) -> MemberID? {
        guard let text = (value as? String)?.lowercased() else { return nil }
        return members.first { text == $0.handle.lowercased() || text == $0.rawValue.lowercased() }
            ?? members.first { text.contains($0.handle.lowercased()) }
    }

    /// Parses the lead's JSON plan. Members must be present; tasks must point
    /// at rounds; dependencies are kept only when they name an earlier task.
    public static func parsePlan(_ text: String, members: [MemberID], version: Int = 1) throws -> FlowPlan {
        guard let object = LoungeEngine.jsonObject(in: text) else { throw FlowPlanError.unreadable }
        let strings = { (key: String) in ((object[key] as? [Any]) ?? []).compactMap { $0 as? String }.map { String($0.prefix(400)) } }
        let rounds = ((object["rounds"] as? [[String: Any]]) ?? []).enumerated().map { index, item in
            FlowRound(key: (item["key"] as? String) ?? "r\(index + 1)",
                      title: (item["title"] as? String) ?? AppName.round.text("\(index + 1)"), goal: (item["goal"] as? String) ?? "")
        }
        var tasks: [FlowTask] = []
        for (index, item) in ((object["tasks"] as? [[String: Any]]) ?? []).enumerated() {
            guard let member = agent(item["member"], members: members) else {
                throw FlowPlanError.unknownMember((item["member"] as? String) ?? "?")
            }
            let roundKey = (item["round"] as? String) ?? (item["roundKey"] as? String) ?? rounds.first?.key ?? "r1"
            guard rounds.contains(where: { $0.key == roundKey }) else { throw FlowPlanError.unknownRound(roundKey) }
            let known = Set(tasks.map(\.key))
            tasks.append(FlowTask(key: (item["key"] as? String) ?? "t\(index + 1)", roundKey: roundKey,
                                  title: (item["title"] as? String) ?? AppName.task.text("\(index + 1)"), member: member,
                                  goal: (item["goal"] as? String) ?? "",
                                  criteria: ((item["criteria"] as? [Any]) ?? []).compactMap { $0 as? String },
                                  dependencies: ((item["dependencies"] as? [Any]) ?? []).compactMap { $0 as? String }.filter(known.contains),
                                  files: ((item["files"] as? [Any]) ?? []).compactMap { $0 as? String }))
        }
        guard !rounds.isEmpty, !tasks.isEmpty else { throw FlowPlanError.empty }
        guard rounds.count <= 20, tasks.count <= 60 else { throw FlowPlanError.tooLarge }
        // Rounds with no task are dropped rather than run empty.
        let used = rounds.filter { round in tasks.contains { $0.roundKey == round.key } }
        return FlowPlan(objective: String(((object["objective"] as? String) ?? "").prefix(2_000)),
                        scope: String(((object["scope"] as? String) ?? "").prefix(2_000)),
                        deliverables: strings("deliverables"), acceptance: strings("acceptance"),
                        rounds: used, tasks: tasks, version: version)
    }

    /// Who reviews a task, after upstream: anyone but the author, fewest reviews so far first, the
    /// lead last (so with three or more members the lead stays free to rule on disputes), members
    /// out of quota after everyone else. A task keeps its reviewer while that member can still do it.
    public static func reviewer(for task: FlowTask, lead: MemberID, members: [MemberID],
                                assigned: [FlowTask] = [], unavailable: Set<MemberID> = []) -> MemberID {
        if let kept = task.reviewer, kept != task.member, members.contains(kept), !unavailable.contains(kept) { return kept }
        let candidates = members.filter { $0 != task.member }
        func count(_ id: MemberID) -> Int { assigned.filter { $0.id != task.id && $0.reviewer == id }.count }
        func rank(_ id: MemberID) -> [Int] {
            [unavailable.contains(id) ? 1 : 0, count(id), id == lead ? 1 : 0, members.firstIndex(of: id) ?? 0]
        }
        return candidates.min { rank($0).lexicographicallyPrecedes(rank($1)) } ?? lead
    }

    // MARK: Prompts

    static func membersLine(_ flow: ProjectFlow, names: [MemberID: String]) -> String {
        flow.members.map { "\(names[$0] ?? $0.rawValue)（member 填 \"\($0.handle)\"）" }.joined(separator: "、")
    }

    /// A preview preserves the required content even if it cannot be sent.
    /// The host uses request(limit:) after reserving space for the folder notice.
    public static func planPrompt(_ flow: ProjectFlow, discussion: String, names: [MemberID: String], ownerName: String,
                                  persona: String = "") -> String {
        let prompt = ProjectPlanPrompt(flow, discussion: discussion, names: names, ownerName: ownerName, persona: persona)
        return (try? prompt.preview(limit: CLIRunOptions.promptLimit)) ?? ""
    }

    public static func taskPrompt(_ task: FlowTask, flow: ProjectFlow, round: FlowRound, names: [MemberID: String], ownerName: String,
                                  profile: String = "") -> String {
        taskPrompt(task, rulings: FlowRulingsInForce(task), flow: flow, round: round, names: names, ownerName: ownerName, profile: profile)
    }

    /// `task` may hold shortened texts. The rulings come from the saved ones.
    static func taskPrompt(_ task: FlowTask, rulings: FlowRulingsInForce, flow: ProjectFlow, round: FlowRound,
                           names: [MemberID: String], ownerName: String, profile: String) -> String {
        let plan = flow.plan
        let deps = plan?.tasks.filter { task.dependencies.contains($0.key) }
            .map { "- \($0.title)（\(names[$0.member] ?? $0.member.rawValue)）：\(String($0.summary.prefix(1_500)))" }.joined(separator: "\n") ?? ""
        let fix = task.status == .fixing ? fixSection(task, rulings: rulings, ownerName: ownerName) : ""
        let unsent = task.unsentSupplements, known = task.supplements.dropLast(unsent.count)
        return """
        你是 \(names[task.member] ?? task.member.rawValue)，在 AIROOM 專案「\(flow.title)」執行一項任務。目前資料夾是這項任務專用的副本；只修改這個資料夾內的檔案，絕對不要動其他路徑。\(ownerName)驗收前，原始專案不會改變。
        只用檔案工具（讀取、搜尋、編輯、寫檔）完成工作；不要用終端機指令（shell），寫入執行端不會放行，指令會被拒絕而且整個回合不會有回覆。
        \(profile)
        專案目標：\(plan?.objective ?? "")
        本輪（\(round.title)）目標：\(round.goal)
        \(round.startNote.isEmpty ? "" : "\(ownerName)開始這一輪時的附言（要遵守並在報告中核對）：\(round.startNote)")
        \(round.userOpinion.isEmpty ? "" : "\(ownerName)上次驗收的意見（這輪要處理）：\(round.userOpinion)")
        任務：\(task.title)
        目標：\(task.goal)
        完成標準：\n\(task.criteria.map { "- \($0)" }.joined(separator: "\n"))
        \(task.files.isEmpty ? "" : "預計修改的檔案：\(task.files.joined(separator: "、"))。同一輪可能有其他成員同時在改別的檔案；盡量只改這些，必須改別的檔案時在報告裡說明。")
        \(deps.isEmpty ? "" : "前置任務的成果：\n\(deps)")
        \(known.isEmpty ? "" : "補充要求：\n\(known.map { "- \($0)" }.joined(separator: "\n"))")
        \(fix)
        \(unsent.isEmpty ? "" : supplementSection(task, unsent, alone: fix.isEmpty, ownerName: ownerName))
        完成後用一段話說明你改了什麼，再逐條說明每個完成標準是否做到、怎麼驗證的。不要聲稱做了沒做的事。
        """
    }

    /// Requirements that came while the member was working: they go on from what they made, and do not do it twice.
    private static func supplementSection(_ task: FlowTask, _ added: [String], alone: Bool, ownerName: String) -> String {
        """
        這項任務已經做過一次，目前資料夾就是做完的樣子，不要重做。\(ownerName)後來又補充了以下要求，\(alone ? "只處理這些" : "和上面的問題一起處理")：
        \(added.map { "- \($0)" }.joined(separator: "\n"))
        上次的完成說明：\(String(task.summary.prefix(4_000)))
        這次的說明要涵蓋整項任務，包含上次做完的部分。
        """
    }

    /// Setting up a site can add hundreds of files. Their names must not push the instructions out of the request. The
    /// reader has the folder, which shows everything but the files that are gone: those come first.
    static func changeList(_ changes: [FileChange], limit: Int = 6_000) -> String {
        func text(_ change: FileChange) -> String { "\(change.kind.rawValue) \(change.path)" }
        let all = changes.map(text).joined(separator: "、")
        guard all.count > limit else { return all }
        var shown: [String] = [], length = 0
        for change in changes.filter({ $0.kind == .deleted }) + changes.filter({ $0.kind != .deleted }) {
            length += text(change).count + 1
            guard length <= limit else { break }
            shown.append(text(change))
        }
        return shown.joined(separator: "、") + "，另外還有 \(changes.count - shown.count) 個沒有列出，請直接查看資料夾"
    }

    /// What the author must fix; findings that were not upheld already may be disputed with a closing line.
    static func fixSection(_ task: FlowTask, rulings: FlowRulingsInForce, ownerName: String) -> String {
        guard !task.openFindings.isEmpty else { return task.findings.isEmpty ? "" : "\n複核退回，請先修正這些問題：\n\(task.findings)\n" }
        let disputable = task.openFindings.filter { rulings.upheld[$0.id] == nil }
        let upheld = task.openFindings.filter { rulings.upheld[$0.id] != nil }
        var lines = ["", "複核退回，請處理這些問題："]
        lines += disputable.map { "- " + $0.line }
        if !upheld.isEmpty {
            // The ruling is the owner's last word: it outranks the round note and the earlier discussion.
            lines.append("以下異議已裁定維持複核。這是最後的決定，優先於先前的附言、討論和你自己的判斷；必須照著修改檔案，不能再提異議，也不能只用說明代替修改：")
            lines += upheld.map { finding in
                let note = rulings.upheld[finding.id]?.note.map { "（裁定理由：\($0)）" } ?? ""
                return "- " + finding.line + note
            }
        }
        if !disputable.isEmpty {
            lines.append("""
            如果你確定上面某一條不成立（例如誤解需求、和完成標準矛盾），可以不改它，改在報告最後單獨一行寫：
            \(disputeMarker) {"disputes":[{"finding":"f1","reason":"為什麼這條不成立"}]}
            由專案負責人或\(ownerName)裁定。其餘問題仍要修正；沒有異議就不要寫這一行。
            """)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func taskReviewPrompt(_ task: FlowTask, reviewer: MemberID, names: [MemberID: String], ownerName: String = "使用者",
                                        round: FlowRound? = nil, persona: String = "") -> String {
        taskReviewPrompt(task, rulings: FlowRulingsInForce(task), reviewer: reviewer, names: names, ownerName: ownerName,
                         round: round, persona: persona)
    }

    /// `task` may hold shortened texts. The rulings come from the saved ones.
    static func taskReviewPrompt(_ task: FlowTask, rulings: FlowRulingsInForce, reviewer: MemberID, names: [MemberID: String],
                                 ownerName: String, round: FlowRound?, persona: String) -> String {
        // The owner's round note and return opinion bind the reviewer too.
        let notes = [round.map(\.startNote).flatMap { $0.isEmpty ? nil : "\(ownerName)開始這一輪時的附言：\($0)" },
                     round.map(\.userOpinion).flatMap { $0.isEmpty ? nil : "\(ownerName)上次驗收的意見：\($0)" }]
            .compactMap { $0 }.joined(separator: "\n")
        let settled = rulings.settled.isEmpty ? ""
            : "以下問題已裁定支持作者，不要再提：\n" + rulings.settled.map { "- \($0.location)：\($0.request)" }.joined(separator: "\n")
        return """
        你是 \(names[reviewer] ?? reviewer.rawValue)，請複核 \(names[task.member] ?? task.member.rawValue) 完成的任務「\(task.title)」。目前資料夾是他做完後的副本，只讀查看，不要修改檔案。
        \(persona)
        任務目標：\(task.goal)
        完成標準：\n\(task.criteria.map { "- \($0)" }.joined(separator: "\n"))
        \(task.supplements.isEmpty ? "" : "\(ownerName)後來補充的要求，也要核對：\n\(task.supplements.map { "- \($0)" }.joined(separator: "\n"))")
        變更的檔案：\(changeList(task.changes))
        他的說明：\(String(task.summary.prefix(4_000)))
        \(notes)
        \(settled)
        實際查看檔案核對每個完成標準。只回傳一個 JSON 物件（\(LoungeEngine.quoteRule)）：
        {"verdict":"pass 或 changes","summary":"一兩句結論","findings":[{"severity":"blocking/should-fix/optional","location":"檔案或位置","request":"要怎麼改"}]}
        只有 blocking 或 should-fix 的問題才判 changes。
        """
    }

    public static func roundCheckPrompt(_ round: FlowRound, flow: ProjectFlow, tasks: [FlowTask], checker: MemberID,
                                        names: [MemberID: String], verify: Bool, persona: String = "") -> String {
        let request = RoundReportPrompt(round, flow: flow, tasks: tasks, checker: checker,
                                        names: names, verify: verify, persona: persona)
        return (try? request.next(from: 0, limit: CLIRunOptions.promptLimit).text) ?? FailureNote.projectPromptTooLong.text()
    }

    public static func completionPrompt(_ flow: ProjectFlow, names: [MemberID: String], writer: MemberID? = nil,
                                        persona: String = "") -> String {
        let rounds = (flow.plan?.rounds ?? []).map { "【\($0.title)】\n\($0.summaryContext)" }.joined(separator: "\n\n")
        let role = writer == flow.lead || flow.lead == nil ? "這個專案的負責人。" : "受託代寫這一次的總結，專案負責人不變。"
        return """
        \(writer.map { "你是 \(names[$0] ?? $0.rawValue)，\(role)" } ?? "")\(persona.isEmpty ? "" : "\n\(persona)\n")AIROOM 專案「\(flow.title)」這一段工作已全部驗收。請寫整段工作總結：目標、各輪成果、修正過什麼（含被退回的地方）、還留下哪些問題或建議。不要使用工具或修改檔案。直接輸出總結正文。
        專案目標：\(flow.plan?.objective ?? "")
        === 各輪報告 ===
        \(rounds)
        """
    }

    public static func askMemberPrompt(_ question: String, member: MemberID, flow: ProjectFlow, names: [MemberID: String],
                                       persona: String = "") -> String {
        let mine = (flow.plan?.tasks ?? []).filter { $0.member == member }
            .map { "- \($0.title)（\($0.status.rawValue)）：\(String($0.summary.prefix(1_500)))" }.joined(separator: "\n")
        return """
        你是 \(names[member] ?? member.rawValue)，正在 AIROOM 專案「\(flow.title)」工作。使用者在你的匯報頁問你問題。只讀回答，不要修改檔案、不要改任務。
        \(persona)
        你負責的任務：\n\(mine)
        問題：\(question)
        """
    }
}

// MARK: Copies — the project folder only changes when the user accepts a round.

public final class ProjectWorkspace {
    public let rounds: WorkspaceStaging
    public let tasks: WorkspaceStaging

    public init(root: URL, flowID: UUID) throws {
        let base = try WorkspacePaths.project(root, flowID, create: true)
        rounds = try WorkspaceStaging(storage: WorkspacePaths.stages(in: base, tasks: false),
                                      copies: WorkspaceCopies(), shortNames: true)
        tasks = try WorkspaceStaging(storage: WorkspacePaths.stages(in: base, tasks: true),
                                     copies: WorkspaceCopies(), shortNames: true)
    }

    init(rounds: WorkspaceStaging, tasks: WorkspaceStaging) {
        self.rounds = rounds
        self.tasks = tasks
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// The round's integration copy, taken from the project folder when the round starts. `fresh` when no work went into
    /// the round yet: a copy that is already there may have been cut off by an older version, which left no mark.
    public func roundFolder(_ round: UUID, original: String, fresh: Bool = false) throws -> URL {
        try rounds.requireNoWriteBack(round)
        if !fresh, rounds.isComplete(round) { return rounds.workingDirectory(round) }
        #if os(Windows)
        return try rounds.prepareChecked(id: round, source: URL(fileURLWithPath: original), replacingAttempt: true)
        #else
        if hasRound(round) { try rounds.discard(id: round) }
        return try rounds.prepare(id: round, source: URL(fileURLWithPath: original))
        #endif
    }

    public func hasRound(_ round: UUID) -> Bool { exists(rounds.stageDirectory(round)) }
    /// Whether the round has a copy that work can go on in. One that was cut off holds nobody's work.
    public func hasWholeRound(_ round: UUID) -> Bool { rounds.isComplete(round) }

    func recordChanges(for round: inout FlowRound) throws {
        let changes = try rounds.changes(id: round.id)
        round.reportedEdits = ReportedEdits.applies(to: changes)
            ? try ReportedEdits(changes, in: rounds.workingDirectory(round.id), staging: rounds, original: false) : nil
        round.changes = changes
    }

    /// Only the saved switch to execution with prior tasks kept may activate
    /// a prepared replacement. A new run must start from the current folder.
    func hasWorkToResume(in round: FlowRound, plan: FlowPlan?) throws -> Bool {
        if round.status == .executing, ReportedEdits.applies(to: round.changes),
           plan?.tasks(in: round).contains(where: { $0.status == .done }) == true {
            try rounds.finishReopening(id: round.id)
        }
        return hasWholeRound(round.id)
    }

    /// Whether the project folder shows that the listed changes are not in it. Edited files do not tell.
    private func lacks(_ changes: [FileChange], original: String) -> Bool {
        let folder = URL(fileURLWithPath: original)
        return changes.contains { $0.kind != .modified && exists(folder.appendingPathComponent($0.path)) == ($0.kind == .deleted) }
    }

    /// A fresh copy of the round's current state for one task attempt.
    public func taskFolder(_ task: UUID, round: UUID) throws -> URL {
        try rounds.requireNoWriteBack(round)
        #if os(Windows)
        return try tasks.prepareChecked(id: task, source: rounds.workingDirectory(round), replacingAttempt: true)
        #else
        if exists(tasks.stageDirectory(task)) { try tasks.discard(id: task) }
        return try tasks.prepare(id: task, source: rounds.workingDirectory(round))
        #endif
    }

    /// The task's copy as it was left (a fix or review in progress), if it still exists.
    public func existingTaskFolder(_ task: UUID) -> URL? {
        tasks.isComplete(task) ? tasks.workingDirectory(task) : nil
    }

    public func taskChanges(_ task: UUID) -> [FileChange] { (try? tasks.changes(id: task)) ?? [] }

    /// The round's copy remembers which tasks are in it. The saved state can be older than the merge, and a task
    /// that ran again on top of its own work would do everything twice.
    func mergeMark(_ task: UUID, round: UUID) -> URL {
        rounds.stageDirectory(round).appendingPathComponent("merged", isDirectory: true).appendingPathComponent(task.uuidString)
    }

    /// How many added requirements the task's work in the round's copy covers; nil when its work is not there.
    /// Finishes a merge that was interrupted: both copies are the app's own.
    public func merged(_ task: UUID, round: UUID) throws -> Int? {
        try mergeReceipt(task, round: round)?.count
    }

    private func receipt(at file: URL) throws -> FlowMergeReceipt? {
        exists(file) ? FlowMergeReceipt(data: try Data(contentsOf: file)) : nil
    }

    func mergeReceipt(_ task: UUID, round: UUID) throws -> FlowMergeReceipt? {
        if let receipt = try receipt(at: mergeMark(task, round: round)) { return receipt }
        guard tasks.wasInterrupted(task) else { return nil }
        try rounds.requireNoWriteBack(round)
        try rounds.requireFinished(round)
        let receipt = try pendingCoverage(task)
        do {
            try tasks.finishWriteBack(id: task, original: rounds.workingDirectory(round), mergingInto: rounds) {
                try remember(task, round: round, receipt)
            }
        } catch WorkspaceError.conflict { return nil } // Then it is done again. Any other failure can pass, and the work is kept.
        try? tasks.discard(id: task)
        return receipt
    }

    /// The same receipt beside the task's copy, for a merge that does not get as far as the mark.
    private func coverage(_ task: UUID) -> URL { tasks.stageDirectory(task).appendingPathComponent("supplements") }

    func pendingCoverage(_ task: UUID) throws -> FlowMergeReceipt {
        try receipt(at: coverage(task)) ?? FlowMergeReceipt(count: 0)
    }

    private func remember(_ task: UUID, round: UUID, _ receipt: FlowMergeReceipt) throws {
        let mark = mergeMark(task, round: round)
        try FileManager.default.createDirectory(at: mark.deletingLastPathComponent(), withIntermediateDirectories: true)
        try receipt.encoded().write(to: mark, options: .atomic)
    }

    /// Merges a finished task into the round copy (conflict-checked), then drops the task copy.
    @discardableResult
    public func mergeTask(_ task: UUID, round: UUID, supplements: Int = 0) throws -> [FileChange] {
        try mergeTask(task, round: round, receipt: FlowMergeReceipt(count: supplements))
    }

    @discardableResult
    func mergeTask(_ task: UUID, round: UUID, receipt: FlowMergeReceipt) throws -> [FileChange] {
        try rounds.requireNoWriteBack(round)
        try rounds.requireFinished(round)
        try receipt.encoded().write(to: coverage(task), options: .atomic)
        // Part of the merge: when it cannot be remembered, the files go back.
        let merged = try tasks.apply(id: task, original: rounds.workingDirectory(round), rebaseline: false, mergingInto: rounds) { _ in
            try remember(task, round: round, receipt)
        }
        if merged.isEmpty { try remember(task, round: round, receipt) }
        // The work is merged. A copy that cannot be removed now is cleared when the task needs a new one.
        try? tasks.discard(id: task)
        return merged
    }

    public func roundChanges(_ round: UUID) throws -> [FileChange] { try rounds.changes(id: round) }

    /// An absent or half-removed copy can still show the saved report for
    /// reopening. Writing and previewing still require the actual files.
    func changesForReview(_ round: FlowRound) throws -> [FileChange] {
        let directory = try rounds.checkedDirectory(round.id)
        guard let entry = try TransactionFiles().entry(at: directory) else { return round.changes }
        guard entry.kind == .directory else { throw WorkspaceError.unsafeFile(directory.path) }
        if hasWholeRound(round.id) { return try roundChanges(round.id) }
        guard round.status == .awaitingAcceptance else { throw WorkspaceError.missing(directory.path) }
        try rounds.requireIncompleteRound(round.id)
        return round.changes
    }

    public func preview(round: UUID, path: String) throws -> (before: String, after: String) {
        try rounds.preview(id: round, file: path)
    }

    /// Before work goes on in a round that waited for the owner. The project folder may already hold the round, when the
    /// app stopped before it could save that it was accepted. The next version then replaces that one.
    /// Without a whole copy it goes on from the project folder. False when that shows that the round's work is lost.
    public func reopenRound(_ round: UUID, original: String, reported: [FileChange]) throws -> Bool {
        try rounds.requireNoWriteBack(round)
        let folder = URL(fileURLWithPath: original)
        guard rounds.isComplete(round) else {
            // This low-level entry has neither a report digest nor an owner
            // decision. ProjectRoundReopening handles modification-only loss.
            guard !ReportedEdits.applies(to: reported) else { throw WorkspaceError.missing(rounds.workingDirectory(round).path) }
            _ = try roundFolder(round, original: original)
            return !lacks(reported, original: original)
        }
        let written = try rounds.looksWritten(id: round, original: folder, reported: reported)
        if try !unreported(round, reported).isEmpty {
            // Up to 0.7.0 the copy was removed in its place once the round was written. If that stopped half-way, the project
            // folder has what this copy lacks. Otherwise the files are missing because of a change nobody got to see.
            if written {
                _ = try roundFolder(round, original: original, fresh: true)
                return true
            }
            try rounds.restoreMissing(id: round, except: reported)
        }
        // A round is written as a whole. Where only some of it is there, that is not from here.
        if written { try rounds.rememberFound(id: round, original: folder) }
        return true
    }

    /// Changes in the round's copy that its report does not list. Which kind of edit it was only matters for a deletion.
    private func unreported(_ round: UUID, _ reported: [FileChange]) throws -> [FileChange] {
        try rounds.changes(id: round).filter { change in
            !reported.contains { $0.path == change.path && (change.kind != .deleted || $0.kind == .deleted) }
        }
    }

    /// Writes an accepted round into the project folder; refuses on conflicts. Files that are already there, because
    /// the app stopped before it could save that the round was accepted, are no conflict. The owner accepts what was
    /// `reported`, so nothing else is written. The copy stays until `dropRound`.
    public func acceptRound(_ round: UUID, original: String, reported: [FileChange]? = nil) throws {
        try acceptRound(round, original: original, reported: reported, review: nil)
    }

    func acceptRound(_ round: UUID, original: String, reported: [FileChange]?, review: DeletionReview?) throws {
        try rounds.requireNoWriteBack(round)
        let folder = URL(fileURLWithPath: original)
        if let reported {
            let others = try unreported(round, reported).map(\.path)
            guard others.isEmpty else { throw WorkspaceError.unreported(others) }
        }
        // Should saving the acceptance fail, the round is written all the same, whatever the owner does to the files next.
        try rounds.writeBack(id: round, original: folder, remembers: true, review: review)
    }

    /// Clears the copy of a round that was written and saved as accepted. What cannot be removed goes with the project.
    public func dropRound(_ round: UUID) { try? rounds.discard(id: round) }
}
