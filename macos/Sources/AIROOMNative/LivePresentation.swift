import AIROOMCore
import Foundation

enum LivePresentation {
    static func text(_ report: LiveReport) -> String {
        switch report {
        case let .invalidAudienceMessage(messageLimit, nameLimit):
            return "觀眾訊息限 1–\(messageLimit) 字，暱稱限 \(nameLimit) 字。"
        case .invalidInterjection(let limit):
            let count = limit.formatted(.number.locale(Locale(identifier: "en_US")))
            return "直播中的插話限 1–\(count) 字。"
        case .inputRejected(let error):
            return error.localizedDescription
        case .interjectionAccepted:
            return "已插話，下一位發言的 AI 會先處理。"
        case .noHosts:
            return "直播模式需要至少一位已啟用、在場的 AI 成員。"
        case .topicRequired:
            return "請先設定直播主題。"
        case .quotaExhausted(let speaker):
            return "\(speaker.rawValue) 的官方額度已用盡，直播已暫停。"
        case .replyFailed(let speaker):
            return "直播已停止，因為 \(speaker.rawValue) 的回覆沒有成功完成。請檢查帳號及連線。"
        case .missingBody:
            return "找不到身體程式（airoom-body），改用 AI Room 代演。"
        case .bodyUnavailable(let error):
            return "直播無法開始：" + error.localizedDescription
        case let .agentFailed(name, error):
            return "\(name) 的 agent 無法啟動：" + error.localizedDescription
        case let .turnTimedOut(name, seconds):
            let duration = seconds.isMultiple(of: 60) ? "\(seconds / 60) 分鐘" : "\(seconds) 秒"
            return "\(name) 這一輪沒有在 \(duration)內結束，直播已停止。"
        }
    }

    static func note(_ value: LiveBodyNote) -> String {
        switch value {
        case .received(let detail): detail
        case let .agentExited(name, reason): "\(name) 的 agent 已結束：\(reason)"
        case .silentTurn: "這一輪沒有開口。"
        }
    }
}
