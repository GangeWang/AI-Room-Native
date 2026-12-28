import Dispatch
import Foundation
#if os(Windows)
import AIROOMFiles
#endif

/// Shared Git safeguards and one serial executor per `CommandWorktree` instance.
/// The owner's repository and all rooms served by that instance share its queue.
struct CommandGit: Sendable {
    let git: any GitRunning
    let queue = GitSerialExecutor()

    /// Prefixed to every git command: config a member might have written must
    /// not make AI Room run a program outside the sandbox, and a path is only
    /// ever that one path (`*.txt` or `:/` must not match other files).
    static let guarded = ["--literal-pathspecs", "-c", "core.hooksPath=\(noHooks)", "-c", "core.fsmonitor=false",
                          "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false"] + system
    #if os(Windows)
    /// `/dev/null` would be an ordinary folder of the current drive there, which
    /// anyone can make and put a program in. No Windows volume accepts this name.
    static let noHooks = "|"
    /// Checked out paths can pass 260 characters. Names that reach `.git` in
    /// another spelling stay refused, whatever the configuration says.
    static let system = ["-c", "core.longpaths=true", "-c", "core.protectNTFS=true"]

    /// The current directory is not just a long argument. On Git for Windows
    /// 2.56.1, status and add can succeed at 257–258 UTF-16 units while
    /// treating existing files as deleted. At 259 CreateProcess itself fails.
    /// A short checkout with long children does not have this limitation.
    static func directoryFailure(_ folder: URL) -> CommandWorktreeError? {
        // Git changes to the resolved directory. A junction or an 8.3 name
        // can be short even when the checkout it reaches is too long.
        let supplied = folder.path
        let resolved = WindowsLandingPath.of(supplied) ?? supplied
        let longer = resolved.utf16.count > supplied.utf16.count ? resolved : supplied
        guard longer.utf16.count >= 257 else { return nil }
        return .gitDirectoryTooLong(PathRules.windows.native(longer))
    }
    #else
    static let noHooks = "/dev/null"
    static let system: [String] = []
    #endif
    static let fallbackIdentity = ["-c", "user.name=AI Room", "-c", "user.email=airoom@localhost"]

    static func checkedArguments(_ arguments: [String], in directory: URL) throws -> [String] {
        #if os(Windows)
        if let issue = directoryFailure(directory) { throw issue }
        #endif
        return guarded + arguments
    }

    /// Names the room's git data and work tree, so a `.git` pointer is never followed.
    static func scoped(_ workspace: RoomWorkspace) -> [String] {
        ["--git-dir=\(workspace.gitDirectory.path)", "--work-tree=\(workspace.work.path)"]
    }

    /// The owner's own identity when git has one; otherwise a neutral one, so
    /// a commit never fails for lack of `user.email`.
    func identity(in directory: URL, scoped: [String] = []) throws -> [String] {
        let email = try run(scoped + ["config", "user.email"], in: directory)
        return email.succeeded && !email.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : Self.fallbackIdentity
    }

    func run(_ arguments: [String], in directory: URL, input: Data? = nil,
                     environment: [String: String] = [:]) throws -> GitResult {
        try git.run(Self.checkedArguments(arguments, in: directory), in: directory, input: input, environment: environment)
    }

    @discardableResult
    func check(_ arguments: [String], in directory: URL, input: Data? = nil,
                       environment: [String: String] = [:]) throws -> GitResult {
        let result = try run(arguments, in: directory, input: input, environment: environment)
        guard result.succeeded else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CommandWorktreeError.gitFailed(detail.isEmpty ? "git \(arguments.joined(separator: " ")) (\(result.status))" : detail)
        }
        return result
    }
}

/// DispatchSerialQueue is Apple-only. Both actors must run each job on
/// this exact executor so OwnerRepository.assumeIsolated remains valid.
final class GitSerialExecutor: SerialExecutor {
    private let queue = DispatchQueue(label: "org.airoom.command-git")

    func enqueue(_ job: consuming ExecutorJob) {
        let pending = UnownedJob(job)
        queue.async { pending.runSynchronously(on: self.asUnownedSerialExecutor()) }
    }
}
