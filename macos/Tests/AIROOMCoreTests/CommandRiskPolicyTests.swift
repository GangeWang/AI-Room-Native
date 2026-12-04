import Foundation
import XCTest
@testable import AIROOMCore

final class CommandRiskPolicyTests: XCTestCase {
    private let policy = CommandRiskPolicy()
    private let open = CommandBudget(limit: 0)

    func testOrdinaryWorkGoesAhead() {
        XCTAssertEqual(policy.verdict(for: .commit(path: "notes.md", change: .added, removedFraction: 0), budget: open), .allow)
        XCTAssertEqual(policy.verdict(for: .commit(path: "src/a.swift", change: .modified, removedFraction: 0.3), budget: open), .allow)
        XCTAssertEqual(policy.verdict(for: .touch(path: "src/a.swift"), budget: open), .allow)
        XCTAssertEqual(policy.verdict(for: .spend(calls: 5), budget: open), .allow)
    }

    func testDeletingAFileAsksTheOwner() {
        XCTAssertEqual(policy.verdict(for: .commit(path: "old.txt", change: .deleted, removedFraction: 1), budget: open),
                       .ask(.deletesFile))
    }

    func testRemovingMostOfAFileAsksTheOwner() {
        XCTAssertEqual(policy.verdict(for: .commit(path: "a.txt", change: .modified, removedFraction: 0.5), budget: open), .allow)
        XCTAssertEqual(policy.verdict(for: .commit(path: "a.txt", change: .modified, removedFraction: 0.51), budget: open),
                       .ask(.largeRemoval))
    }

    func testAnythingRemoteAsksTheOwner() {
        XCTAssertEqual(policy.verdict(for: .push(branch: "command-room/x"), budget: open), .ask(.remote))
        XCTAssertEqual(policy.verdict(for: .openPullRequest(branch: "command-room/x"), budget: open), .ask(.remote))
    }

    func testPathsOutsideTheWorktreeAreRefused() {
        XCTAssertEqual(policy.verdict(for: .touch(path: "../secrets"), budget: open), .deny(.outsideWorktree))
        XCTAssertEqual(policy.verdict(for: .commit(path: "/etc/hosts", change: .modified, removedFraction: 0), budget: open),
                       .deny(.outsideWorktree))
        XCTAssertEqual(policy.verdict(for: .touch(path: ".git/config"), budget: open), .deny(.outsideWorktree))
    }

    func testSafetyFilesAskTheOwner() {
        for path in [".github/workflows/ci.yml", ".gitignore", "sub/.gitattributes", "AGENTS.md", "docs/CLAUDE.md",
                     ".gitlab-ci.yml", "App.entitlements", ".husky/pre-commit"] {
            XCTAssertEqual(policy.verdict(for: .commit(path: path, change: .modified, removedFraction: 0), budget: open),
                           .ask(.sensitivePath), path)
            XCTAssertEqual(policy.verdict(for: .touch(path: path), budget: open), .ask(.sensitivePath), path)
        }
        XCTAssertEqual(policy.verdict(for: .commit(path: "docs/agents-guide.md", change: .added, removedFraction: 0), budget: open),
                       .allow)
    }

    func testAnExhaustedBudgetAsksTheOwner() {
        var budget = CommandBudget(limit: 2)
        XCTAssertEqual(policy.verdict(for: .spend(calls: 2), budget: budget), .allow)
        budget.spend(2)
        XCTAssertEqual(policy.verdict(for: .spend(calls: 1), budget: budget), .ask(.budgetExhausted))
        // Commits are not CLI calls; an exhausted budget does not stop committing finished work.
        XCTAssertEqual(policy.verdict(for: .commit(path: "a.txt", change: .added, removedFraction: 0), budget: budget), .allow)
    }

    func testActionsRoundTripForApprovalCards() throws {
        let actions: [CommandAction] = [.commit(path: "a", change: .deleted, removedFraction: 1), .spend(calls: 3),
                                        .touch(path: "b"), .push(branch: "x"), .openPullRequest(branch: "y")]
        let data = try JSONEncoder().encode(actions)
        XCTAssertEqual(try JSONDecoder().decode([CommandAction].self, from: data), actions)
    }
}
