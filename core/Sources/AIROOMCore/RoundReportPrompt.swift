import Foundation

/// The report always carries the owner's full instructions. Only background
/// supplied by the project or the members can be shortened to fit a call.
struct RoundReportPrompt {
    private let intro: String
    private let purpose: String
    private let notes: String
    private let persona: String
    private let acceptance: String
    private let changes: String
    private let work: [(heading: String, summary: String)]
    private let closing: String
    private let supplements: [String]
    private let remainingLengths: [Int]
    var count: Int { supplements.count }

    init(_ round: FlowRound, flow: ProjectFlow, tasks: [FlowTask], checker: MemberID,
         names: [MemberID: String], verify: Bool, persona: String) {
        intro = "你是 \(names[checker] ?? checker.rawValue)，負責 AIROOM 專案「\(flow.title)」第 \(flow.currentRound + 1) 輪（\(round.title)）的匯總\(verify ? "與檢查" : "")。目前資料夾是這一輪整合後的副本，只讀查看，不要修改檔案。"
        purpose = "本輪目標：\(round.goal)"
        let instructions = [
            round.startNote.isEmpty ? nil : "開始這一輪時的附言：\(round.startNote)",
            round.userOpinion.isEmpty ? nil : "上次驗收的駁回意見：\(round.userOpinion)"
        ].compactMap { $0 }
        notes = instructions.joined(separator: "\n")
        supplements = tasks.enumerated().flatMap { index, task in
            task.supplements.enumerated().map { n, text in
                "- 任務 \(index + 1)「\(task.title)」補充要求 \(n + 1)：\(text)"
            }
        }
        // Each entry is followed by a newline. Count once, including CRLF,
        // rather than joining the entire unsent list at every batch boundary.
        var lengths = Array(repeating: 0, count: supplements.count + 1)
        for i in supplements.indices.reversed() {
            lengths[i] = lengths[i + 1] + (supplements[i] + "\n").count
        }
        remainingLengths = lengths
        work = tasks.map { task in
            let member = names[task.member] ?? task.member.rawValue
            let heading = "- \(task.title)（\(member)，\(task.status == .done ? "完成" : "未完成")）："
            return (heading, String(task.summary.prefix(1_200)))
        }
        self.persona = persona
        acceptance = "專案驗收標準：\n" + (flow.plan?.acceptance ?? []).map { "- \($0)" }.joined(separator: "\n")
        changes = "變更的檔案：" + ProjectFlowEngine.changeList(round.changes)
        let check = instructions.isEmpty && supplements.isEmpty ? "" :
            "請逐條核對使用者的要求，說明已做到、未做到或無法驗證的部分，並列出依據。"
        closing = "\(verify ? "請實際查看檔案核對成果。" : "")\(check)寫一份給使用者驗收的本輪報告，分成：本輪做了什麼、交付物、驗證情況（哪些已核對、哪些需要使用者親手試）、仍有的問題、下一輪建議。誠實，不要誇大。直接輸出報告正文（可用條列），不要 JSON。"
    }

    /// Headings are counted separately. Allocate short summaries first so
    /// longer ones can share the remaining space, keeping the original order.
    private func taskList(summaryBudget: Int) -> String {
        var lengths = work.map { $0.summary.count }
        var remaining = summaryBudget
        let shortestFirst = lengths.indices.sorted { lengths[$0] < lengths[$1] }
        for (rank, i) in shortestFirst.enumerated() {
            lengths[i] = min(lengths[i], remaining / (work.count - rank))
            remaining -= lengths[i]
        }
        return zip(work, lengths).map { task, length in
            if length == 0 { return task.heading }
            if length == task.summary.count { return task.heading + task.summary }
            return task.heading + task.summary.prefix(length - 1) + "…"
        }.joined(separator: "\n")
    }

    /// The host reserves space for withheld paths before each call. When the
    /// supplements alone require several calls, never split a requirement.
    func next(from start: Int, limit: Int) throws -> FlowPromptBatch {
        guard (0...count).contains(start), limit >= 0 else { throw NativeCLIError.invalidPrompt }
        let page = "補充要求分批核對。本次只核對本批列出的補充要求，其他批次另有報告。"
        let headings = work.map(\.heading).joined(separator: "\n")
        // Reserve a useful excerpt of every summary before spending the rest on
        // background. Whole owner requirements and all headings remain mandatory.
        let reserve = work.reduce(0) { $0 + min(200, $1.summary.count) }
        let preferred = max(0, limit - reserve)
        var split: FlowPromptBatch?
        var splitEnd = start
        for width in [Int.max, 3_000, 1_000, 200, 0] {
            func compact(_ text: String) -> String {
                if width == 0 { return "" }
                return text.count <= width ? text : String(text.prefix(width)) + "…（背景省略）"
            }
            let identity = compact(persona), criteria = compact(acceptance), files = compact(changes)
            func render(_ items: ArraySlice<String>, _ list: String) -> String {
                let marker = start > 0 || items.count < count ? page : ""
                return [intro, identity, purpose, notes, marker, items.joined(separator: "\n"),
                        criteria, "本輪任務：\n" + list, files, closing].filter { !$0.isEmpty }.joined(separator: "\n")
            }
            let base = render([], headings).count
            // An unsplit first request needs no marker. Never add a call just
            // for the summary allowance once all other background is gone.
            let markerCost = start == 0 && count > 0 ? page.count + 1 : 0
            let whole = base + remainingLengths[start] - markerCost
            var end = count
            if whole > (width == 0 ? limit : preferred) {
                guard width <= 1_000, split == nil, start < count else { continue }
                // Keep the original batch size even when reserving excerpts.
                // Tighten the background for these same items before cutting summaries.
                if splitEnd == start {
                    while splitEnd < count && base + remainingLengths[start] - remainingLengths[splitEnd + 1] <= limit {
                        splitEnd += 1
                    }
                }
                guard splitEnd > start else { continue }
                end = splitEnd
            }
            let items = supplements[start..<end]
            let required = render(items, headings).count
            guard required <= (width == 0 ? limit : preferred) else { continue }
            let text = render(items, taskList(summaryBudget: limit - required))
            guard text.count <= limit else { continue }
            let result = FlowPromptBatch(text: text, end: end)
            if end == count { return result }
            split = result
        }
        if let split { return split }
        throw NativeCLIError.processFailed(FailureNote.projectPromptTooLong.text())
    }
}
