import AIROOMCore
import AIROOMPresentation
import Foundation

/// Only a successful read has a count. An empty list on an error is for
/// rendering rows, never the list a user can approve.
package struct ProjectRoundFiles: Equatable {
    package let files: [FileChange]
    package let readError: String?
    package var count: Int? { readError == nil ? files.count : nil }

    package init(words: ProjectPresentation, read: () throws -> [FileChange]) {
        do {
            files = try read()
            readError = nil
        } catch {
            files = []
            readError = words.pick("無法讀取這一輪的變更清單。", "Could not read the changes for this round. ")
                + words.failure(error)
        }
    }
}

/// Transient project feedback. The saved plan, review, report and prompts are not translated here.
package struct ProjectPresentation: BilingualPresentation {
    package let language: InterfaceLanguage
    package init(language: InterfaceLanguage) { self.language = language }

    /// The first line stays visible in compact task rows. Keep the rest verbatim.
    package static func taskFailure(_ task: FlowTask) -> (summary: String, detail: String?) {
        let text = task.error ?? ""
        guard task.failedAt == .reviewing, let newline = text.firstIndex(where: \.isNewline) else {
            return (text, nil)
        }
        let detail = text[text.index(after: newline)...]
        return (String(text[..<newline]), detail.isEmpty ? nil : String(detail))
    }

    /// Why a task stopped: an unreadable review, or a failure in the app's own words.
    private func outcome(_ saved: String) -> String {
        ArchiveText.reviewFailed.matches(saved) ? ArchiveText.reviewFailed.text(in: language) : failure(saved)
    }

    /// The first line of a failed task, for compact rows.
    package func taskFailureSummary(_ task: FlowTask) -> String { outcome(Self.taskFailure(task).summary) }

    /// One side of a file comparison. Only the app's own placeholder is translated, never a file.
    package func preview(_ side: String) -> String {
        [FailureNote.previewMissing, .previewHidden].contains { $0.rawValue == side } ? failure(side) : side
    }

    /// The report and review notes of an older project hold the app's words until a run finishes.
    package func legacyReport(_ project: ProjectRecord) -> String {
        guard project.phase == .executing || project.phase == .failed else { return project.report }
        if ArchiveText.taskRunning.matches(project.report) { return ArchiveText.taskRunning.text(in: language) }
        if RuntimeNote.projectInterrupted.details(in: project.report) != nil { return failure(project.report) }
        guard let detail = ArchiveText.taskInterrupted.detail(in: project.report) else { return project.report }
        for saved in [InterfaceLanguage.zhTW, .english] {
            let end = ". " + ArchiveText.inspectCopy.text(in: saved)
            guard detail.hasSuffix(end) else { continue }
            return "\(ArchiveText.taskInterrupted.text(in: language)): \(failure(String(detail.dropLast(end.count)))). "
                + ArchiveText.inspectCopy.text(in: language)
        }
        return project.report
    }

    package func legacyReview(_ notes: String) -> String {
        if ArchiveText.reviewRunning.matches(notes) { return ArchiveText.reviewRunning.text(in: language) }
        guard let error = ArchiveText.reviewFailed.detail(in: notes) else { return notes }
        return "\(ArchiveText.reviewFailed.text(in: language)): \(failure(error))"
    }

    private var names: NamePresentation { NamePresentation(language: language) }
    private func text(_ key: String) -> String { LocalizedUI.text(key, language: language) }

    private func count(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US")))
    }

    package func report(_ result: ProjectReport) -> String {
        switch result {
        #if os(Windows)
        case .applyFailed(is ProjectCopiesInTrash), .locatingCopiesFailed(is ProjectCopiesInTrash):
            return pick("專案副本仍在 AI Room 回收區。請先到「設定」→「資料與備份」還原副本，再重試。",
                        "The project copy is still in AI Room Trash. Restore it in Settings → Data & Backup, then try again.")
        #endif
        case .missingFolder: return pick("請選擇存在的專案資料夾。", "Choose an existing project folder.")
        case .tooFewMembers: return pick("專案至少需要兩位已啟用的成員。", "A project requires at least two enabled members.")
        case .invalidMessage(let limit):
            return language == .english ? "Enter a message of 1 to \(count(limit)) characters."
                                        : "訊息需介於 1 至 \(count(limit)) 字。"
        case .paused(let detail): return pick("專案工作暫停: \(detail)", "Project paused: \(outcome(detail))")
        case .waitingForQuota(let members):
            if language == .english {
                let names = members.sorted().joined(separator: ", ")
                return "Project paused. Wait for quota to reset for \(names), then click Continue."
            }
            return "專案工作暫停：等 \(members.sorted().joined(separator: "、")) 的額度恢復，再按「接著做」。"
        case .unresolvedDisputes: return pick("請逐條裁定每一項異議。", "Resolve each dispute individually.")
        case .applyFailed(let error):
            return "\(text("拒絕寫入，請檢查差異及衝突")): \(failure(error))"
        case .revisionRequired: return pick("請寫下要修改什麼。", "Describe the changes you want.")
        case .ownerInputTooLong(let limit):
            return pick("最多可輸入 \(count(limit)) 字。請縮短後再送出。", "Use at most \(count(limit)) characters. Shorten the text and try again.")
        case .invalidTask(let limit):
            return language == .english ? "Enter a task of 1 to \(count(limit)) characters."
                                        : "請輸入 1 至 \(count(limit)) 字的任務內容。"
        case .invalidSupplement(let limit):
            return language == .english ? "Enter a task supplement of 1 to \(count(limit)) characters."
                                        : "請輸入 1 至 \(count(limit)) 字的任務補充。"
        case .openTasks: return pick("這一輪還有任務沒做，先做完再由你驗收。", "This round has unfinished tasks. They are done first, then you review it.")
        case .questionFailed(let detail): return pick("成員沒有回答：", "The member did not answer: ") + outcome(detail)
        case .planInRevision: return pick("負責人正在改方案，等新方案出來再安排。", "The lead is revising the plan. Wait for the new one.")
        case .noOpenRound: return pick("現在沒有進行中的輪次，沒辦法追加任務。", "No round is open, so no task can be added.")
        case .noTargetTask: return pick("這位成員目前沒有進行中或待開始的任務。", "This member has no active or pending tasks.")
        case .storageUnavailable: return text("目前無法儲存，已保留專案和副本。")
        #if os(Windows)
        case .acceptanceNotSaved(let lastRound):
            let message = pick("檔案已套用，但驗收紀錄尚未儲存。已保留副本，無須再次套用。",
                               "The files were applied, but the acceptance record was not saved. The copy was kept. No need to apply the files again.")
            if lastRound {
                return message + pick("排除儲存問題後，按「再寫一次總結」。儲存成功後才會請負責人撰寫。",
                                      " Fix the storage problem and click “Write the summary again”. The lead will be asked only after the record is saved.")
            }
            return message + pick("請先排除儲存問題，再繼續下一輪。", " Fix the storage problem before starting the next round.")
        #endif
        case .locatingCopiesFailed(let error):
            return "\(text("無法確認專案副本的位置，已保留專案")): \(failure(error))"
        case .savingDeletionFailed(let error):
            return "\(text("無法儲存專案變更，已保留副本")): \(failure(error))"
        case let .restoringDeletionFailed(copies, error):
            return "\(text("專案紀錄未能寫回磁碟，請勿結束 App。副本位置")): \(copies.path) · \(failure(error))"
        case .retainedPreparations(let files): return retainedFiles(files)
        case .movingCopiesFailed(let error):
            #if os(Windows)
            if let error = error as? RecycleFailure {
                return pick("已保留專案。", "The project was kept. ") + failure(error)
            }
            return pick("專案副本無法移到 AI Room 回收區，已保留專案。",
                        "The project copy could not be moved to AI Room Trash. The project was kept. ") + failure(error)
            #else
            return "\(text("專案副本沒有移到垃圾桶，專案保留")): \(failure(error))"
            #endif
        }
    }

    package func legacy(_ result: LegacyProjectReport) -> String {
        switch result {
        case .failure(let error): failure(error)
        case .cannotSelectLead: pick("目前階段無法選擇負責人。", "You cannot select a lead at this stage.")
        case .proposalUnconfirmed(let error): pick("方案尚未確認：\(failure(error))", "Plan not confirmed: \(failure(error))")
        case .approvalRequired: pick("必須先由負責人產生方案並經使用者確認。", "The lead must create a plan and you must approve it first.")
        case .invalidProject: text("請輸入專案名稱並選取存在的專案資料夾")
        case .taskRequired: text("請先填寫工作需求")
        case .codexRequired: text("目前只有 Codex 支援工作副本寫入")
        case .stagingFailed(let error): "\(text("無法建立安全工作副本")): \(failure(error))"
        case .proposalTooLong: pick("專案需求與核准方案合計過長，請縮短後重試。", "The requirements and approved plan are too long together. Shorten them and try again.")
        case .noChanges: text("請先完成任務以產生差異")
        case .reviewTooLong: text("變更內容過長，無法自動審查")
        case .applyFailed(let error): "\(text("拒絕寫入，請檢查差異及衝突")): \(failure(error))"
        }
    }

    package func progress(_ value: ProjectProgress) -> String {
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
    package func savedStage(_ label: String) -> String {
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
        if let title = argument("執行任務「", "」") { return "working on “\(names.task(title))”" }
        if let title = argument("複核「", "」") { return "reviewing “\(names.task(title))”" }
        if let title = argument("裁定「", "」的複核異議") { return "resolving a review dispute over “\(names.task(title))”" }
        return label
    }

    /// The reset estimate follows this sentence in the quota banner.
    package func stoppedAt(_ stage: String) -> String {
        guard language == .english else { return "停在：\(stage)。" }
        let value = savedStage(stage).trimmingCharacters(in: .whitespacesAndNewlines)
        let punctuated = value.last.map { ".!?…。！？".contains($0) } ?? false
        return "Stopped at: \(value)" + (punctuated ? " " : ". ")
    }

    package func savedQuotaMessage(_ message: String) -> String {
        guard language == .english, message == "最新的官方額度顯示已用完，沒有派新任務給 TA。" else { return message }
        return "The latest quota check showed no quota left. No new tasks were assigned to this member."
    }

    private func activity(_ task: ProjectTaskActivity) -> String {
        switch task {
        case let .working(member, title): pick("\(member) 正在做「\(title)」……", "\(member) is working on “\(names.task(title))”…")
        case let .fixing(member, title): pick("\(member) 正在修正「\(title)」……", "\(member) is fixing “\(names.task(title))”…")
        case let .reviewing(member, title): pick("\(member) 正在複核「\(title)」……", "\(member) is reviewing “\(names.task(title))”…")
        case let .ruling(lead, title): pick("負責人 \(lead) 正在裁定「\(title)」的複核異議……", "Lead \(lead) is resolving a review dispute over “\(names.task(title))”…")
        }
    }

    package func notification(_ notice: ProjectNotice) -> (title: String, body: String) {
        switch notice {
        case .planReady(let project): (pick("方案寫好了", "Plan ready"), project)
        case let .dispute(project, task): (pick("有複核異議等你裁定", "A review dispute needs your decision"), pick("\(project)：\(task)", "\(project): \(names.task(task))"))
        case let .awaitingAcceptance(project, round): (pick("專案等你驗收", "Ready for your acceptance review"), round.map { pick("\(project)：\($0)", "\(project): \(names.round($0))") } ?? project)
        case .completed(let project): (pick("專案完成", "Project complete"), project)
        case let .quotaExhausted(member, project):
            (pick("\(member) 的額度用完了", "\(member) ran out of quota"), pick("專案「\(project)」：TA 的工作先等著，不會自動重送。", "“\(project)” is waiting on this member. Their work will not be resubmitted automatically."))
        case let .quotaRecovered(member, project):
            (pick("\(member) 的額度應該恢復了", "\(member)’s quota should be available again"), pick("專案「\(project)」：按「接著做」繼續，不會自動重送。", "Click Continue to resume “\(project)”. Work will not be resubmitted automatically."))
        }
    }
}
