import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// The lounge and the schedules in the states of the reference pictures, on made-up data.
/// With AIROOM_SAMPLES they are written down.
@MainActor
final class LoungeSampleTests: XCTestCase {
    private var bench: RoomBench!
    override func tearDown() async throws { bench?.close() }

    private static func at(_ minute: Double) -> Date { SampleTestCase.now.addingTimeInterval(3_600 + minute * 60) }
    private static func said(_ number: Int, _ agent: MemberID?, _ body: String, _ minute: Double, _ change: (inout RoomEntry) -> Void = { _ in }) -> RoomEntry {
        var entry = RoomEntry(id: SampleTestCase.id(number), speaker: agent == nil ? .user : .assistant, agent: agent,
                              displayName: agent == nil ? "你" : agent == .claude ? "Claude Code" : "Codex", body: body, createdAt: at(minute))
        change(&entry)
        return entry
    }
    private static let chat = [
        said(11, nil, "今天要先做哪一件？", 12), said(12, .claude, "先把驗收跑完，其他的排後面。封面要不要換成夜景那張？", 13),
        said(13, .codex, "👍", 13) { $0.isReaction = true },
        RoomEntry(id: SampleTestCase.id(14), speaker: .system, displayName: "AIROOM", body: SystemNote.summaryCarried.text(), createdAt: at(14)),
        said(15, .codex, "我同意，順便把紀錄補齊。", 14)
    ]
    private static let meeting = [said(11, nil, "發版前還缺什麼？", 60), said(12, .claude, "缺一次完整的安裝測試。", 61), said(13, .codex, "文件的版本號還沒改。", 62)]

    private func open(_ title: String, _ entries: [RoomEntry], _ change: @escaping (inout TeamRoom) -> Void = { _ in }) async throws {
        var state = SampleTestCase.empty()
        var room = TeamRoom(id: SampleTestCase.id(1), title: title, entries: entries, updatedAt: Self.at(70))
        change(&room)
        state.rooms = [room, TeamRoom(id: SampleTestCase.id(2), title: "菜單文案", updatedAt: Self.at(-1_500))]
        bench = try await RoomBench("lounge", state: state)
    }

    func testEmpty() async throws {
        try await open("茶歇室", [])
        XCTAssertTrue(bench.list("entries").isEmpty)
        try await bench.sample("lounge-empty")
    }

    func testTalking() async throws {
        try await open("早上的茶歇", Self.chat) { room in
            room.lounge.phase = .talking
            room.lounge.questions = [LoungeQuestion(id: SampleTestCase.id(21), from: .claude, text: "封面要換成夜景那張嗎？", entryID: SampleTestCase.id(12))]
        }
        // A reply that runs when the app starts counts as cut off, so it begins afterwards.
        bench.host.state.archive.rooms[0].entries.append(Self.said(16, .claude, SystemNote.thinking.text(), 15) { $0.delivery = .inProgress })
        bench.host.activity.roomRunning = true
        try await bench.wait("running") { bench.value("isRunning") as? Bool == true && bench.list("entries").last?["state"] as? String == "replying" }
        try await bench.sample("lounge-talking")
    }

    func testPaused() async throws {
        try await open("早上的茶歇", Self.chat + [Self.said(16, .claude, "回覆到一半就斷了", 16) { $0.delivery = .failed }]) { room in
            room.lounge.phase = .paused
            room.lounge.reason = SystemNote.memberUnfinished.text("Claude Code")
        }
        XCTAssertEqual(bench.object("room")["phase"] as? String, "paused")
        try await bench.sample("lounge-paused")
    }

    func testHands() async throws {
        try await open("發版會議", Self.meeting) { room in
            room.lounge.style = .meeting
            room.lounge.phase = .awaitingHost
            room.lounge.hostPick = true
            room.lounge.meetingStartEntryID = SampleTestCase.id(11)
            room.lounge.reason = SystemNote.handRaised.text()
            room.lounge.hands = [MemberID.claude.rawValue: HandVote(want: 3, why: "想補充安裝測試要用哪台機器"), MemberID.codex.rawValue: HandVote(want: 0, why: "")]
        }
        XCTAssertEqual(bench.list("hands").count, 2)
        try await bench.sample("lounge-hands")
    }

