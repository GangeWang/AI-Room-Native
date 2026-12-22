import AIROOMCore

extension RoomEntry {
    /// Translate the role labels in a live room without changing the stored speaker.
    func liveSpeaker(language: InterfaceLanguage) -> String {
        guard language == .english, speaker == .user else { return displayName }
        if displayName == LiveShowPolicy.hostLabel { return "Host" }
        if displayName == "觀眾 · 觀眾" { return "Viewer" }
        for (role, label) in [(LiveShowPolicy.hostLabel, "Host"), ("觀眾", "Viewer")] {
            let prefix = role + " · "
            if displayName.hasPrefix(prefix) { return "\(label) · \(displayName.dropFirst(prefix.count))" }
        }
        return displayName
    }

    /// The log and model context keep their original text. Translate only the app's own
    /// markers and transient placeholders, never a participant's completed message.
    func displayedBody(language: InterfaceLanguage, live: Bool = false) -> String {
        guard language == .english else { return body }
        if live, speaker == .assistant, delivery == .interrupted, agent != nil,
           body == "直播停止；本輪結果未轉交。" {
            return "Show stopped. This turn was not passed on."
        }
        if speaker == .assistant, delivery == .inProgress, agent != nil {
            switch body {
            case "正在想……": return "Thinking…"
            case "正在整理會議紀要……" where isMinutes: return "Preparing meeting notes…"
            case "準備發言……": return "Preparing to speak…"
            case "正在畫圖……" where isImageRequest: return "Drawing…"
            default: return body
            }
        }
        guard speaker == .system, agent == nil else { return body }
        if displayName == "AIROOM" {
            switch body {
            case "已帶入上一個話題的摘要，成員不用從頭了解。":
                return "The previous topic summary is available to members."
            case "已壓縮上下文：之後成員會從摘要繼續，原本的訊息都保留。":
                return "Members will continue from a summary. All original messages are preserved."
            default: return body
            }
        }
        guard displayName == "AIROOM LIVE" else { return body }

        func field(_ start: String, _ end: String) -> String? {
            guard body.hasPrefix(start), body.hasSuffix(end),
                  body.count >= start.count + end.count else { return nil }
            return String(body.dropFirst(start.count).dropLast(end.count))
        }
        if let topic = field("直播模式開始：", "。逐輪人工可停止；關閉程式後不會自動續播。") {
            return "Show started: \(topic). You can stop the show at any turn. It will not resume automatically after you quit."
        }
        if let count = field("直播結束：已完成 ", " 輪。需要時可再次手動開始。"),
           let turns = Int(count), turns >= 0, String(turns) == count {
            return "Show ended. Turns completed: \(turns). You can start another show manually."
        }
        return body
    }
}
