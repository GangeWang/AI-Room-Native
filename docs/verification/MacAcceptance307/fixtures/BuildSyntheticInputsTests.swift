import Foundation
import XCTest
@testable import AIROOMCore

final class BuildSyntheticInputsTests: XCTestCase {
    func testPrepareFixture() throws {
        let base = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["QA279_UI"]))
        XCTAssertTrue(base.path.contains("airoom-acceptance-ui."))
        let members = MemberCard.defaults + [
            MemberCard(agent: MemberID(rawValue: "DeepSeek"), executor: .deepseek, name: "DeepSeek"),
            MemberCard(agent: MemberID(rawValue: "Gemini"), executor: .antigravity, name: "Gemini")
        ]
        for name in ["qa-models"] {
            let home = base.appendingPathComponent(name)
            let work = home.appendingPathComponent("fixture")
            let folder = home.appendingPathComponent("Library/Application Support/AIROOMNative")
            for f in [work, folder] { try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true) }
            try Data("Synthetic file for acceptance.".utf8).write(to: work.appendingPathComponent("sample.txt"))
            var settings = NativeSettings(workspacePath: work.path, userName: "QA236")
            settings.checkForUpdates = false
            if name == "qa-home" {
                settings.claudePath = base.appendingPathComponent("fixture-claude").path
                settings.codexPath = base.appendingPathComponent("fixture-codex").path
            }
            let conversations = members.map { Conversation(agent: $0.agent, draft: "") }
            let state = SavedState(settings: settings, conversations: conversations, members: members)
            let content=try JSONEncoder().encode(state)
            _ = try JSONDecoder().decode(SavedState.self,from:content)
            try content.write(to:folder.appendingPathComponent("state.json"),options:.withoutOverwriting)
            print("Created synthetic \(name) count \(state.members.count) rooms \(state.rooms.count)")
        }
    }

}
