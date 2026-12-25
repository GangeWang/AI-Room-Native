import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative
import AIROOMWording

@MainActor
final class MemberPresentationTests: XCTestCase {
    func testProposalNoticeRetainsMemberAndEntryOrderWithoutChangingSavedOrigins() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("member-output-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = try LocalStateStore(root: root, protector: TestStateProtector())
        let reply = #"{"memories":["First item","Second item"]}"#
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(text: reply)))])
        let status = WorkbenchStatus()
        let archive = ArchiveStore(persistence: disk, runner: runner, status: status)
        let topic = Conversation(agent: .claude, title: "Tea", messages: [ChatMessage(role: .assistant, body: "Hi")])
        var saved = SavedState(conversations: [topic])
        let index = try XCTUnwrap(saved.members.firstIndex { $0.agent == .claude })
        saved.members[index].name = "Fixture 乙"
        archive.acceptLoadedState(saved)
        var titles: [String] = [], bodies: [String] = []
        let store = MemberLifeStore(archiveStore: archive, activity: AgentActivity(), status: status,
                                    runner: runner, workspace: root) { title, body in
            titles.append(title)
            bodies.append(body)
        }
        store.proposeMemories(topicID: topic.id)
        let deadline = ContinuousClock.now + .seconds(5)
        while !store.proposingMemory.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(store.proposingMemory.isEmpty)
        XCTAssertEqual(status.message, "Fixture 乙 提議了 2 條記憶，到「成員」頁確認。")
        XCTAssertEqual(titles, ["Fixture 乙 提議了新的記憶"])
        XCTAssertEqual(bodies, ["First item\nSecond item"])
        let recorded = try XCTUnwrap(try disk.load().members.first { $0.agent == .claude })
        XCTAssertEqual(recorded.memoryProposals.map(\.text), ["First item", "Second item"])
        XCTAssertEqual(recorded.memoryProposals.map(\.origin), ["Fixture 乙 · 話題「Tea」", "Fixture 乙 · 話題「Tea」"])
    }

    func testSuspensionAndImageFailuresKeepTheOriginalMessages() {
        let en = MemberPresentation(language: .english)
        let zh = MemberPresentation(language: .zhTW)
        XCTAssertEqual(en.text(.proposalBlocked), "The memory proposal was not written: storage is unavailable. Restore saving and try again.")
        XCTAssertEqual(zh.text(.proposalBlocked), "記憶提議沒有寫入：存檔目前無法使用，請先恢復存檔再試一次。")
        XCTAssertEqual(zh.text(.busy(.codex)), "這位成員正在工作，請先停止。")
        XCTAssertEqual(en.text(.imported(count: 3, disabled: 1)),
                       "Import complete. Disabled entries over the active limit: 1. Shorten them before enabling them again.")
        XCTAssertEqual(zh.text(.imported(count: 3, disabled: 1)), "已匯入；其中 1 條超過啟用上限，先關閉保存，精簡後可再打開。")
        XCTAssertEqual(zh.text(.imported(count: 2, disabled: 0)), "已匯入 2 條記憶。")
        XCTAssertEqual(MemberPresentation(language: .zhTW).imageFailure(.unreadableOrTooLarge(maxBytes: 8 * 1_048_576)), "圖片需在 8 MB 以內。")
        XCTAssertEqual(MemberPresentation(language: .zhTW).imageFailure(.unsupportedImage), "只支援 PNG、JPG 或 WebP 圖片。")
    }
}
