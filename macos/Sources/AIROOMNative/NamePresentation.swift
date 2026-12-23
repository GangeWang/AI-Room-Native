import AIROOMCore

/// Shows the names the app gave itself in the interface language. A name the owner, a member
/// or a plan chose stays as it is.
struct NamePresentation: BilingualPresentation {
    let language: InterfaceLanguage

    func topic(_ title: String) -> String { text(title, among: [.newTopic]) }

    /// Saving the name shown for an untouched topic keeps it untouched.
    func savedTopic(_ typed: String) -> String {
        typed == topic(TopicNaming.defaultTitle) ? TopicNaming.defaultTitle : typed
    }

    func room(_ title: String) -> String {
        text(title, among: [.lounge, .liveRoom, .discussionRoom, .roundtableRoom, .projectRoom])
    }

    func round(_ title: String) -> String { text(title, among: [.round]) }
    func task(_ title: String) -> String { text(title, among: [.revisionTask, .task]) }
    func speaker(_ name: String) -> String { text(name, among: [.projectOwner, .scheduler, .scheduledHost]) }

    func memoryOrigin(_ saved: String) -> String {
        text(saved, among: [.topicMemory, .codexMemory, .claudeMemory, .codexMemorySummary, .claudeProjectMemory])
    }

    private func text(_ saved: String, among names: [AppName]) -> String {
        guard language == .english, let match = AppName.read(saved, among: names) else { return saved }
        return english(match.note, match.details) ?? saved
    }

    private func english(_ name: AppName, _ d: [String]) -> String? {
        // "第 三 輪" or "任務 A" is a title someone wrote; the app only numbers them.
        if [.round, .task, .discussionRoom].contains(name), Int(d[0]) == nil { return nil }
        return switch name {
        case .newTopic: "New topic"
        case .lounge: "Lounge"
        case .liveRoom: "Live room"
        case .discussionRoom: "Discussion \(d[0])"
        case .roundtableRoom: "Roundtable: \(d[0])"
        case .projectRoom: "Project: \(d[0])"
        case .revisionTask: "Changes from your review"
        case .round: "Round \(d[0])"
        case .task: "Task \(d[0])"
        case .projectOwner: "User"
        case .scheduler: "Schedule"
        case .scheduledHost: "Scheduled host"
        case .anonymousViewer: "Anonymous"
        case .topicMemory: "\(d[0]) · topic “\(topic(d[1]))”"
        case .codexMemory: "Codex memory · \(d[0])"
        case .claudeMemory: "Claude memory · \(d[0])"
        case .codexMemorySummary: "Codex memory summary: user profile and preferences"
        case .claudeProjectMemory: "Claude project memory: \(d[0])"
        }
    }
}
