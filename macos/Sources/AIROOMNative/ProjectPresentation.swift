import AIROOMCore
import AIROOMPresentation
import Foundation

/// Transient project feedback. The saved plan, review, report and prompts are not translated here.
struct ProjectPresentation: BilingualPresentation {
    let language: InterfaceLanguage

    /// The first line stays visible in compact task rows. Keep the rest verbatim.
    static func taskFailure(_ task: FlowTask) -> (summary: String, detail: String?) {
        let text = task.error ?? ""
        guard task.failedAt == .reviewing, let newline = text.firstIndex(where: \.isNewline) else {
            return (text, nil)
        }
        let detail = text[text.index(after: newline)...]
        return (String(text[..<newline]), detail.isEmpty ? nil : String(detail))
    }

    private func text(_ key: String) -> String { LocalizedUI.text(key, language: language) }

    private func count(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US")))
    }

    func report(_ result: ProjectReport) -> String {
        switch result {
        case .missingFolder: return pick("請選擇存在的專案資料夾。", "Choose an existing project folder.")
        case .tooFewMembers: return pick("專案至少需要兩位已啟用的成員。", "A project requires at least two enabled members.")
        case .invalidMessage(let limit):
            return language == .english ? "Enter a message of 1 to \(count(limit)) characters."
                                        : "訊息需介於 1 至 \(count(limit)) 字。"
        case .paused(let detail): return pick("專案工作暫停: \(detail)", "Project paused: \(detail)")
        case .waitingForQuota(let members):
            if language == .english {
                let names = members.sorted().joined(separator: ", ")
                return "Project paused. Wait for quota to reset for \(names), then click Continue."
            }
            return "專案工作暫停：等 \(members.sorted().joined(separator: "、")) 的額度恢復，再按「接著做」。"
        case .unresolvedDisputes: return pick("請逐條裁定每一項異議。", "Resolve each dispute individually.")
        case .applyFailed(let error):
            return "\(text("拒絕寫入，請檢查差異及衝突")): \(error.localizedDescription)"
        case .revisionRequired: return pick("請寫下要修改什麼。", "Describe the changes you want.")
        case .invalidTask(let limit):
            return language == .english ? "Enter a task of 1 to \(count(limit)) characters."
                                        : "請輸入 1 至 \(count(limit)) 字的任務內容。"
        case .invalidSupplement(let limit):
            return language == .english ? "Enter a task supplement of 1 to \(count(limit)) characters."
                                        : "請輸入 1 至 \(count(limit)) 字的任務補充。"
        case .noTargetTask: return pick("這位成員目前沒有進行中或待開始的任務。", "This member has no active or pending tasks.")
        case .storageUnavailable: return text("目前無法儲存，已保留專案和副本。")
        case .locatingCopiesFailed(let error):
            return "\(text("無法確認專案副本的位置，已保留專案")): \(error.localizedDescription)"
        case .savingDeletionFailed(let error):
            return "\(text("無法儲存專案變更，已保留副本")): \(error.localizedDescription)"
        case let .restoringDeletionFailed(copies, error):
            return "\(text("專案紀錄未能寫回磁碟，請勿結束 App。副本位置")): \(copies.path) · \(error.localizedDescription)"
        case .movingCopiesFailed(let error):
            return "\(text("專案副本沒有移到垃圾桶，專案保留")): \(error.localizedDescription)"
        }
    }

    func legacy(_ result: LegacyProjectReport) -> String {
        switch result {
        case .failure(let error): error.localizedDescription
        case .cannotSelectLead: pick("目前階段無法選擇負責人。", "You cannot select a lead at this stage.")
        case .proposalUnconfirmed(let error): pick("方案尚未確認：\(error.localizedDescription)", "Plan not confirmed: \(error.localizedDescription)")
        case .approvalRequired: pick("必須先由負責人產生方案並經使用者確認。", "The lead must create a plan and you must approve it first.")
        case .invalidProject: text("請輸入專案名稱並選取存在的專案資料夾")
        case .taskRequired: text("請先填寫工作需求")
        case .codexRequired: text("目前只有 Codex 支援工作副本寫入")
        case .stagingFailed(let error): "\(text("無法建立安全工作副本")): \(error.localizedDescription)"
        case .proposalTooLong: pick("專案需求與核准方案合計過長，請縮短後重試。", "The requirements and approved plan are too long together. Shorten them and try again.")
        case .noChanges: text("請先完成任務以產生差異")
        case .reviewTooLong: text("變更內容過長，無法自動審查")
        case .applyFailed(let error): "\(text("拒絕寫入，請檢查差異及衝突")): \(error.localizedDescription)"
        }
    }

    func progress(_ value: ProjectProgress) -> String {
        switch value {
        case .stage(let stage): stageText(stage)
        case .tasks(let tasks): tasks.values.map(activity).sorted().joined(separator: "\n")
        }
    }

