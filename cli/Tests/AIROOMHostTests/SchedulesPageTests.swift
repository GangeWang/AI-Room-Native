import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// What the schedules page sends, and what every call on it does or refuses.
@MainActor
final class SchedulesPageTests: XCTestCase {
    private var bench: RoomBench!
    override func tearDown() async throws { bench?.close() }
    /// The members by the ids the client knows them by.
    private let claude: String = MemberID.claude.rawValue, codex: String = MemberID.codex.rawValue

    private static let room = SampleTestCase.id(1), first = SampleTestCase.id(31)

    private func open(_ change: @escaping (inout SavedState) -> Void = { _ in }) async throws {
        var state = SampleTestCase.empty()
        state.rooms = [TeamRoom(id: Self.room, title: "早上的茶歇", participants: [.claude, .codex])]
        state.schedules = [ScheduledActivity(id: Self.first, name: "喝水", action: .reminder, text: "站起來走走", hour: 15, minute: 30)]
        change(&state)
        bench = try await RoomBench("schedules", state: state)
    }
    private func form(_ change: [String: Any] = [:]) -> [String: Any] {
        ["name": "早會", "text": "今天先做什麼？", "action": "roomMessage", "kind": "daily", "hour": 9, "minute": 5, "intervalMinutes": 60, "target": codex].merging(change) { $1 }
    }
    private var schedules: [[String: Any]] { bench.list("schedules") }

    func testWhatItShows() async throws {
        try await open { state in
            state.schedulesPaused = true
            state.autoChat = AutoChatSettings(enabled: true, intervalMinutes: 180, dailyLimit: 3)
            state.dailyOpening.enabled = true
            state.schedules.append(ScheduledActivity(id: SampleTestCase.id(32), name: "一次", action: .roomMessage, text: "發版", hour: 0, minute: 0, enabled: false,
                                                     target: .claude, kind: .once, onceAt: SampleTestCase.now.addingTimeInterval(7_200)))
            state.scheduleRuns = (0..<25).map {
                ScheduleRun(id: SampleTestCase.id(100 + $0), scheduleID: Self.first, name: "第 \($0) 次", at: SampleTestCase.now, outcome: .skipped, reason: "排程已全部暫停，這次跳過。")
            }
            state.settings.language = .english
        }
        XCTAssertEqual(schedules.map { $0["name"] as? String }, ["喝水", "一次"])
        let next = try XCTUnwrap(schedules[0]["nextAt"] as? Double) / 1000
        XCTAssertTrue((0...86_400).contains(next - SampleTestCase.now.timeIntervalSince1970), "The next time counts from the workstation's clock.")
        XCTAssertNil(schedules[1]["nextAt"] as? Double, "It is switched off.")
        XCTAssertEqual(schedules[1]["target"] as? String, claude)
        XCTAssertEqual(bench.list("runs").count, 20)
        XCTAssertEqual(bench.list("runs")[0]["name"] as? String, "第 24 次")
        XCTAssertNotEqual(bench.list("runs")[0]["reason"] as? String, "排程已全部暫停，這次跳過。")
        XCTAssertEqual(bench.value("isPaused") as? Bool, true)
        XCTAssertEqual(bench.value("dailyOpening") as? Bool, true)
        XCTAssertEqual(bench.object("idleChat")["intervalMinutes"] as? Int, 180)
        XCTAssertEqual(bench.object("interval")["least"] as? Int, 5)
        XCTAssertEqual(bench.value("storage") as? String, "saved")
    }

