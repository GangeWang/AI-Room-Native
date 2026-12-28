import AIROOMFiles
import Foundation

/// Something a command room is about to do that passes through the app, and
/// so can be checked before it happens.
public enum CommandAction: Codable, Equatable, Sendable {
    /// Commit one file. `removedFraction` is the share of the old file's lines
    /// this change removes (0 for an added file, 1 for a deleted one).
    case commit(path: String, change: ChangeKind, removedFraction: Double)
    /// Make CLI calls (a commander turn or a dispatched task).
    case spend(calls: Int)
    /// Touch a path the member named, e.g. in a claim or a dispatch. The check
    /// here is lexical; whoever then touches the file also checks
    /// `WorktreePath.staysInside`, so a symlink cannot lead outside.
    case touch(path: String)
    case push(branch: String)
    case openPullRequest(branch: String)
}

public enum CommandRiskReason: String, Codable, CaseIterable, Sendable {
    case deletesFile, largeRemoval, sensitivePath, remote, outsideWorktree, budgetExhausted
}

public enum CommandRiskVerdict: Equatable, Sendable {
    case allow
    /// Stop and ask the owner.
    case ask(CommandRiskReason)
    /// Never allowed; asking would not help (the sandbox refuses it anyway).
    case deny(CommandRiskReason)
}

/// The command room's version of auto mode: ordinary work goes ahead, a short
/// list of risky actions waits for the owner. There is no setting that turns
/// this off; full access is not a mode the room has.
public struct CommandRiskPolicy: Equatable, Sendable {
    /// A change that removes more than this share of a file's lines needs the owner.
    public var largeRemovalFraction: Double

    public init(largeRemovalFraction: Double = 0.5) {
        self.largeRemovalFraction = largeRemovalFraction
    }

    public func verdict(for action: CommandAction, budget: CommandBudget) -> CommandRiskVerdict {
        switch action {
        case .spend(let calls):
            return budget.allows(calls) ? .allow : .ask(.budgetExhausted)
        case .push, .openPullRequest:
            return .ask(.remote)
        case .touch(let path):
            guard let normalized = WorktreePath.normalize(path) else { return .deny(.outsideWorktree) }
            return Self.isSensitive(normalized) ? .ask(.sensitivePath) : .allow
        case .commit(let path, let change, let removedFraction):
            guard let normalized = WorktreePath.normalize(path) else { return .deny(.outsideWorktree) }
            if change == .deleted { return .ask(.deletesFile) }
            if Self.isSensitive(normalized) { return .ask(.sensitivePath) }
            if change == .modified && removedFraction > largeRemovalFraction { return .ask(.largeRemoval) }
            return .allow
        }
    }

    /// Files whose change can weaken the safety around the work itself: CI and
    /// release automation, what git ignores (secrets could start being
    /// committed), and the instructions agents follow in this repository.
    public static func isSensitive(_ normalizedPath: String) -> Bool {
        let parts = PathRules.current.names(in: normalizedPath).map { $0.lowercased() }
        guard let name = parts.last else { return false }
        if parts.contains(where: { sensitiveDirectories.contains($0) }) { return true }
        if sensitiveNames.contains(name) { return true }
        return name.hasSuffix(".entitlements") || name.hasSuffix(".mobileprovision")
    }

    static let sensitiveDirectories: Set<String> = [".github", ".circleci", ".gitlab", ".buildkite", ".husky"]
    static let sensitiveNames: Set<String> = [
        ".gitignore", ".gitattributes", ".gitmodules", ".gitlab-ci.yml", ".travis.yml", "azure-pipelines.yml",
        "jenkinsfile", "agents.md", "claude.md", "claude.local.md", "gemini.md",
    ]
}
