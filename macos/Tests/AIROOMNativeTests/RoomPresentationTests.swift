import Foundation
import XCTest
import AIROOMCore
@testable import AIROOMNative
import AIROOMWording

@MainActor
final class RoomPresentationTests: XCTestCase {
    private let zh = RoomPresentation(language: .zhTW)
    private let en = RoomPresentation(language: .english)

    private func fixture(runner: FakeCLIRunner = FakeCLIRunner([:]),
                         notify: @escaping @MainActor (String, String) -> Void = { _, _ in }) throws
        -> (lounge: LoungeStore, archive: ArchiveStore, status: WorkbenchStatus, disk: LocalStateStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("room-output-\(UUID())")
        let disk = try LocalStateStore(root: root, protector: TestStateProtector())
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let status = WorkbenchStatus()
        let archive = ArchiveStore(persistence: disk, runner: runner, status: status)
        let room = TeamRoom(title: "Tea", participants: [.claude, .codex])
        archive.acceptLoadedState(SavedState(rooms: [room]))
        try archive.saveArchive()
        let lounge = LoungeStore(archiveStore: archive, activity: AgentActivity(), status: status,
                                 runner: runner, workspace: root, notify: notify)
        return (lounge, archive, status, disk)
    }

    func testAnExportedRoomReadsLikeThePageAndLeavesTheSaveAlone() throws {
        let (lounge, archive, _, _) = try fixture()
        var state = archive.archive
        state.rooms[0].title = "討論室 2"
        state.rooms[0].entries = [
            RoomEntry(speaker: .user, displayName: "你", body: "你已停止討論。"),
            RoomEntry(speaker: .assistant, agent: .codex, displayName: "小茶", body: "已停止，這則回覆沒有轉交。", delivery: .interrupted),
            RoomEntry(speaker: .system, displayName: "AIROOM", body: "本次討論已自然結束。")]
        archive.acceptLoadedState(state)
        let saved = archive.archive
        let chinese = lounge.roomMarkdown()
        XCTAssertTrue(chinese.hasPrefix("# 討論室 2\n\n_匯出於 "), chinese)
        XCTAssertTrue(chinese.contains("已停止，這則回覆沒有轉交。"))

        state.settings.language = .english
        archive.acceptLoadedState(state)
        let english = lounge.roomMarkdown()
        XCTAssertTrue(english.hasPrefix("# Discussion 2\n\n_Exported "), english)
        XCTAssertTrue(english.contains("**You** ("))
        XCTAssertTrue(english.contains("\n你已停止討論。\n"), "the owner's own words")
        XCTAssertTrue(english.contains("**小茶** (not finished) ("))
        XCTAssertTrue(english.contains("Stopped. This reply was not passed on."), english)
        XCTAssertTrue(english.contains("*— The discussion has ended. —*"), english)
        XCTAssertEqual(archive.archive.rooms, saved.rooms)
    }

    func testReferenceErrorsUseCurrentLanguageAfterRestoreWithoutWriting() throws {
        let (lounge, archive, status, disk) = try fixture()
        let original = try disk.load()
        let engine = lounge.session.images
        let large = Data(count: 5 * 1_048_576 + 1)
        func check(_ unreadable: String, _ unsupported: String, _ oversized: String) {
            status.message = nil
            XCTAssertNil(engine.pickReference(disk.root.appendingPathComponent("missing.png")))
            XCTAssertEqual(status.message, unreadable)
            XCTAssertNil(engine.storeReference(Data("text".utf8), fileName: "tea.png"))
            XCTAssertEqual(status.message, unsupported)
            XCTAssertNil(engine.storeReference(large, fileName: "large.png"))
            XCTAssertEqual(status.message, oversized)
            XCTAssertNil(engine.storeReference(nil, fileName: "unreadable.png"))
            XCTAssertEqual(status.message, unreadable)
        }
        check("無法讀取參考圖片，請確認檔案存在且可讀取。", "參考圖片只支援 PNG、JPG 或 WebP。", "參考圖片需在 5 MB 以內。")
        var restored = original
        restored.settings.language = .english
        archive.acceptLoadedState(restored)
        check("Cannot read the reference image. Check that the file exists and is readable.",
              "Reference images must be PNG, JPG or WebP.", "Reference images must be 5 MB or smaller.")
        XCTAssertTrue(try disk.load() == original)
        XCTAssertEqual(en.text(.rejected(.oversizedReference(maxBytes: 7 * 1_048_576))),
                       "Reference images must be 7 MB or smaller.")
    }