    /// Persisted quota records use ProjectStage.quotaLabel independently of this view.
    private func stageText(_ stage: ProjectStage) -> String {
        switch stage {
        case .planning(let lead): pick("\(lead) 正在寫方案……", "\(lead) is drafting the plan…")
        case .runningRound(let number): pick("第 \(number) 輪執行中……", "Running round \(number)…")
        case .pauseRequested:
            pick("目前的任務做完後就暫停，不再派新任務。", "Pausing after current tasks finish. No new tasks will start.")
        case .reporting(let lead): pick("\(lead) 正在整理本輪報告……", "\(lead) is preparing the round report…")
        case .summarizing(let lead): pick("\(lead) 正在寫整段工作總結……", "\(lead) is summarizing the project…")
        case .answering(let member): pick("\(member) 正在回答……", "\(member) is answering…")
        }
    }

    /// Older quota waits contain display text. Only parse the exact formats written by Core.
    /// Known prefixes and suffixes surround a verbatim member or task name.
    func savedStage(_ label: String) -> String {
        guard language == .english else { return label }
        if label == "派新任務前" { return "before assigning new tasks" }
        if label == "專案工作" { return "project work" }
        if label == ProjectStage.pauseRequested.quotaLabel { return stageText(.pauseRequested) }
        func argument(_ prefix: String, _ suffix: String) -> String? {
            guard label.hasPrefix(prefix), label.hasSuffix(suffix),
                  label.count >= prefix.count + suffix.count else { return nil }
            return String(label.dropFirst(prefix.count).dropLast(suffix.count))
        }
        if let n = argument("第 ", " 輪執行中……"), let number = Int(n), String(number) == n {
            return stageText(.runningRound(number))
        }
        if let name = argument("", " 正在寫方案……") { return stageText(.planning(lead: name)) }
        if let name = argument("", " 正在整理本輪報告……") { return stageText(.reporting(lead: name)) }
        if let name = argument("", " 正在寫整段工作總結……") { return stageText(.summarizing(lead: name)) }
        if let name = argument("", " 正在回答……") { return stageText(.answering(member: name)) }
        if let title = argument("執行任務「", "」") { return "working on “\(title)”" }
        if let title = argument("複核「", "」") { return "reviewing “\(title)”" }
        if let title = argument("裁定「", "」的複核異議") { return "resolving a review dispute over “\(title)”" }
        return label
    }

    /// The reset estimate follows this sentence in the quota banner.
    func stoppedAt(_ stage: String) -> String {
        guard language == .english else { return "停在：\(stage)。" }
        let value = savedStage(stage).trimmingCharacters(in: .whitespacesAndNewlines)
        let punctuated = value.last.map { ".!?…。！？".contains($0) } ?? false
        return "Stopped at: \(value)" + (punctuated ? " " : ". ")
    }

    func savedQuotaMessage(_ message: String) -> String {
        guard language == .english, message == "最新的官方額度顯示已用完，沒有派新任務給 TA。" else { return message }
        return "The latest quota check showed no quota left. No new tasks were assigned to this member."
    }

    private func activity(_ task: ProjectTaskActivity) -> String {
        switch task {
        case let .working(member, title): pick("\(member) 正在做「\(title)」……", "\(member) is working on “\(title)”…")
        case let .fixing(member, title): pick("\(member) 正在修正「\(title)」……", "\(member) is fixing “\(title)”…")
        case let .reviewing(member, title): pick("\(member) 正在複核「\(title)」……", "\(member) is reviewing “\(title)”…")
        case let .ruling(lead, title): pick("負責人 \(lead) 正在裁定「\(title)」的複核異議……", "Lead \(lead) is resolving a review dispute over “\(title)”…")
        }
    }

    func notification(_ notice: ProjectNotice) -> (title: String, body: String) {
        switch notice {
        case .planReady(let project): (pick("方案寫好了", "Plan ready"), project)
        case let .dispute(project, task): (pick("有複核異議等你裁定", "A review dispute needs your decision"), pick("\(project)：\(task)", "\(project): \(task)"))
        case let .awaitingAcceptance(project, round): (pick("專案等你驗收", "Ready for your acceptance review"), round.map { pick("\(project)：\($0)", "\(project): \($0)") } ?? project)
        case .completed(let project): (pick("專案完成", "Project complete"), project)
        case let .quotaExhausted(member, project):
            (pick("\(member) 的額度用完了", "\(member) ran out of quota"), pick("專案「\(project)」：TA 的工作先等著，不會自動重送。", "“\(project)” is waiting on this member. Their work will not be resubmitted automatically."))
        case let .quotaRecovered(member, project):
            (pick("\(member) 的額度應該恢復了", "\(member)’s quota should be available again"), pick("專案「\(project)」：按「接著做」繼續，不會自動重送。", "Click Continue to resume “\(project)”. Work will not be resubmitted automatically."))
        }
    }
}
