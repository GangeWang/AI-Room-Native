/// Names the app gives until the owner picks one, and where it says a memory came from.
/// A host shows them in its interface language.
package enum AppName: String, NoteTemplate {
    // Topics and rooms. A more exact name comes first.
    case newTopic = "新話題"
    case lounge = "茶歇室"
    case liveRoom = "直播間"
    case discussionRoom = "討論室 %@"
    case roundtableRoom = "圓桌：%@"
    case projectRoom = "專案：%@"
    case commandRoom = "指揮室"

    // Rounds and tasks of a project plan.
    case revisionTask = "依驗收意見修正"
    case round = "第 %@ 輪"
    case task = "任務 %@"

    // Speakers that are not members.
    case projectOwner = "使用者"
    case scheduler = "定時任務"
    case scheduledHost = "定時主持"
    case anonymousViewer = "匿名"

    // Where a memory came from.
    case topicMemory = "%@ · 話題「%@」"
    case codexMemory = "Codex 記憶 · %@"
    case claudeMemory = "Claude 記憶 · %@"
    case codexMemorySummary = "Codex 記憶摘要：使用者畫像與偏好"
    case claudeProjectMemory = "Claude 專案記憶：%@"
}

package extension AppName {
    /// These are saved in the interface language of that moment. The other names are saved in Chinese only.
    private var english: SentenceTemplate? {
        switch self {
        case .discussionRoom: SentenceTemplate("Discussion %@")
        case .commandRoom: SentenceTemplate("Command room")
        default: nil
        }
    }

    /// The name to save where the interface language decides.
    func text(_ details: String..., in language: InterfaceLanguage) -> String {
        (language == .english ? english?.text(details) : nil) ?? text(details)
    }

    /// The details when `saved` is this name as an English interface saved it.
    func englishDetails(in saved: String) -> [String]? { english?.details(in: saved) }
}
