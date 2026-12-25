import Foundation

/// A task request must end between requirements. The saved cursor advances to the end
/// of this batch only after its author returns successfully.
struct FlowPromptBatch {
    let text: String
    let end: Int

    static func next(_ task: FlowTask, from start: Int, limit: Int, reviewing: Bool = false,
                     render: (FlowTask, FlowRulingsInForce) -> String) throws -> FlowPromptBatch {
        let requirements = task.supplements, inForce = FlowRulingsInForce(task)
        guard (0...requirements.count).contains(start) else { throw NativeCLIError.invalidPrompt }
        if start == 0 || !reviewing {
            let all = render(task, inForce)
            if all.count <= limit { return FlowPromptBatch(text: all, end: requirements.count) }
        }
        // Prefer the original context. If needed, omit already delivered requirements first,
        // then summaries of dependencies. All batches work on the same copy.
        var part = task, rulings = inForce
        if !reviewing, task.supplementsSent != nil { part.supplementsSent = 0 }
        let note = requirements.isEmpty ? "" : reviewing
            ? "補充分批核對。本次核對下面列出的要求，其他批次另外核對。\n"
            : "補充分批送達。請處理這一批，保留先前成果，未列出的要求不代表已取消。\n"
        let firstEnd = start == requirements.count ? start : start + 1
        part.supplements = Array(requirements[start..<firstEnd])
        if note.count + render(part, rulings).count > limit { part.dependencies = [] }
        // Nobody can shorten a review for the member, so a long one gives way before the task stops for good. What the
        // owner asked for is never cut.
        let whole = part
        for length in [800, 400, 150] where note.count + render(part, rulings).count > limit {
            part = whole.abridged(to: length)
            rulings = inForce.abridged(to: length)
        }
        // Rulings add up over the reviews. Without the oldest one a settled matter can at worst come up once more.
        while note.count + render(part, rulings).count > limit, !rulings.settled.isEmpty { rulings.settled.removeFirst() }
        var low = firstEnd
        var high = requirements.count
        var best: FlowPromptBatch?
        while low <= high {
            let end = low + (high - low) / 2
            part.supplements = Array(requirements[start..<end])
            let text = note + render(part, rulings)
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

private extension FlowTask {
    /// The same task with what members wrote about it cut to the beginning of each part.
    func abridged(to length: Int) -> FlowTask {
        var short = self
        short.summary = summary.abridged(to: length * 4)
        short.findings = findings.abridged(to: length * 20)
        short.openFindings = openFindings.map { $0.abridged(to: length) }
        return short
    }
}

extension FlowFinding {
    /// Keeps the number, by which the author disputes it.
    func abridged(to length: Int) -> FlowFinding {
        var short = self
        short.request = request.abridged(to: length)
        short.location = location.abridged(to: 100)
        return short
    }
}

extension String {
    func abridged(to length: Int) -> String { count > length ? prefix(length) + "……（後略）" : self }
}
