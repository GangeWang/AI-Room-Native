import AIROOMCore

/// Words a reminder on the Needs Attention page. Names and the owner's own text stay as they are.
package struct AttentionPresentation: BilingualPresentation {
    package let language: InterfaceLanguage
    package init(language: InterfaceLanguage) { self.language = language }

    package func text(_ reason: AttentionReason) -> (title: String, detail: String) {
        let names = NamePresentation(language: language)
        guard language == .english else { return named(reason, names).chinese }
        let list = { (members: [String]) in members.joined(separator: ", ") }
        switch reason {
        case .signInUnsupported(let members):
            return ("\(list(members)) · Unsupported sign-in format", "AIROOM can't read the saved ZCode sign-in. Use the official ZCode app for now.")
        case .signInNeeded(let members):
            return ("Sign-in needed: \(list(members))", "The official CLI is not signed in, so there can be no replies yet.")
        case .programMissing(let members):
            return ("Program missing: \(list(members))", "The official CLI was not found. Install it or set its path in Settings.")
        case let .memoryProposed(member, count, first):
            return ("\(member) suggested \(count == 1 ? "1 memory" : "\(count) memories")", first)
        case let .question(member, room, text): return ("\(member) asked you a question in “\(names.room(room))”", text)
        case .handRaised(let room):
            return ("Someone raised a hand in “\(names.room(room))”", "Choose who speaks next, or let everyone wait for you.")
        case let .replyUnconfirmed(member, room):
            return ("A result in “\(names.room(room))” needs checking", "The reply from \(member) was not confirmed. The message was not sent again.")
        case .roundtablePrepared(let topic):
            return ("Roundtable “\(topic)” is ready", "Everyone has submitted. Reveal the work and start the deliberation.")
        case .conclusionReady(let topic):
            return ("Roundtable “\(topic)” is waiting for you to confirm the conclusion", "The minutes are ready. Please confirm the conclusion.")
        case .planReady(let project):
            return ("The plan for “\(project)” needs your approval", "Read it, then click “Confirm plan and start” or ask for changes.")
        case let .roundFinished(project, round):
            return ("“\(project)”: \(names.round(round)) is ready for your review", "Check the result and the changes, then accept or reject them.")
        case .nextRound(let project):
            return ("“\(project)”: the next round is waiting for you to start it", "Start as planned, or ask for changes to the plan.")
        case let .reviewDisputed(project, task):
            return ("“\(project)”: the review of “\(names.task(task))” is disputed and needs your ruling", "For each point, side with the author or uphold the review.")
        case let .quotaExhausted(project, member):
            return ("“\(project)”: \(member) ran out of quota", "Wait for it to reset or hand the work to someone else. Other members keep working.")
        case let .quotaRecovered(project, member):
            return ("“\(project)”: \(member)’s quota should be available again", "Click Continue to resume. Nothing is sent again automatically.")
        case .taskUnfinished(let project):
            return ("“\(project)” has an unfinished task", "Check the reason, then continue. Nothing was sent again.")
        case .projectStopped(let project):
            return ("“\(project)” stopped part-way", "Open the project to continue. Nothing was sent again.")
        case .changesToReview(let project): return (project, "Changes are ready for your review")
        case .runFailed(let project): return (project, "The run failed. Check the result.")
        }
    }
    /// A room named in an English interface. Its ignored reminders are still found under the saved name.
    private func named(_ reason: AttentionReason, _ names: NamePresentation) -> AttentionReason {
        switch reason {
        case let .question(member, room, text): .question(member: member, room: names.room(room), text: text)
        case .handRaised(let room): .handRaised(room: names.room(room))
        case let .replyUnconfirmed(member, room): .replyUnconfirmed(member: member, room: names.room(room))
        default: reason
        }
    }
}
