import AIROOMCore

extension RoomEntry {
    /// Translate the role labels in a live room without changing the stored speaker.
    func liveSpeaker(language: InterfaceLanguage) -> String {
        guard language == .english, speaker == .user else { return displayName }
        if displayName == LiveShowPolicy.hostLabel { return "Host" }
        if displayName == "觀眾 · 觀眾" { return "Viewer" }
        for (role, label) in [(LiveShowPolicy.hostLabel, "Host"), ("觀眾", "Viewer")] {
            let prefix = role + " · "
            guard displayName.hasPrefix(prefix) else { continue }
            let name = String(displayName.dropFirst(prefix.count))
            return "\(label) · \(name == AppName.anonymousViewer.rawValue ? "Anonymous" : name)"
        }
        return NamePresentation(language: language).speaker(displayName)
    }

    /// The default names the app gives the owner and a schedule. A chosen name stays as it is.
    func displayedSpeaker(language: InterfaceLanguage) -> String {
        guard speaker == .user else { return displayName }
        if ArchiveText.owner.matches(displayName) { return ArchiveText.owner.text(in: language) }
        return NamePresentation(language: language).speaker(displayName)
    }

    /// The log and model context keep their original text. Translate only the app's own
    /// markers and transient placeholders, never a participant's completed message.
    func displayedBody(language: InterfaceLanguage, live: Bool = false) -> String {
        SystemNotePresentation(language: language).text(body, among: appNotes(live: live))
    }

    /// What the app can have written in an entry of this kind.
    private func appNotes(live: Bool) -> [SystemNote] {
        switch speaker {
        case .user: return [.compareVersions, .weighFindings]
        case .system where agent != nil: return []
        case .system where displayName == "AIROOM":
            return [.everyonePassed, .everyoneAgreed, .discussionEnded, .summaryCarried, .contextCompressed]
        case .system: return displayName == "AIROOM LIVE" ? [.showStarted, .showEnded] : []
        case .assistant where agent == nil: return []
        case .assistant: break
        }
        switch delivery {
        case .completed: return isImageRequest && !images.isEmpty ? [.imageDone] : []
        case .inProgress:
            return [.thinking, .preparingToSpeak] + (isMinutes ? [.preparingMinutes] : []) + (isImageRequest ? [.drawing] : [])
        case .interrupted, .failed:
            return live ? [.showStopped, .showReplyUnconfirmed]
                : [.replyStopped, .replyDiscarded, .replyUnconfirmed, .imageUnfinished, .projectReplyFailed]
        }
    }
}

extension ChatMessage {
    /// A desk reply that is running or failed holds the app's words. They were saved in the
    /// interface language of that moment, so either language can turn up here.
    func displayedBody(language: InterfaceLanguage) -> String {
        guard role == .assistant else { return body }
        // Undoing a turn adds this line under the reply, whether it finished or not.
        let line = SystemNote.changesUndone.text(), undone = "\n\n" + line
        guard body.hasSuffix(undone) else { return displayedReply(body, language: language) }
        return displayedReply(String(body.dropLast(undone.count)), language: language)
            + "\n\n" + SystemNotePresentation(language: language).text(line, among: [.changesUndone])
    }

    private func displayedReply(_ body: String, language: InterfaceLanguage) -> String {
        guard delivery != .completed else { return body }
        // Archives from before `delivery` was saved: only a finished reply names its model.
        if delivery == nil, modelUsed != nil { return body }
        if ArchiveText.deskRunning.matches(body) { return ArchiveText.deskRunning.text(in: language) }
        guard let error = ArchiveText.deskFailed.detail(in: body) else { return body }
        return "\(ArchiveText.deskFailed.text(in: language)): \(SystemNotePresentation(language: language).failure(error))"
    }
}
