import AIROOMCore
import Foundation

package struct LivePresentation: BilingualPresentation {
    package let language: InterfaceLanguage
    /// What a member is called. An added member's own ID means nothing to the owner.
    package var name: (MemberID) -> String
    package init(language: InterfaceLanguage, name: @escaping (MemberID) -> String = { $0.rawValue }) {
        self.language = language
        self.name = name
    }

    package func text(_ report: LiveReport) -> String {
        switch report {
        case let .invalidAudienceMessage(messageLimit, nameLimit):
            return pick("觀眾訊息限 1–\(messageLimit) 字，暱稱限 \(nameLimit) 字。", "Audience messages must have 1–\(messageLimit) characters. Nicknames can have up to \(nameLimit).")
        case .invalidInterjection(let limit):
            let count = limit.formatted(.number.locale(Locale(identifier: "en_US")))
            return pick("直播中的插話限 1–\(count) 字。", "Host messages must have 1–\(count) characters.")
        case .inputRejected(let error):
            return failure(error)
        case .interjectionAccepted:
            return pick("已插話，下一位發言的 AI 會先處理。", "The next speaker will address your message first.")
        case .noHosts:
            return pick("直播模式需要至少一位已啟用、在場的 AI 成員。", "At least one enabled AI member must be present to start the show.")
        case .topicRequired:
            return pick("請先設定直播主題。", "Set a show topic first.")
        case .quotaExhausted(let speaker):
            return pick("\(name(speaker)) 的官方額度已用盡，直播已暫停。", "Show paused. \(name(speaker)) ran out of quota.")
        case .replyFailed(let speaker):
            return pick("直播已停止，因為 \(name(speaker)) 的回覆沒有成功完成。請檢查帳號及連線。", "Show stopped because \(name(speaker)) did not finish replying. Check the account and connection.")
        case .missingBody:
            return pick("找不到身體程式（airoom-body），改用 AI Room 代演。", "Could not find airoom-body. AI Room will control the avatar.")
        case .bodyUnavailable(let error):
            return pick("直播無法開始：", "Could not start the show: ") + failure(error)
        case let .agentFailed(name, error):
            return pick("\(name) 的 agent 無法啟動：", "Could not start the agent for \(name): ") + failure(error)
        case let .agentExited(name, reason):
            return pick("直播已停止，因為 \(name) 的 agent 中斷了：", "Show stopped because the agent for \(name) quit: ") + agentNote(reason)
        case let .turnTimedOut(name, seconds):
            if language == .english {
                let duration = seconds.isMultiple(of: 60) ? "\(seconds / 60) min" : "\(seconds) s"
                return "Show stopped. \(name) did not finish the turn within \(duration)."
            }
            let duration = seconds.isMultiple(of: 60) ? "\(seconds / 60) 分鐘" : "\(seconds) 秒"
            return "\(name) 這一輪沒有在 \(duration)內結束，直播已停止。"
        case let .nobodyCanSpeak(name, reason):
            return pick("直播已停止，因為連續幾輪都沒有人能開口。\(name)：", "Show stopped because no one could speak for several turns. \(name): ") + agentNote(reason)
        }
    }

    package func note(_ value: LiveBodyNote) -> String {
        switch value {
        case .received(let detail): agentNote(detail)
        case let .agentExited(name, reason): pick("\(name) 的 agent 已結束：\(agentNote(reason))", "The agent for \(name) exited: \(agentNote(reason))")
        case .turnFailed(let reason): pick("這一輪沒有完成：", "This turn failed: ") + agentNote(reason)
        case .silentTurn: pick("這一輪沒有開口。", "No speech this turn.")
        }
    }
}