    func testScheduleStatusNotificationAndSavedRunUseSeparatePayloads() throws {
        var messages: [(String, String)] = []
        let (lounge, archive, status, disk) = try fixture { messages.append(($0, $1)) }
        let quotas = AccountQuotas(state: archive.state, reader: FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        let scheduler = lounge.session.makeAutomation(activeRoomID: { archive.archive.rooms.first?.id },
                                                       enqueueLive: { _, _ in false }, quotas: quotas)
        let due = Date.now.addingTimeInterval(60)
        for memory in [false, true] {
            archive.state.storageAvailable = false
            archive.state.memoryOnly = memory
            XCTAssertFalse(scheduler.saveSchedule(name: "Tea", text: "Break", hour: 12, minute: 0, action: .reminder, target: nil))
            XCTAssertEqual(status.message, memory ? "目前只在記憶體中編輯，無法建立或修改排程。" : "存檔暫時無法使用，無法變更排程。")
        }
        archive.acceptLoadedState(try disk.load())
        XCTAssertTrue(scheduler.saveSchedule(name: "Tea 🍵", text: "One\nTwo", kind: .once, hour: 12, minute: 0,
                                             onceAt: due, action: .reminder, target: nil))
        scheduler.tick(now: due)
        scheduler.tick(now: due.addingTimeInterval(1))
        XCTAssertEqual(status.message, "排程提醒 · Tea 🍵：One\nTwo")
        XCTAssertEqual(messages.map(\.0), ["排程提醒 · Tea 🍵"])
        XCTAssertEqual(messages.map(\.1), ["One\nTwo"])
        let saved = try disk.load()
        XCTAssertEqual(saved.scheduleRuns.map(\.reason), ["已提醒。"])
        XCTAssertEqual(saved.schedules.first?.text, "One\nTwo")
        XCTAssertEqual(en.text(.rejected(.scheduleRefused(name: "Tea 🍵"))),
                       "The room did not accept “Tea 🍵”. Check that a participant is enabled.")
    }

    func testRoundtableUsesLimitAndMemberCountFromTheEngine() throws {
        let (lounge, archive, status, disk) = try fixture()
        let roundtable = lounge.session.makeRoundtable()
        func rejected(_ text: String, _ message: String) {
            status.message = nil
            XCTAssertNil(roundtable.open(title: "Test", kind: .review, material: text, attachments: [],
                                          members: [.claude], lead: .claude, peerReview: false))
            XCTAssertEqual(status.message, message)
        }
        rejected("", "請寫下材料或要求。")
        rejected("Tea", "圓桌至少需要兩位已啟用的成員。")
        let long = String(repeating: "茶", count: 20_001)
        rejected(long, "材料超過 20,000 字，請縮短後再開始。")
        archive.state.archive.settings.language = .english
        rejected(long, "Material exceeds 20,000 characters. Shorten it before starting.")
        XCTAssertEqual(en.text(.rejected(.materialTooLong(limit: 12_345))),
                       "Material exceeds 12,345 characters. Shorten it before starting.")
        XCTAssertTrue(en.text(.rejected(.peerReviewTooLong)).hasPrefix("The peer-review prompt exceeds 30,000"))
        XCTAssertTrue(try disk.load().roundtableTopics.isEmpty)
    }

    func testFailureDetailsAndCleanupListsRemainDistinct() {
        let error = NSError(domain: "Fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "Error · 17"])
        XCTAssertEqual(zh.text(.failure(error)), "Error · 17")
        XCTAssertEqual(en.text(.scheduleSaveFailed(error)), "Schedule not saved · Error · 17")
        XCTAssertEqual(zh.text(.imageSaveFailed(error)), "無法儲存本機對話紀錄 · Error · 17")
        XCTAssertEqual(zh.text(.imageCleanupFailed(remaining: ["A", "B"])), "無法清除本次新增的附件 · A, B")
        XCTAssertEqual(en.text(.roundtableSaveFailed(error, remaining: [])), "Could not save local conversations: Error · 17")
        XCTAssertEqual(en.text(.roundtableSaveFailed(error, remaining: ["B", "A"])),
                       "Could not save local conversations: Error · 17\nCould not remove the newly added attachments: B, A")
        XCTAssertEqual(zh.text(.summaryFailed(error)), "摘要沒有完成: Error · 17")
        XCTAssertEqual(zh.text(.memberChatFailed(member: "GPT", cause: error)), "GPT 的日常發言沒有完成：Error · 17")
    }

    func testSummaryProgressIsClearedAfterTheRunnerFails() async throws {
        let problem = NSError(domain: "Fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "Summary denied"])
        let runner = FakeCLIRunner([.claude: .init(result: .failure(problem))])
        let (lounge, archive, status, disk) = try fixture(runner: runner)
        let input = RoomEntry(speaker: .user, displayName: "Owner", body: "Tea")
        archive.state.archive.rooms[0].entries = [input]
        lounge.compressRoom()
        XCTAssertEqual(lounge.loungeActivity, "正在壓縮上下文……")
        let deadline = ContinuousClock.now + .seconds(5)
        while lounge.session.isRunning && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(lounge.session.isRunning)
        XCTAssertNil(lounge.loungeActivity)
        XCTAssertEqual(status.message, "摘要沒有完成: Summary denied")
        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertEqual(try disk.load().rooms.first?.entries.map(\.body), ["Tea"])
    }

    func testLoungeTitlesAndProgressKeepTheirPreviousText() {
        XCTAssertEqual(zh.title(.question(member: "A 乙")), "A 乙 問你")
        XCTAssertEqual(zh.title(.imageReady(member: "B")), "B 畫好了")
        XCTAssertEqual(zh.title(.waitingForOwner), "茶歇室在等你")
        XCTAssertEqual(zh.title(.roundtableReady), "圓桌準備完成")
        XCTAssertEqual(zh.title(.minutesReady), "會議紀要已整理")
        XCTAssertEqual(zh.progress(.compressingContext), "正在壓縮上下文……")
        XCTAssertEqual(zh.progress(.summarizingPreviousTopic), "正在整理上一個話題的摘要……")
        XCTAssertEqual(en.text(.rejected(.noEnabledMember)), "Enable at least one agent first.")
        XCTAssertEqual(zh.text(.rejected(.noEnabledMember)), "請先啟用至少一位成員")
        XCTAssertEqual(en.text(.rejected(.invalidDeliberationMessage)), "Enter a message of 1 to 8,000 characters.")
    }
}
