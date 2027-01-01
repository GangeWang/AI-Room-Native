import AIROOMCore
import Foundation

/// A command room's saved lines, in the interface language of now. Paths, branches, links and
/// whatever a program or a member said stay as they are.
package struct CommandLogPresentation: BilingualPresentation {
    package let language: InterfaceLanguage
    package init(language: InterfaceLanguage) { self.language = language }
    private var english: Bool { language == .english }

    private enum Detail { case verbatim, failure, agentNote, risk, list }

    package func text(_ saved: String) -> String {
        let lines = saved.components(separatedBy: "\n")
        // Handing the branch back is one entry with a line for each step.
        if lines.count > 1, CommandLogText.delivered.details(in: lines[0]) != nil { return lines.map(line).joined(separator: "\n") }
        return line(saved)
    }

    /// A task's report: who and how it ended, the result, then the files. Only the result can hold
    /// the member's own words, and only when the task was finished.
    package func report(_ saved: String, of task: CommandTask) -> String {
        let end = saved.firstIndex(of: "\n") ?? saved.endIndex
        var shown = [status(String(saved[..<end]))], rest = saved[end...].dropFirst()
        let result = CommandRoomReplies.shown(task.result)
        if !result.isEmpty {
            guard let start = [false, true].map({ CommandLogText.result.text(result, english: $0) }).first(where: rest.hasPrefix) else { return saved }
            shown.append(CommandLogText.result.text(self.result(result, of: task), english: english))
            rest = rest.dropFirst(start.count + 1)
        }
        if !rest.isEmpty { shown += rest.components(separatedBy: "\n").map(line) }
        return shown.joined(separator: "\n")
    }

    /// What a finished task says is the member's. One that did not finish holds the reason instead.
    package func result(_ saved: String, of task: CommandTask) -> String {
        if task.status == .done { return saved }
        guard let match = CommandLogText.read(saved), CommandLogText.whyNotRun.contains(match.line) else { return failure(saved) }
        return line(saved)
    }

    private func line(_ saved: String) -> String {
        guard let match = CommandLogText.read(saved) else { return agentNote(saved) }
        let details = zip(match.details, kinds(match.line)).map { detail, kind in
            switch kind {
            case .verbatim: detail
            case .failure: failure(detail)
            case .agentNote: agentNote(detail)
            case .risk: risk(detail)
            // Only a list saved in the other language: a file's own name may hold either mark.
            case .list where match.english == english: detail
            case .list: english ? detail.replacingOccurrences(of: "、", with: ", ") : detail.replacingOccurrences(of: ", ", with: "、")
            }
        }
        return match.line.text(details, english: english, usingAppTrash: match.usingAppTrash)
    }

    private func kinds(_ line: CommandLogText) -> [Detail] {
        switch line {
        case .turnFailed, .conversationEnded: [.agentNote]
        case .cannotContinue, .gitChanged, .upstreamFailed, .pushFailed, .pullRequestFailed, .retireFailed: [.failure]
        case .recycleLongPath, .recycleBusy, .recycleDenied, .recycleName, .recycleUnavailable, .recycleUnconfirmed, .restoreWorktree, .moveWorktree: [.verbatim]
        case .recycledGitData: []
        case .needsApproval: [.verbatim, .risk]
        case .commits, .unclaimed, .uncommitted, .pathsRefused, .pathsUnclear, .keptWithChanges: [.list]
        case .worktreeReady, .committed, .budgetUsedUp, .delivered, .ignoredFiles: [.verbatim, .verbatim]
        case .movedToRepositoryRoot, .approvalExpired, .commitUnclear, .commitRejected, .pullRequest, .compare, .result, .upgraded, .quotaUntil: [.verbatim]
        case .paused, .stoppedAll, .turnNotSent, .turnUnconfirmed, .taskCancelled, .goalReached, .commitStopped,
             .ownerContinued, .stillOutOfBudget, .keepsBranch, .pushed, .retired, .noOrigin, .noGitHubTool,
             .deliveryStopped, .keptForRetry, .quotaUnknown, .quotaSampleEmpty: []
        }
    }

    private func words(english: Bool) -> CommandRoomReplies { CommandRoomReplies(english: english, name: \.rawValue) }

    private func risk(_ saved: String) -> String {
        CommandRiskReason.allCases.first { [words(english: false).reason($0), words(english: true).reason($0)].contains(saved) }
            .map(words(english: english).reason) ?? saved
    }

    /// "ID · member · status"
    private func status(_ saved: String) -> String {
        guard let mark = saved.range(of: " · ", options: .backwards) else { return saved }
        let status = CommandTaskStatus.allCases.first {
            [words(english: false).status($0), words(english: true).status($0)].contains(String(saved[mark.upperBound...]))
        }
        return status.map { saved[..<mark.upperBound] + words(english: english).status($0) } ?? saved
    }
}
