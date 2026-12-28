import Foundation

/// Evidence for a cleanup-only preview. A commit merely present in the
/// object store could disappear at the next garbage collection. Require a
/// local branch that keeps it, and bind approval to that exact ref and tip.
package struct DeliveredBranch: Equatable, Sendable {
    let owner: URL
    let branch: String
    let head: String
    let localHead: String?
    private let keepingRef: Data

    init(owner: URL, branch: String, head: String, commands: CommandGit) throws {
        guard (head.count == 40 || head.count == 64), head.allSatisfy(\.isHexDigit) else {
            throw CommandDeliveryError.planChanged
        }
        let ref = "refs/heads/\(branch)"
        let local = try commands.run(["rev-parse", "--verify", "--quiet", ref], in: owner)
        guard local.succeeded || local.status == 1 else { throw CommandDeliveryError.planChanged }
        let tip = local.succeeded ? local.output.trimmingCharacters(in: .newlines) : nil

        // An advanced branch must still include our commit. After a merge
        // and branch deletion another local head may now be keeping it.
        // Never use remote-tracking refs, tags, reflogs or replacement objects.
        let result = try commands.run(["--no-replace-objects", "for-each-ref", "--sort=refname", "--count=1",
                                       "--contains=\(head)", "--format=%(objectname)%09%(refname)",
                                       tip == nil ? "refs/heads/" : ref], in: owner, environment: ["GIT_NO_LAZY_FETCH": "1"])
        guard result.succeeded, !result.stdout.isEmpty else { throw CommandDeliveryError.planChanged }
        if let tip, result.output.trimmingCharacters(in: .newlines) != "\(tip)\t\(ref)" {
            throw CommandDeliveryError.planChanged
        }
        self.owner = owner
        self.branch = branch
        self.head = head
        localHead = tip
        keepingRef = result.stdout
    }

    func recheck(using commands: CommandGit) throws {
        guard try Self(owner: owner, branch: branch, head: head, commands: commands) == self else {
            throw CommandDeliveryError.planChanged
        }
    }
}
