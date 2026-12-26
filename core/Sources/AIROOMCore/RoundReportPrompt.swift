import Foundation

/// The report always carries the owner's full instructions. Only background
/// supplied by the project or the members can be shortened to fit a call.
struct RoundReportPrompt {
    private let intro: String
    private let purpose: String
    private let notes: String
    private let background: [String]
    private let closing: String
    private let supplements: [String]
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
        let list = tasks.map { "- \($0.title)（\(names[$0.member] ?? $0.member.rawValue)，\($0.status == .done ? "完成" : "未完成")）：\(String($0.summary.prefix(1_200)))" }
        let acceptance = (flow.plan?.acceptance ?? []).map { "- \($0)" }.joined(separator: "\n")
        background = [persona, "專案驗收標準：\n\(acceptance)", "本輪任務：\n\(list.joined(separator: "\n"))",
                      "變更的檔案：\(ProjectFlowEngine.changeList(round.changes))"]
        let check = instructions.isEmpty && supplements.isEmpty ? "" :
            "請逐條核對使用者的要求，說明已做到、未做到或無法驗證的部分，並列出依據。"
        closing = "\(verify ? "請實際查看檔案核對成果。" : "")\(check)寫一份給使用者驗收的本輪報告，分成：本輪做了什麼、交付物、驗證情況（哪些已核對、哪些需要使用者親手試）、仍有的問題、下一輪建議。誠實，不要誇大。直接輸出報告正文（可用條列），不要 JSON。"
    }

    /// The host reserves space for withheld paths before each call. When the
    /// supplements alone require several calls, never split a requirement.
    func next(from start: Int, limit: Int) throws -> FlowPromptBatch {
        guard (0...count).contains(start) else { throw NativeCLIError.invalidPrompt }
        let remaining = supplements[start...]
        let page = "補充要求分批核對。本次只核對本批列出的補充要求，其他批次另有報告。"
        func render(_ info: [String], _ items: ArraySlice<String>) -> String {
            let marker = start > 0 || items.count < count ? page : ""
            return [intro, info[0], purpose, notes, marker, items.joined(separator: "\n"),
                    info[1], info[2], info[3], closing].filter { !$0.isEmpty }.joined(separator: "\n")
        }
        if start == 0 {
            let full = render(background, remaining)
            if full.count <= limit { return FlowPromptBatch(text: full, end: count) }
        }
        // Keep the largest context that permits a single call. If several
        // calls are unavoidable, keep enough context for a useful report.
        var split: FlowPromptBatch?
        for width in [3_000, 1_000, 200, 0] {
            let compact = background.map { text in
                text.count <= width ? text : String(text.prefix(width)) + "…（背景省略）"
            }
            let base = render(compact, remaining.prefix(0))
            var used = base.count
            var end = start
            while end < count, used + supplements[end].count + 1 <= limit {
                used += supplements[end].count + 1
                end += 1
            }
            if start == 0, end < count {
                // The marker is unnecessary if the entire list fits without it.
                let full = render(compact, remaining)
                if full.count <= limit { return FlowPromptBatch(text: full, end: count) }
            }
            if end == start && end < count { continue }
            let text = render(compact, supplements[start..<end])
            guard text.count <= limit else { continue }
            let result = FlowPromptBatch(text: text, end: end)
            if end == count { return result }
            if width <= 1_000 && split == nil { split = result }
        }
        if let split { return split }
        throw NativeCLIError.processFailed(FailureNote.projectPromptTooLong.text())
    }
}