    func testAddingChangingAndDeleting() async throws {
        try await open()
        try await bench.call("schedules.save", form())
        try await bench.wait("added") { schedules.count == 2 }
        let id = try XCTUnwrap(schedules[1]["id"] as? String)
        XCTAssertEqual(schedules[1]["target"] as? String, codex)
        XCTAssertEqual(bench.host.archive.schedules[1].roomID, Self.room, "It goes to the topic in front when it was made.")
        try await bench.call("schedules.save", form(["id": id, "kind": "interval", "intervalMinutes": 45, "target": NSNull()]))
        try await bench.wait("changed") { schedules[1]["kind"] as? String == "interval" && schedules[1]["nextAt"] as? Double != nil }
        XCTAssertEqual(schedules[1]["intervalMinutes"] as? Int, 45)
        let soon = Date.now.addingTimeInterval(3_600).timeIntervalSince1970 * 1000
        try await bench.call("schedules.save", form(["id": id, "kind": "once", "onceAt": soon]))
        try await bench.wait("once") { schedules[1]["kind"] as? String == "once" }
        try await bench.call("schedules.setOn", ["id": id, "isOn": false])
        try await bench.wait("off") { schedules[1]["isEnabled"] as? Bool == false }
        try await bench.call("schedules.delete", ["id": id])
        try await bench.wait("deleted") { schedules.count == 1 }
        let gone: [(String, [String: Any])] = [("save", form(["id": id])), ("setOn", ["id": id, "isOn": true]), ("delete", ["id": id])]
        for (name, with) in gone {
            let words = try await bench.refused("schedules." + name, with, code: name == "save" ? "failed" : "noSuchSchedule")
            XCTAssertTrue(words.contains("找不到原排程"), words)
        }
    }

    func testAFormThatIsNotTaken() async throws {
        try await open()
        let long = String(repeating: "字", count: 8_001)
        let mistakes: [[String: Any]] = [["name": "  "], ["text": ""], ["text": long], ["hour": 24], ["kind": "once", "onceAt": 1_000], ["kind": "once"]]
        for wrong in mistakes {
            try await bench.refused("schedules.save", form(wrong), code: "failed")
        }
        XCTAssertEqual(schedules.count, 1)
        bench.host.state.storageAvailable = false
        try await bench.refused("schedules.save", form(), code: "failed")
        let first: String = Self.first.uuidString
        let blocked: [(String, [String: Any])] = [
            ("setOn", ["id": first, "isOn": false]), ("delete", ["id": first]), ("pauseAll", ["isOn": true]),
            ("setDailyOpening", ["isOn": true]), ("setIdleChat", ["isOn": true, "intervalMinutes": 60, "dailyLimit": 1])
        ]
        for (name, with) in blocked {
            try await bench.refused("schedules." + name, with, code: "closed")
        }
    }

    func testSwitchesForEverything() async throws {
        try await open()
        try await bench.call("schedules.pauseAll", ["isOn": true])
        try await bench.call("schedules.setDailyOpening", ["isOn": true])
        try await bench.call("schedules.setIdleChat", ["isOn": true, "intervalMinutes": 240, "dailyLimit": 4])
        try await bench.wait("all") {
            bench.value("isPaused") as? Bool == true && bench.value("dailyOpening") as? Bool == true && bench.object("idleChat")["dailyLimit"] as? Int == 4
        }
        XCTAssertEqual(bench.host.archive.dailyOpening.roomID, Self.room)
        XCTAssertEqual(bench.host.archive.autoChat.roomID, Self.room)
        bench.host.activity.liveActive = true
        try await bench.refused("schedules.setIdleChat", ["isOn": false, "intervalMinutes": 240, "dailyLimit": 4], code: "live")
    }

    /// The trigger waits and the owner is told; nothing is lost. A reminder shows its own words.
    func testARoomThatTakesNothingAndAReminder() async throws {
        let now = SampleTestCase.now
        try await open { state in
            state.rooms[0].participants = []
            state.schedules = [
                ScheduledActivity(id: Self.first, name: "早會", action: .roomMessage, text: "開始", hour: 0, minute: 0, roomID: Self.room, kind: .once, onceAt: now),
                ScheduledActivity(id: SampleTestCase.id(32), name: "喝水", action: .reminder, text: "站起來走走", hour: 0, minute: 0, kind: .once, onceAt: now)
            ]
        }
        bench.host.automation.tick(now: now.addingTimeInterval(1))
        try await bench.wait("told") { bench.notices.count == 2 && bench.list("runs").count == 1 }
        XCTAssertTrue(bench.notices[0].contains("早會"), bench.notices[0])
        XCTAssertEqual(bench.notices[1], "排程提醒 · 喝水：站起來走走")
        XCTAssertEqual(schedules[0]["isEnabled"] as? Bool, true, "Still waiting.")
        XCTAssertEqual(schedules[1]["isEnabled"] as? Bool, false)
    }
}
