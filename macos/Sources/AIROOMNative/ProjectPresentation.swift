import AIROOMCore
import AIROOMPresentation
import Foundation

/// Transient project feedback. The saved plan, review, report and prompts are not translated here.
struct ProjectPresentation {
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
        case .missingFolder: return "請選擇存在的專案資料夾。"
        case .tooFewMembers: return "專案至少需要兩位已啟用的成員。"
        case .invalidMessage(let limit):
            return language == .english ? "Enter a message of 1 to \(count(limit)) characters."
                                        : "訊息需介於 1 至 \(count(limit)) 字。"
        case .paused(let detail): return "專案工作暫停: \(detail)"
        case .waitingForQuota(let members):
            return "專案工作暫停：等 \(members.sorted().joined(separator: "、")) 的額度恢復，再按「接著做」。"
        case .unresolvedDisputes: return "請逐條裁定每一項異議。"
        case .applyFailed(let error):
            return "\(text("拒絕寫入，請檢查差異及衝突")): \(error.localizedDescription)"
        case .revisionRequired: return "請寫下要修改什麼。"
        case .invalidTask(let limit):
            return language == .english ? "Enter a task of 1 to \(count(limit)) characters."
                                        : "請輸入 1 至 \(count(limit)) 字的任務內容。"
        case .invalidSupplement(let limit):
            return language == .english ? "Enter a task supplement of 1 to \(count(limit)) characters."
                                        : "請輸入 1 至 \(count(limit)) 字的任務補充。"
        case .noTargetTask: return "這位成員目前沒有進行中或待開始的任務。"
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
        case .cannotSelectLead: "目前階段無法選擇負責人。"
        case .proposalUnconfirmed(let error): "方案尚未確認：\(error.localizedDescription)"
        case .approvalRequired: "必須先由負責人產生方案並經使用者確認。"
        case .invalidProject: text("請輸入專案名稱並選取存在的專案資料夾")
        case .taskRequired: text("請先填寫工作需求")
        case .codexRequired: text("目前只有 Codex 支援工作副本寫入")
        case .stagingFailed(let error): "\(text("無法建立安全工作副本")): \(error.localizedDescription)"
        case .proposalTooLong: "專案需求與核准方案合計過長，請縮短後重試。"
        case .noChanges: text("請先完成任務以產生差異")
        case .reviewTooLong: text("變更內容過長，無法自動審查")
        case .applyFailed(let error): "\(text("拒絕寫入，請檢查差異及衝突")): \(error.localizedDescription)"
        }
    }

    static func progress(_ value: ProjectProgress) -> String {
        switch value {
        case .stage(let stage): stage.quotaLabel
        case .tasks(let tasks): tasks.values.map(activity).sorted().joined(separator: "\n")
        }
    }

    private static func activity(_ task: ProjectTaskActivity) -> String {
        switch task {
        case let .working(member, title): "\(member) 正在做「\(title)」……"
        case let .fixing(member, title): "\(member) 正在修正「\(title)」……"
        case let .reviewing(member, title): "\(member) 正在複核「\(title)」……"
        case let .ruling(lead, title): "負責人 \(lead) 正在裁定「\(title)」的複核異議……"
        }
    }

    static func notification(_ notice: ProjectNotice) -> (title: String, body: String) {
        switch notice {
        case .planReady(let project): ("方案寫好了", project)
        case let .dispute(project, task): ("有複核異議等你裁定", "\(project)：\(task)")
        case let .awaitingAcceptance(project, round): ("專案等你驗收", round.map { "\(project)：\($0)" } ?? project)
        case .completed(let project): ("專案完成", project)
        case let .quotaExhausted(member, project):
            ("\(member) 的額度用完了", "專案「\(project)」：TA 的工作先等著，不會自動重送。")
        case let .quotaRecovered(member, project):
            ("\(member) 的額度應該恢復了", "專案「\(project)」：按「接著做」繼續，不會自動重送。")
        }
    }
}
