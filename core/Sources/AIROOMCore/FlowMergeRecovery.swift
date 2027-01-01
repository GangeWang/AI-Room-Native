import Foundation

/// Reconcile interrupted private task merges before scheduling the round.
struct FlowMergeRecovery {
    let workspace: ProjectWorkspace
    let round: FlowRound

    /// A fix or a review resumes on its copy. Other work starts over.
    static func resume(_ task: inout FlowTask, in workspace: ProjectWorkspace?) {
        let step = task.status == .failed ? task.failedAt : task.status
        if let step, (step == .fixing || step == .reviewing), workspace?.existingTaskFolder(task.id) != nil {
            task.status = step
        } else {
            task.status = .pending
        }
        task.failedAt = nil
    }

    /// A follow-up may itself have merged before a second save failure.
    /// Walk the updated plan so its receipt is checked too. Return only the
    /// interruptions that can be cleared once the plan is durable.
    func restore(_ plan: inout FlowPlan, whole: Bool) throws -> [InterruptedTaskMerge] {
        var ready: [InterruptedTaskMerge] = []
        var position = 0
        while position < plan.tasks.count {
            defer { position += 1 }
            let task = plan.tasks[position]
            guard task.roundKey == round.key, task.status != .done else { continue }
            do {
                if whole, let receipt = try workspace.mergeReceipt(task.id, round: round.id) {
                    receipt.apply(to: &plan, at: position)
                } else if task.status == .running {
                    Self.resume(&plan.tasks[position], in: workspace)
                }
            } catch WorkspaceError.exceedsLimit where task.status != .disputed {
                let covered = try workspace.pendingCoverage(task.id).covered(in: task)
                let merge = try workspace.tasks.unwindInterruptedMerge(task.id, round: workspace.rounds, roundID: round.id)
                if task.status == .pending || task.status == .failed,
                   let saved = merge.afterBackup(matching: task.retryOnCurrentRound) {
                    ready.append(saved)
                    continue
                }
                let hasNewInput = covered < task.supplements.count && task.status != .failed
                // Keep the retired marker until new input arrives. A second Continue must not
                // spend another request repeating the same oversized task.
                if hasNewInput { ready.append(merge) }
                else if let pending = merge.awaitingSupplement { ready.append(pending) }
                plan.tasks[position].supplementsSent = covered
                plan.tasks[position].status = hasNewInput ? .fixing : .failed
                plan.tasks[position].failedAt = hasNewInput ? nil : .fixing
                plan.tasks[position].error = hasNewInput ? nil : FailureNote.roundTooLarge.text()
            }
        }
        return ready
    }
}
