import Foundation

/// One task of a project round: the member's work, the 深入複核 review and fixes, the
/// author's disputes (ruled by the lead when the lead can), then the merge into the round copy.
@MainActor
final class FlowTaskRunner: ProjectFlowRecords {
    /// The reviewer reply belongs to the task, not the shared pause message.
    struct UnreadableReview: Error {
        let reply: String
    }

    let state: any SavedStateHolding
    private let context: ProjectFlowContext

    /// Disputed tasks the lead is ruling on right now (task → lead); the owner's card waits.
    private(set) var leadRulings: [UUID: MemberID] = [:] { didSet { onLeadRulingsChange?(leadRulings) } }
    var onLeadRulingsChange: (([UUID: MemberID]) -> Void)?

    init(context: ProjectFlowContext) {
        self.state = context.state
        self.context = context
    }

    private var quotaWaits: any FlowQuotaWaiting { context.services.quotaWaits }

    /// One task: work → (深入複核) review → fix …, then merge into the round copy.
    /// Starts from where the task stands, so a ruled dispute or a failed fix resumes on its copy.
    func run(_ id: UUID, taskID: UUID, round: FlowRound, workspace: ProjectWorkspace) async throws {
        guard let index = flowIndex(id), let lead = archive.projectFlows[index].lead, let start = task(id, taskID) else { return }
        let members = archive.projectFlows[index].members
        let level = archive.projectFlows[index].reviewLevel
        let folder: URL
        var needsWork = true
        if start.status != .pending, let existing = workspace.existingTaskFolder(taskID) {
            folder = existing
            needsWork = start.status != .reviewing
            // Saved by a version that did not count them: rather tell the member twice than not at all.
            if start.supplementsSent == nil { updateTask(id, taskID) { $0.supplementsSent = 0 } }
        } else {
            folder = try workspace.taskFolder(taskID, round: round.id)
            // A new start: what was found in an earlier copy says nothing about this one.
            updateTask(id, taskID) {
                $0.status = .running; $0.supplementsSent = nil
                // A later merge on this new copy can never be the backed-up one.
                if $0.retryOnCurrentRound != nil { $0.retryOnCurrentRound = Data() }
                $0.returns = 0; $0.findings = ""; $0.openFindings = []; $0.disputes = []
            }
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
                let name = memberName(current.member)
                context.setActivity(taskID, current.status == .fixing && current.unsentSupplements.isEmpty ? .fixing(member: name, task: current.title)
                                                                      : .working(member: name, task: current.title))
                let names = memberNames, owner = archive.settings.ownerName
                let profile = MemberPersona.workPersona(for: current.member, in: archive)
                var delivered = min(current.supplements.count, max(0, current.supplementsSent ?? 0))
                let reply = try await context.call(id, agent: current.member, folder: folder.path, access: .stagedWrite,
                                                   stage: "執行任務「\(current.title)」") { space in
                    let batch = try FlowPromptBatch.next(current, from: delivered, limit: space) { part, rulings in
                        ProjectFlowEngine.taskPrompt(part, rulings: rulings, flow: flow, round: round, names: names,
                                                     ownerName: owner, profile: profile)
                    }
                    delivered = batch.end
                    return batch.text
                }
                let parsed = level == .deep && current.status == .fixing
                    ? ProjectFlowEngine.parseDisputes(reply, open: current.openFindings, ruled: current.rulings)
                    : (summary: reply, disputes: [])
                updateTask(id, taskID) {
                    $0.summary = parsed.summary; $0.changes = workspace.taskChanges(taskID)
                    $0.supplementsSent = delivered
                    // Nothing is left to fix in this copy. Should the merge fail, the task starts on a new one.
                    $0.status = .running
                }
                if !parsed.disputes.isEmpty {
                    // The copy waits as it is. With three or more members the lead (neither author
                    // nor reviewer) rules first; what the lead can't settle goes to the owner.
                    updateTask(id, taskID) { $0.status = .disputed; $0.disputes = parsed.disputes }
                    if await leadRules(id, taskID: taskID, round: round, folder: folder),
                       let ruled = task(id, taskID), ruled.status != .disputed {
                        needsWork = ruled.status == .fixing
                        continue
                    }
                    context.services.notify(.dispute(project: flow.title, task: current.title))
                    return
                }
            }
            needsWork = true
            if goesOnWithSupplements(id, taskID) { continue }
            // 深入複核: another member checks each task; up to two returns.
            guard level == .deep, let checked = task(id, taskID) else { break }
            let reviewer = ProjectFlowEngine.reviewer(for: checked, lead: lead, members: members,
                                                      assigned: flow.plan?.tasks ?? [], unavailable: quotaWaits.unavailableMembers(id))
            updateTask(id, taskID) { $0.status = .reviewing; $0.reviewer = reviewer }
            if quotaWaits.unavailableMembers(id).contains(reviewer) { return }
            context.setActivity(taskID, .reviewing(member: memberName(reviewer), task: checked.title))
            let review = try await reviewTask(id, checked, reviewer: reviewer, folder: folder,
                                              round: flow.plan?.rounds.first { $0.id == round.id } ?? round)
            // Fail while still reviewing so Continue reuses the task copy.
            // Even at the return limit, an unreadable reply is not a decision.
            guard review.verdict != .unreadable else {
                throw UnreadableReview(reply: review.summary)
            }
            if review.pass || checked.returns >= ProjectFlowEngine.maxReturns {
                updateTask(id, taskID) { $0.findings = review.pass ? "" : review.text; $0.openFindings = review.pass ? [] : review.findings }
                if goesOnWithSupplements(id, taskID) { continue }
                break
            }
            updateTask(id, taskID) { $0.status = .fixing; $0.findings = review.text; $0.openFindings = review.findings; $0.returns += 1 }
        }
        do {
            guard let finished = task(id, taskID) else { return }
            try workspace.mergeTask(taskID, round: round.id, receipt: FlowMergeReceipt(task: finished))
        } catch WorkspaceError.exceedsLimit {
            // Let the owner narrow this task on its existing copy. A retry
            // must not silently discard the changes that could not be merged.
            let message = FailureNote.roundTooLarge.text()
            updateTask(id, taskID) { $0.status = .failed; $0.failedAt = .fixing; $0.error = message }
            throw NativeCLIError.processFailed(message)
        } catch WorkspaceError.conflict(let files) {
            // Another task in this round changed the same file. 繼續 redoes this one on the latest copy.
            let message = FailureNote.taskConflict.text(files.prefix(5).joined(separator: "、"))
            updateTask(id, taskID) { $0.status = .failed; $0.failedAt = nil; $0.error = message }
            throw NativeCLIError.processFailed(message)
        }
        updateTask(id, taskID) { $0.status = .done; $0.retryOnCurrentRound = nil }
    }

    /// A pass on a partial list cannot approve the task. On the first rejection or unreadable
    /// response, use the ordinary fix/retry path and review the resulting copy from the start.
    private func reviewTask(_ id: UUID, _ task: FlowTask, reviewer: MemberID, folder: URL,
                            round: FlowRound) async throws -> FlowReview {
        let names = memberNames, owner = archive.settings.ownerName
        let persona = MemberPersona.workPersona(for: reviewer, in: archive)
        var offset = 0
        var unresolved: FlowReview?
        while true {
            let reply = try await context.call(id, agent: reviewer, folder: folder.path, access: .readFiles,
                                               stage: "複核「\(task.title)」") { space in
                let batch = try FlowPromptBatch.next(task, from: offset, limit: space, reviewing: true) { part, rulings in
                    ProjectFlowEngine.taskReviewPrompt(part, rulings: rulings, reviewer: reviewer, names: names,
                                                       ownerName: owner, round: round, persona: persona)
                }
                offset = batch.end
                return batch.text
            }
            let review = ProjectFlowEngine.parseReview(reply)
            if review.verdict == .unreadable { return review }
            if !review.pass {
                if task.returns < ProjectFlowEngine.maxReturns { return review }
                // At the return limit we keep the findings and merge, so we still have to
                // check every remaining batch. Finding IDs start again at f1 in each reply.
                if var previous = unresolved {
                    for finding in review.findings { previous.findings.add(finding) }
                    previous.summary += "\n" + review.summary
                    unresolved = previous
                } else {
                    unresolved = review
                }
            }
            if offset == task.supplements.count { return unresolved ?? review }
        }
    }

    /// The owner can add requirements during any call. What the member was not told yet goes to them, in the same copy,
    /// before the work is reviewed or merged. Only successfully delivered batches advance the cursor.
    private func goesOnWithSupplements(_ id: UUID, _ taskID: UUID) -> Bool {
        guard task(id, taskID)?.unsentSupplements.isEmpty == false else { return false }
        updateTask(id, taskID) { $0.status = .fixing }
        return true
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
            handBack(SystemNote.leadOutOfQuota.text(memberName(lead))); return false
        }
        leadRulings[taskID] = lead
        defer { leadRulings[taskID] = nil }
        context.setActivity(taskID, .ruling(lead: memberName(lead), task: current.title))
        let reply: String
        do {
            reply = try await context.call(id, agent: lead,
                prompt: ProjectFlowEngine.adjudicationPrompt(current, lead: lead, names: memberNames, ownerName: archive.settings.ownerName,
                                                            round: archive.projectFlows[index].plan?.rounds.first { $0.id == round.id } ?? round,
                                                            persona: MemberPersona.workPersona(for: lead, in: archive)),
                folder: folder.path, access: .readFiles, stage: "裁定「\(current.title)」的複核異議", requireComplete: true)
        } catch {
            handBack(SystemNote.leadUnfinished.text(memberName(lead), error.localizedDescription)); return false
        }
        // The owner may have ruled meanwhile; the lead's answer then no longer applies.
        guard let latest = task(id, taskID), latest.status == .disputed, latest.disputes == current.disputes else { return false }
        guard let rulings = ProjectFlowEngine.parseAdjudication(reply, disputes: current.disputes) else {
            handBack(SystemNote.leadUnreadable.text(memberName(lead))); return false
        }
        if rulings.contains(where: { $0.verdict == nil }) {
            // Upstream hands the whole set to the owner when any one is unsure; the lead's view stays as a note.
            updateTask(id, taskID) { task in
                for d in task.disputes.indices {
                    guard let r = rulings.first(where: { $0.findingID == task.disputes[d].findingID }) else { continue }
                    let view = r.verdict == .author ? SystemNote.leadForAuthor : r.verdict == .review ? .leadForReview : .leadUnsure
                    task.disputes[d].leadNote = view.text(memberName(lead), r.reason)
                }
            }
            return false
        }
        var ruled = latest
        ProjectFlowEngine.applyRulings(&ruled, verdicts: Dictionary(uniqueKeysWithValues: rulings.compactMap { r in r.verdict.map { (r.findingID, $0) } }),
                                       judge: lead, notes: Dictionary(uniqueKeysWithValues: rulings.map { ($0.findingID, $0.reason) }))
        guard ruled.status != .disputed else { return false }
        addRecord(id, from: lead, ProjectFlowEngine.rulingCard(ruled, rulings: Array(ruled.rulings.dropFirst(latest.rulings.count)), names: memberNames))
        updateTask(id, taskID) { $0 = ruled }
        return true
    }
}
