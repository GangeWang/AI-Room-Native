import AIROOMCore

/// The English of a command room's saved failures. Paths, branches and git's own output stay as they are.
package enum CommandFailurePresentation {
    package static func english(_ note: CommandFailureNote, _ d: [String]) -> String {
        switch note {
        case .noCommits: "“\(d[0])” is a git repository with no commits yet, so no branch can be created. Commit once first."
        case .outsideWorktree: "“\(d[0])” is outside this command room's worktree."
        case .nothingToCommit: "“\(d[0])” has no changes to commit."
        case .uncommittedChanges: "The worktree still has uncommitted changes: \(d[0].replacingOccurrences(of: "、", with: ", "))"
        case .ignoredFiles: CommandLogText.ignoredFiles.text(d, english: true)
        case .worktreeLinkChanged: "The .git link in “\(d[0])” was changed. Git was stopped here."
        case .headMoved: "Something other than AI Room moved the room's branch (expected \(d[0]), found \(d[1])). The commit was stopped."
        case .branchExists: "Your repository already has a branch named “\(d[0])”. It was not overwritten."
        case .notRepositoryRoot: "“\(d[0])” is not the top folder of its repository. Open the command room from the top folder."
        case .invalidWithheldPath: "The withheld file path “\(d[0])” is not valid. The initial commit was stopped."
        case .withheldPathStaged: "Git's staging area holds a sensitive file that should be left out. The initial commit was stopped."
        case .temporaryCodexWorkspace: "A Codex worker can't use a command room inside a temporary folder: “\(d[0])”."
        case .gitDirectoryTooLong: "The working path “\(d[0])” is too long. Git on Windows could mistake existing files for deletions. The operation stopped. Back up your work and try again with a shorter path."
        case .gitFailed: "git failed: \(d[0])"

        case .notRepository: "“\(d[0])” is not a git repository. Let AI Room initialize it, then open the command room."
        case .commanderUnsupported: "\(d[0])'s program can't be the commander. Only Claude Code and Codex members can."
        case .toolsMissing: "Couldn't find airoom-command, the command room's tool program. Reinstall AI Room."
        case .nothingToDeliver: "This command room's branch has no commits yet. There is nothing to hand back."
        case .notStarted: "This command room has not started. There is no branch to hand back."
        case .planChanged: "What would be handed back has changed. Look it over again, then confirm."
        case .localCopyUnverified: "Cleanup stopped. Check that a local branch still contains the delivered commit “\(d[0])” before retrying."
        case .busy: "This command room is preparing to hand back its branch. Please wait."

        case .gitTimedOut: "git \(d[0]) did not finish in time and was stopped."
        case .socketPathTooLong: "The local connection's path is too long: \(d[0])"
        case .socketUnavailable: "Couldn't open a local connection at \(d[0])."
        }
    }
}
