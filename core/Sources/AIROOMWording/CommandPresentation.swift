import AIROOMCore
import Foundation

extension CommandNotice: BilingualPresentation {
    private func name(_ room: String) -> String { NamePresentation(language: language).commandRoom(room) }

    package var message: (title: String, body: String) {
        let english = language == .english
        switch kind {
        case .approvalRequired(let path):
            return (english ? "A command room needs your approval" : "指揮室有一張核准卡", path)
        case .commanderStopped(let room):
            return (english ? "The commander stopped" : "指揮官停下來了", name(room))
        case .resumeFailed(let detail):
            return (english ? "The commander could not continue" : "指揮官無法繼續", failure(detail))
        case .budgetExhausted(let room):
            return (english ? "The command room's budget is used up" : "指揮室預算用完了", name(room))
        case .question(let question):
            return (english ? "The commander has a question" : "指揮官有問題要問你", question)
        case .reportedDone(let room):
            return (english ? "The command room reports done" : "指揮室回報完成", name(room))
        case .paused(let error):
            return (english ? "The command room paused" : "指揮室暫停了", failure(error))
        case .unclaimedFiles(let files):
            return (english ? "A member changed files it did not claim" : "有成員改了沒申請的檔案",
                    files.joined(separator: english ? ", " : "、"))
        case let .handedBack(branch, url):
            return (english ? "The branch is handed back" : "分支已交回", url ?? branch)
        case .quotaExhausted(let member):
            return (english ? "\(member) is out of quota" : "\(member) 的額度用完了",
                    english ? "Its command room work stops here; nothing is re-sent by itself." : "指揮室裡 TA 的工作先停下，不會自動重送。")
        }
    }
}

extension CommandRoomIssue: BilingualPresentation {
    package var displayText: String {
        let english = language == .english
        switch kind {
        case .storageUnavailable:
            return english ? "Command rooms cannot be saved. Unlock local storage before starting." : "無法儲存指揮室。請先解鎖本機存檔。"
        case .saveFailed(let detail):
            return (english ? "The command room could not be saved." : "無法儲存指揮室。") + " " + failure(detail)
        case .deliveryStopped: return english ? "Delivery was stopped." : "交回已中止。"
        case .delivery(let error): return failure(error)
        case .upgradeRefused: return english ? "No project was created." : "沒有建立專案。"
        case .upgradeChanged:
            return english ? "The room or its members changed during the upgrade. Review it again."
                           : "升級期間指揮室或成員有變更，請重新確認。"
        case .upgradeStopped: return english ? "The upgrade was stopped." : "升級已中止。"
        case .upgradeFailed(let detail): return (english ? "No project was created." : "沒有建立專案。") + " " + failure(detail)
        case .operationFailed(let detail): return failure(detail)
        }
    }
}
