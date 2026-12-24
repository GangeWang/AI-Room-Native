import AIROOMCore

/// Shows the names the app gave itself in the interface language. A name the owner, a member
/// or a plan chose stays as it is.
package struct NamePresentation: BilingualPresentation {
    package let language: InterfaceLanguage
    package init(language: InterfaceLanguage) { self.language = language }

    package func topic(_ title: String) -> String { text(title, among: [.newTopic]) }

    /// Saving the name shown for an untouched topic keeps it untouched.
    package func savedTopic(_ typed: String) -> String {
        typed == topic(TopicNaming.defaultTitle) ? TopicNaming.defaultTitle : typed
    }

    package func room(_ title: String) -> String {
        text(title, among: [.lounge, .liveRoom, .discussionRoom, .roundtableRoom, .projectRoom])
    }

    package func commandRoom(_ title: String) -> String { text(title, among: [.commandRoom]) }

    package func round(_ title: String) -> String { text(title, among: [.round]) }
    package func task(_ title: String) -> String { text(title, among: [.revisionTask, .task]) }
    package func speaker(_ name: String) -> String { text(name, among: [.projectOwner, .scheduler, .scheduledHost]) }

    /// The introduction a template came with. One the owner wrote stays as it is.
    package func motto(_ saved: String) -> String { MemberTemplate.introduced(by: saved)?.motto(in: language) ?? saved }
    package func quoted(motto saved: String) -> String { pick("「\(motto(saved))」", "“\(motto(saved))”") }

    package func memoryOrigin(_ saved: String) -> String {
        text(saved, among: [.topicMemory, .codexMemory, .claudeMemory, .codexMemorySummary, .claudeProjectMemory])
    }

    private func text(_ saved: String, among names: [AppName]) -> String {
        guard language == .english else { return chinese(saved, among: names) }
        guard let match = AppName.read(saved, among: names) else { return saved }
        return english(match.note, match.details) ?? saved
    }

    private func chinese(_ saved: String, among names: [AppName]) -> String {
        for name in names {
            if let details = name.englishDetails(in: saved), isTheApps(name, details) { return name.text(details) }
        }
        return saved
    }

    /// "第 三 輪" or "任務 A" is a title someone wrote; the app only numbers them.
    private func isTheApps(_ name: AppName, _ d: [String]) -> Bool {
        ![.round, .task, .discussionRoom].contains(name) || Int(d[0]) != nil
    }

    private func english(_ name: AppName, _ d: [String]) -> String? {
        guard isTheApps(name, d) else { return nil }
        return switch name {
        case .newTopic: "New topic"
        case .lounge: "Lounge"
        case .liveRoom: "Live room"
        case .discussionRoom: name.text(d[0], in: .english)
        case .commandRoom: name.text(in: .english)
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
