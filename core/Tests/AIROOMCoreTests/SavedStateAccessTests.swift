import XCTest
@testable import AIROOMCore

@MainActor
final class SavedStateAccessTests: XCTestCase {
    func testAMembersCLIComesFromItsCardThenItsBuiltInOneThenClaude() throws {
        var saved = SavedState()
        let index = try XCTUnwrap(saved.members.firstIndex { $0.agent == .codex })
        saved.members[index].executor = .deepseek
        XCTAssertEqual(saved.executor(of: .codex), .deepseek, "the card's choice wins")

        saved.members.remove(at: index)
        XCTAssertEqual(saved.executor(of: .codex), .codex, "a member without a card runs on its built-in CLI")
        XCTAssertEqual(saved.executor(of: MemberID(rawValue: "someone-new")), .claude, "anyone else falls back to Claude")
    }
}
