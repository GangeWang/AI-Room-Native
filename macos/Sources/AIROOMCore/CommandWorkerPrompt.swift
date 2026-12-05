import Foundation

/// The message a command room worker gets for one task. Workers do not see
/// the room's log: only the goal, their task, and how to work here.
public enum CommandWorkerPrompt {
    public static func task(_ task: CommandTask, goal: String, branch: String, member: String, persona: String,
                            usesTools: Bool, english: Bool) -> String {
        let goal = String(goal.prefix(1_500))
        let files = task.declaredFiles.joined(separator: english ? ", " : "、")
        var lines: [String] = []
        let persona = persona.trimmingCharacters(in: .whitespacesAndNewlines)
        if !persona.isEmpty { lines.append(persona) }
        if english {
            lines += [
                "You are \(member), doing one task in an AI Room command room. A commander gave you this task.",
                "The room's goal (for context): \(goal)",
                "Your task: \(task.instruction)",
                "Working folder: your current folder, a checkout on the branch \(branch). Change files only here.",
            ]
            if !files.isEmpty { lines.append("Files the commander expects you to change: \(files)") }
            if usesTools {
                lines += [
                    "Your tools (`worktree`):",
                    "- claim_files: claim a file before you change it (new files too). If another task holds it, change something else or stop and say so.",
                    "- commit: once a file is finished, call it with that file and a one or two sentence message. AI Room commits it alone.",
                    "Do not run git commit or other commands that change git yourself: they cannot work here. Changes you never claimed are not committed and are reported.",
                    "These two are your only AI Room tools. You do not report through a tool: your final answer goes to the commander.",
                ]
            } else {
                lines += [
                    "Change only the files listed above. AI Room commits them for you when you finish; any other change is not committed and is reported.",
                    "Begin your final answer with one sentence that says what you changed: it becomes the commit message. Your final answer goes to the commander; there are no AI Room tools to call.",
                ]
            }
            lines.append("Finish with a short report: what you did, and anything left or uncertain.")
        } else {
            lines += [
                "你是 \(member)，正在 AI Room 指揮室裡做一個任務，任務由指揮官派給你。",
                "這間指揮室的目標（背景參考）：\(goal)",
                "你的任務：\(task.instruction)",
                "工作資料夾：你目前所在的資料夾，是分支 \(branch) 的 checkout。只在這裡改檔。",
            ]
            if !files.isEmpty { lines.append("指揮官預計你會改的檔案：\(files)") }
            if usesTools {
                lines += [
                    "你的工具（`worktree`）：",
                    "- claim_files：改檔（包括新增檔案）之前先申請。被其他任務持有時，先改別的，或停下來說明。",
                    "- commit：一個檔案改完就呼叫，附上一兩句說明。AI Room 會單獨提交這個檔案。",
                    "不要自己執行 git commit 或其他會改動 git 的指令，在這裡不會成功。沒有申請就改的檔案不會被提交，而且會被回報。",
                    "你的 AI Room 工具只有這兩個。回報不用工具：你最後的回答會交給指揮官。",
                ]
            } else {
                lines += [
                    "只改上面列出的檔案。任務結束後 AI Room 會替你提交；其他改動不會被提交，而且會被回報。",
                    "最後的回答第一句請說明你改了什麼，它會成為 commit 說明。你最後的回答會交給指揮官；沒有要呼叫的 AI Room 工具。",
                ]
            }
            lines.append("最後簡短回報：做了什麼，還有什麼沒做完或不確定。")
        }
        return lines.joined(separator: "\n")
    }

    /// The commit message AI Room writes for a member without tools: the first
    /// line of its final answer ("" when there is none; the commit names the file then).
    public static func summaryLine(_ result: String) -> String {
        let line = result.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        return String(line.prefix(500))
    }
}
