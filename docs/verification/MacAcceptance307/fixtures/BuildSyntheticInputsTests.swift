import Foundation
import XCTest
@testable import AIROOMCore

final class BuildSyntheticInputsTests: XCTestCase {
    private enum Scenario: String {
        case models = "qa-models"
        case recovery = "qa-recovery"
        case live = "qa-live"
    }

    func testPrepareFixture() throws {
        let env = ProcessInfo.processInfo.environment
        let scenario = try XCTUnwrap(Scenario(rawValue: env["QA307_CASE"] ?? "qa-models"))
        let base = URL(fileURLWithPath: try XCTUnwrap(env["QA279_UI"]), isDirectory: true)
        let fm = FileManager.default
        // Foundation can spell a resolved /private/tmp path as /tmp on macOS.
        // Inspect the directory itself so a symlink cannot point QA at an existing home.
        guard base.deletingLastPathComponent().path == "/private/tmp",
              base.lastPathComponent.hasPrefix("airoom-acceptance-ui."),
              try fm.attributesOfItem(atPath: base.path)[.type] as? FileAttributeType == .typeDirectory else {
            return XCTFail("Expected a fresh, isolated QA directory")
        }
        let home = base.appendingPathComponent(scenario.rawValue)
        let work = home.appendingPathComponent("fixture")
        let folder = home.appendingPathComponent("Library/Application Support/AIROOMNative")
        var settings = NativeSettings(workspacePath: work.path, userName: scenario == .recovery ? "QARecovery307" : "QA236")
        settings.checkForUpdates = false
        var members = MemberCard.defaults
        guard members.map(\.agent) == [.claude, .codex] else { return XCTFail("Unexpected default roster") }
        if scenario == .models {
            members.append(MemberCard(agent: MemberID(rawValue: "DeepSeek"), executor: .deepseek, name: "DeepSeek"))
            members.append(MemberCard(agent: MemberID(rawValue: "Gemini"), executor: .antigravity, name: "Gemini"))
        } else {
            settings.claudePath = base.appendingPathComponent("fixture-claude").path
            settings.codexPath = base.appendingPathComponent("fixture-codex").path
            guard fm.isExecutableFile(atPath: settings.claudePath), fm.isExecutableFile(atPath: settings.codexPath) else {
                return XCTFail("Install both local substitutes before preparing a recovery or live test")
            }
        }
        let conversations = members.map { Conversation(agent: $0.agent, draft: "") }
        var state = SavedState(settings: settings, conversations: conversations, members: members,
                               liveStage: LiveStageSettings(agentBodies: false))
        switch scenario {
        case .models:
            let codes = ["LIME3071", "MINT3072", "PEAR3073", "PLUM3074"]
            guard state.conversations.count == codes.count else { return XCTFail("Unexpected roster") }
            for (index, code) in codes.enumerated() {
                state.conversations[index].draft = "Synthetic local test. Please reply with only \(code). Do not open files or use tools."
            }
        case .recovery:
            state.conversations[0].draft = "seed307"
        case .live:
            let password = try XCTUnwrap(env["AIROOM_OBS_QA_PASSWORD"])
            guard !password.isEmpty, password.count <= 256 else { return XCTFail("Use a fresh one-time password") }
            state.liveStage.obs = OBSSettings(enabled: true, port: 4467, password: password, output: .record)
            state.liveShow.topic = "QA236"
            state.liveShow.maxTurns = 8
            state.liveShow.turnDelaySeconds = 4
        }

        let content = try JSONEncoder().encode(state)
        _ = try JSONDecoder().decode(SavedState.self, from: content)
        // Refuse to reuse an existing home, even if the previous state has already been encrypted.
        try fm.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: work, withIntermediateDirectories: false)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        if scenario == .models {
            try Data("Synthetic file for acceptance.".utf8).write(to: work.appendingPathComponent("sample.txt"), options: .withoutOverwriting)
        }
        try content.write(to: folder.appendingPathComponent("state.json"), options: .withoutOverwriting)
        print("Created synthetic \(scenario.rawValue) count \(state.members.count) rooms \(state.rooms.count)")
    }
}
