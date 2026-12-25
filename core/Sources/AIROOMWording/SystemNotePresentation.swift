import AIROOMCore

/// Shows the app's own saved sentences in the interface language. Records, notifications already
/// sent and model input keep the saved text.
package struct SystemNotePresentation: BilingualPresentation {
    package let language: InterfaceLanguage
    package init(language: InterfaceLanguage) { self.language = language }

    /// Pass only the sentences the app can have written in that place. A member's reply with
    /// the same words is not one of them and stays as it is.
    package func text<S: Sequence>(_ saved: String, among notes: S) -> String where S.Element == SystemNote {
        guard let match = SystemNote.read(saved, among: notes) else { return saved }
        guard language == .zhTW else { return english(match.note, match.details) ?? saved }
        if match.note == .scheduleSent { return match.note.text(match.details.map(NamePresentation(language: language).room)) }
        // The sentence is Chinese already. The reason inside it may not be.
        let reasons: [SystemNote: Int] = [.replyUnconfirmed: 0, .showReplyUnconfirmed: 0, .imageUnfinished: 0, .projectReplyFailed: 0, .leadUnfinished: 1]
        guard let reason = reasons[match.note] else { return saved }
        var details = match.details
        details[reason] = failure(details[reason])
        return match.note.text(details)
    }

    /// Why a discussion waits. Shared by the lounge, a roundtable's deliberation and notifications.
    package func waitingReason(_ saved: String) -> String {
        text(saved, among: [.chatPaused, .memberUnfinished, .discussionStopped, .nothingToAdd, .handRaised, .meetingEnded])
    }

    /// The outcome line in Recent triggers.
    package func scheduleOutcome(_ saved: String) -> String {
        let missed: [ArchiveText] = [.scheduleExpired, .scheduleBusy, .scheduleRefused, .scheduleLiveRefused]
        if let words = missed.first(where: { $0.matches(saved) }) { return words.text(in: language) }
        return text(saved, among: [.schedulesPaused, .scheduleRoomMissing, .scheduleSent, .scheduleReminded])
    }

    /// The lead's note on a disputed review.
    package func leadNote(_ saved: String) -> String {
        text(saved, among: [.leadOutOfQuota, .leadUnfinished, .leadUnreadable, .leadForAuthor, .leadForReview, .leadUnsure])
    }

    private func english(_ note: SystemNote, _ d: [String]) -> String? {
        switch note {
        case .chatPaused: return "This chat has run for a while, so it stopped to wait for you. Send a message or click Continue to go on."
        case .memberUnfinished:
            return "\(d[0]) did not finish this reply. The discussion is paused and nothing was sent again. Check the connection or quota, then click Continue."
        case .discussionStopped: return "You stopped the discussion."
        case .nothingToAdd: return "No one has anything to add this round. Waiting for you."
        case .handRaised: return "Someone raised a hand. Choose who speaks next."
        case .meetingEnded: return "The minutes are ready. The meeting has ended."

        case .everyonePassed: return "No one has anything to add. The chat ended on its own."
        case .everyoneAgreed: return "Everyone agreed to stop here. The discussion has ended."
        case .discussionEnded: return "The discussion has ended."
        case .summaryCarried: return "The previous topic summary is available to members."
        case .contextCompressed: return "Members will continue from a summary. All original messages are preserved."
        case .showStarted:
            return "Show started: \(d[0]). You can stop the show at any turn. It will not resume automatically after you quit."
        case .showEnded:
            guard let turns = Int(d[0]), turns >= 0, String(turns) == d[0] else { return nil }
            return "Show ended. Turns completed: \(turns). You can start another show manually."

        case .thinking: return "Thinking…"
        case .preparingMinutes: return "Preparing meeting notes…"
        case .preparingToSpeak: return "Preparing to speak…"
        case .drawing: return "Drawing…"

        case .replyStopped, .replyDiscarded: return "Stopped. This reply was not passed on."
        case .showStopped: return "Show stopped. This turn was not passed on."
        case .replyUnconfirmed: return "Result needs checking: \(failure(d[0]))"
        case .showReplyUnconfirmed: return "Reply not confirmed: \(failure(d[0]))"
        case .imageUnfinished: return "The image was not finished and the request was not sent again: \(failure(d[0]))"
        case .projectReplyFailed: return "Not completed: \(failure(d[0]))"

        case .imageDone: return "The image is ready."
        case .changesUndone: return "— File changes from this turn were undone —"
        case .compareVersions:
            return "Please deliberate: compare the versions and the issue list. Say which one is best and why, and what to fix before using it."
        case .weighFindings:
            return "Please deliberate on the issue list: which issues matter most, which are acceptable, and in what order to handle them."

        case .schedulesPaused: return "All schedules are paused. This run was skipped."
        case .scheduleRoomMissing: return "The original room is missing. Nothing was sent."
        case .scheduleSent: return "Sent to “\(NamePresentation(language: language).room(d[0]))”."
        case .scheduleReminded: return "Reminder shown."

        case .leadOutOfQuota: return "\(d[0]), the lead, ran out of quota and did not rule."
        case .leadUnfinished: return "\(d[0]), the lead, did not finish the ruling: \(failure(d[1]))"
        case .leadUnreadable: return "The ruling from \(d[0]), the lead, could not be read. Please decide."
        case .leadForAuthor: return "\(d[0]) (lead) leans toward the author: \(d[1])"
        case .leadForReview: return "\(d[0]) (lead) leans toward the review: \(d[1])"
        case .leadUnsure: return "\(d[0]) (lead) is not sure: \(d[1])"
        }
    }
}
