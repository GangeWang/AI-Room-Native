import Foundation

/// A task request must end between requirements. The saved cursor advances to the end
/// of this batch only after its author returns successfully.
struct FlowPromptBatch {
    let text: String
    let end: Int

    static func next(_ task: FlowTask, from start: Int, limit: Int, reviewing: Bool = false,
                     render: (FlowTask) -> String) throws -> FlowPromptBatch {
        let requirements = task.supplements
        guard (0...requirements.count).contains(start) else { throw NativeCLIError.invalidPrompt }
        if start == 0 || !reviewing {
            let all = render(task)
            if all.count <= limit { return FlowPromptBatch(text: all, end: requirements.count) }
        }
        // Prefer the original context. If needed, omit already delivered requirements first,
        // then summaries of dependencies. All batches work on the same copy.
        var part = task
        if !reviewing, task.supplementsSent != nil { part.supplementsSent = 0 }
        let note = requirements.isEmpty ? "" : reviewing
            ? "補充分批核對。本次核對下面列出的要求，其他批次另外核對。\n"
            : "補充分批送達。請處理這一批，保留先前成果，未列出的要求不代表已取消。\n"
        let firstEnd = start == requirements.count ? start : start + 1
        part.supplements = Array(requirements[start..<firstEnd])
        if note.count + render(part).count > limit { part.dependencies = [] }
        var low = firstEnd
        var high = requirements.count
        var best: FlowPromptBatch?
        while low <= high {
            let end = low + (high - low) / 2
            part.supplements = Array(requirements[start..<end])
            let text = note + render(part)
            if text.count <= limit {
                best = FlowPromptBatch(text: text, end: end)
                low = end + 1
            } else {
                high = end - 1
            }
        }
        guard let best else { throw NativeCLIError.processFailed(FailureNote.projectPromptTooLong.text()) }
        return best
    }
}