    func testMinutes() async throws {
        let minutes = Self.said(14, .claude, "**決定**\n- 今天補一次完整安裝測試\n- 版本號由 Codex 改\n\n**待辦**\n- 安裝測試：Claude Code\n- 文件：Codex", 66) { $0.isMinutes = true }
        try await open("發版會議", Self.meeting + [minutes]) { room in
            room.lounge.style = .meeting
            room.lounge.phase = .summarizing
            room.lounge.hostPick = true
            room.lounge.meetingStartEntryID = SampleTestCase.id(11)
        }
        bench.host.activity.roomRunning = true
        bench.host.outlets.report(.roomProgress(.compressingContext))
        try await bench.wait("running") { bench.value("activity") != nil && bench.value("isRunning") as? Bool == true }
        XCTAssertEqual(bench.object("room")["phase"] as? String, "summarizing")
        XCTAssertEqual(bench.list("entries").last?["isMinutes"] as? Bool, true)
        try await bench.sample("lounge-minutes")
    }

    func testPicture() async throws {
        func picture(_ number: Int, _ prompt: String? = nil) -> RoomImage {
            RoomImage(attachment: ChatAttachment(id: SampleTestCase.id(number), fileName: "AIROOM-圖片.png", kind: .image, mediaType: "image/png", byteCount: 27_000), revisedPrompt: prompt)
        }
        try await open("封面", [
            Self.said(11, nil, "照這兩張的感覺，畫一張夜裡的茶館", 12) { $0.isImageRequest = true; $0.images = [picture(31), picture(32)] },
            Self.said(12, .codex, "一杯剛泡好的茶，背景是暖色的櫃檯。", 14) { $0.isImageRequest = true; $0.images = [picture(33, "A cup of tea on a warm counter at night")] }
        ])
        for (id, color) in [(31, (74, 88, 120)), (32, (86, 120, 92)), (33, (224, 146, 72))] as [(Int, (UInt8, UInt8, UInt8))] {
            try bench.host.state.persistence?.storeAttachment(TestPicture.png(96, color), id: SampleTestCase.id(id))
        }
        XCTAssertEqual((bench.list("entries")[0]["pictures"] as? [Any])?.count, 2)
        try await bench.sample("lounge-pictures")
    }

    // MARK: Schedules

    private static func schedules() -> SavedState {
        var state = SampleTestCase.empty()
        state.rooms = [TeamRoom(id: SampleTestCase.id(1), title: "早上的茶歇", updatedAt: at(0))]
        state.schedules = [
            ScheduledActivity(id: SampleTestCase.id(31), name: "早會", action: .roomMessage, text: "昨天做了什麼、今天要先做哪一件？各用一句話。", hour: 9, minute: 30, roomID: SampleTestCase.id(1)),
            ScheduledActivity(id: SampleTestCase.id(32), name: "喝水", action: .reminder, text: "站起來走走，順便裝水。", hour: 0, minute: 0, kind: .interval, intervalMinutes: 90, nextAt: at(90)),
            ScheduledActivity(id: SampleTestCase.id(33), name: "發版提醒", action: .reminder, text: "安裝檔的簽章再確認一次。", hour: 0, minute: 0, enabled: false, kind: .once, onceAt: at(-60))
        ]
        state.scheduleRuns = [
            ScheduleRun(id: SampleTestCase.id(41), scheduleID: SampleTestCase.id(31), name: "早會", at: at(-1_440), outcome: .failed, reason: SystemNote.scheduleRoomMissing.text()),
            ScheduleRun(id: SampleTestCase.id(42), scheduleID: SampleTestCase.id(32), name: "喝水", at: at(-90), outcome: .skipped, reason: SystemNote.schedulesPaused.text()),
            ScheduleRun(id: SampleTestCase.id(43), scheduleID: SampleTestCase.id(33), name: "發版提醒", at: at(-60), outcome: .done, reason: SystemNote.scheduleReminded.text())
        ]
        state.autoChat = AutoChatSettings(enabled: true, roomID: SampleTestCase.id(1), intervalMinutes: 180, dailyLimit: 3)
        return state
    }

    func testSchedules() async throws {
        // The next time of a daily one is a time of day, so the pictures would differ from place to place.
        let zone = NSTimeZone.default
        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "Asia/Taipei"))
        defer { NSTimeZone.default = zone }
        bench = try await RoomBench("schedules", state: SampleTestCase.empty())
        try await bench.sample("schedules-empty")
        bench.close()
        bench = try await RoomBench("schedules", state: Self.schedules())
        XCTAssertEqual(bench.list("schedules").count, 3)
        XCTAssertEqual(bench.list("runs").count, 3)
        try await bench.sample("schedules-list")
        bench.close()
        // The page opens the form for the schedule its key names.
        bench = try await RoomBench("schedules", key: SampleTestCase.id(31).uuidString, state: Self.schedules())
        try await bench.sample("schedules-form")
    }
}
