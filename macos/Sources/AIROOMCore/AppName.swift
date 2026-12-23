/// Names the app gives until the owner picks one, and where it says a memory came from.
/// Saved in Chinese; a host shows them in its interface language.
package enum AppName: String, NoteTemplate {
    // Topics and rooms. A more exact name comes first.
    case newTopic = "新話題"
    case lounge = "茶歇室"
    case liveRoom = "直播間"
    case discussionRoom = "討論室 %@"
    case roundtableRoom = "圓桌：%@"
    case projectRoom = "專案：%@"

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
