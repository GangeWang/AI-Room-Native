import Foundation
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

final class LoungeAutomationStoreTests: XCTestCase {
    @MainActor
    func testScheduleUsesOriginalRoomAfterSwitchAndOnlyOnceWhenIdle() async throws {
        let first = meetingRoom(), other = meetingRoom()
        let due = Date().addingTimeInterval(60)
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(
            text: #"{"action":"speak","body":"original room"}"#)))])
        let (fixture, store) = try await makeFixture(state: SavedState(rooms: [first, other]), runner: runner)
        let model = fixture.model
        model.lounge.selectRoom(other.id)
        model.automation.saveSchedule(name: "One delivery", text: "scheduled", kind: .once, hour: 0, minute: 0,
                                      onceAt: due, action: .roomMessage, target: .claude)
        XCTAssertEqual(model.automation.schedules.first?.roomID, other.id)
        model.lounge.selectRoom(first.id)
        fixture.activity.roomRunning = true
        model.automation.tick(now: due)
        XCTAssertTrue(model.automation.scheduleRuns.isEmpty)
        XCTAssertTrue(runner.requests.isEmpty)
        fixture.activity.roomRunning = false
        model.automation.tick(now: due.addingTimeInterval(1))
        try await waitFor { !model.activity.roomRunning }
        model.automation.tick(now: due.addingTimeInterval(2))
        XCTAssertEqual(model.lounge.activeRoom?.id, first.id)
        XCTAssertTrue(model.lounge.roomEntries().isEmpty)
        let saved = try store.load()
        XCTAssertEqual(saved.scheduleRuns.map(\.outcome), [.done])
        XCTAssertEqual(saved.rooms.first { $0.id == other.id }?.entries.filter { $0.speaker == .user }.map(\.body),
                       ["scheduled"])
        XCTAssertEqual(runner.requests.count, 1)
    }

    @MainActor
    func testScheduleFormKeepsEveryFieldWhenRejectedAndClearsOnlyOnSuccess() async throws {
        let (model, disk) = try await makeModel(state: SavedState(), runner: FakeCLIRunner([:]))
        let store = model.automation
        var form = ScheduleForm()
        form.action = .roomMessage
        form.target = .claude
        form.title = "Tea"
        form.hour = 9
        form.minute = 17
        form.kind = .interval
        form.interval = 75
        let limit = String(repeating: "茶", count: 8_000)
        for input in ["   ", limit + "！", "PASSWORD=correcthorse9"] {
            form.text = input
            let original = form
            form.save(in: store)
            XCTAssertTrue(form == original)
            XCTAssertTrue(store.schedules.isEmpty)
            XCTAssertTrue(try disk.load().schedules.isEmpty)
        }
        form.text = limit
        form.save(in: store)
        let item = try XCTUnwrap(try disk.load().schedules.first)
        XCTAssertTrue(item.text == limit)
        XCTAssertEqual(item.intervalMinutes, 75)
        XCTAssertTrue(form.title.isEmpty && form.text.isEmpty)
        form.edit(item)
        form.title = "Changed"
        form.kind = .once
        form.onceAt = .distantPast
        let invalid = form
        form.save(in: store)
        XCTAssertTrue(form == invalid)
        XCTAssertTrue(try disk.load().schedules == [item])
        form.onceAt = Date.now.addingTimeInterval(600)
        form.save(in: store)
        XCTAssertNil(form.editing)
        let saved = try disk.load().schedules
        XCTAssertEqual(saved.map(\.id), [item.id])
        XCTAssertEqual(saved.first?.name, "Changed")
        XCTAssertEqual(saved.first?.target, .claude)
    }

    @MainActor
    func testScheduleFormDoesNotRecreateAnItemDeletedDuringEditing() async throws {
        let (model, _) = try await makeModel(state: SavedState(), runner: FakeCLIRunner([:]))
        let store = model.automation
        var form = ScheduleForm()
        let stale = ScheduledActivity(name: "Old", action: .reminder, text: "Test", hour: 8, minute: 9)
        form.edit(stale)
        let original = form
        form.delete(stale.id, from: store)
        XCTAssertEqual(form, original)
        form.save(in: store)
        XCTAssertEqual(form, original)
        XCTAssertTrue(store.schedules.isEmpty)
    }

    @MainActor
    func testFailedScheduleWritePreservesTheFormAndThePreviousItem() async throws {
        let item = ScheduledActivity(name: "Old", action: .reminder, text: "Keep", hour: 8, minute: 9)
        let (model, disk) = try await makeModel(state: SavedState(schedules: [item]), runner: FakeCLIRunner([:]))
        let store = model.automation
        let file = disk.root.appendingPathComponent("state.aesgcm")
        try FileManager.default.moveItem(at: file, to: disk.root.appendingPathComponent("saved"))
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        try Data("blocked".utf8).write(to: file.appendingPathComponent("block"))
        var form = ScheduleForm()
        form.edit(item)
        form.title = "Unsaved"
        let draft = form
        form.save(in: store)
        XCTAssertEqual(form, draft)
        XCTAssertEqual(store.schedules, [item])
        form.delete(item.id, from: store)
        XCTAssertEqual(form, draft)
        XCTAssertEqual(store.schedules, [item])
        XCTAssertTrue(model.status.message?.contains("未儲存") == true)
    }

    @MainActor
    func testOneTimeScheduleSendsAndPersistsOnce() async throws {
        let now = Date()
        let room = meetingRoom()
        let schedule = once("Synthetic scheduled turn", roomID: room.id, at: now)
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(
            text: #"{"action":"speak","body":"Fixture scheduled reply"}"#)))])
        let (model, persistence) = try await makeModel(
            state: SavedState(rooms: [room], schedules: [schedule]), runner: runner)
        var hookRan = false
        model.automation.tick(now: now) { tick in
            XCTAssertEqual(tick, now)
            XCTAssertTrue(model.automation.scheduleRuns.isEmpty)
            hookRan = true
        }
        try await waitFor { !model.activity.roomRunning }
        model.automation.tick(now: now)
        XCTAssertTrue(hookRan)
        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertEqual(runner.requests.first?.access, .readOnly)
        let saved = try persistence.load()
        XCTAssertEqual(saved.scheduleRuns.map(\.outcome), [.done])
        XCTAssertEqual(saved.schedules.first?.enabled, false)
        XCTAssertEqual(saved.rooms.first?.entries.filter { $0.speaker == .user }.map(\.body), [schedule.text])
        XCTAssertTrue(saved.rooms.first?.entries.contains { $0.body == "Fixture scheduled reply" } == true)
    }

    @MainActor
    func testBusyRoomLeavesSchedulePendingUntilItMissesItsWindow() async throws {
        let now = Date()
        let room = meetingRoom()
        let schedule = once("Synthetic busy turn", roomID: room.id, at: now)
        let runner = FakeCLIRunner([:])
        let (fixture, _) = try await makeFixture(state: SavedState(rooms: [room], schedules: [schedule]), runner: runner)
        let model = fixture.model
        fixture.activity.roomRunning = true
        model.automation.tick(now: now)
        XCTAssertTrue(model.automation.scheduleRuns.isEmpty)
        XCTAssertEqual(model.automation.schedules.first?.enabled, true)
        fixture.activity.roomRunning = false

        model.automation.tick(now: now.addingTimeInterval(LocalAutomation.grace + 1))
        XCTAssertEqual(model.automation.scheduleRuns.map(\.outcome), [.skipped])
        XCTAssertTrue(model.automation.scheduleRuns.first?.reason.contains("忙碌") == true)
        XCTAssertEqual(model.automation.schedules.first?.enabled, false)
        XCTAssertTrue(runner.requests.isEmpty)
    }

    @MainActor
    func testARoomWithNobodyToAnswerKeepsTheDraftAndTheScheduleUntilSomeoneIsBack() async throws {
        let now = Date()
        let room = meetingRoom()
        let schedule = once("Synthetic waiting turn", roomID: room.id, at: now)
        var saved = SavedState(rooms: [room], schedules: [schedule])
        let index = try XCTUnwrap(saved.members.firstIndex { $0.agent == .claude })
        saved.members[index].enabled = false
        let runner = FakeCLIRunner([.claude: .init(result: .success(CLIRunResult(
            text: #"{"action":"speak","body":"Fixture reply"}"#)))])
        let (model, persistence) = try await makeModel(state: saved, runner: runner)

        // Nobody can answer: the composer keeps the draft and the schedule is not marked done.
        model.lounge.roomDraft = "Keep this draft"
        model.lounge.sendToRoom()
        XCTAssertEqual(model.status.message, "請先啟用至少一位成員")
        XCTAssertEqual(model.lounge.roomDraft, "Keep this draft")
        model.automation.tick(now: now)
        XCTAssertFalse(model.activity.roomRunning)
        XCTAssertTrue(model.automation.scheduleRuns.isEmpty)
        XCTAssertEqual(model.automation.schedules.first?.enabled, true)
        XCTAssertTrue(model.lounge.roomEntries().isEmpty)

        // The member is back within the grace period: the schedule goes out once.
        var member = try XCTUnwrap(model.archiveStore.archive.members.first { $0.agent == .claude })
        member.enabled = true
        model.updateMember(member)
        model.automation.tick(now: now.addingTimeInterval(30))
        try await waitFor { !model.activity.roomRunning }
        model.automation.tick(now: now.addingTimeInterval(31))
        XCTAssertEqual(runner.requests.count, 1)
        let stored = try persistence.load()
        XCTAssertEqual(stored.scheduleRuns.map(\.outcome), [.done])
        XCTAssertEqual(stored.rooms.first?.entries.filter { $0.speaker == .user }.map(\.body), [schedule.text])
    }

    @MainActor
    func testOnlyTheActiveLiveRoomReceivesScheduledMessagesDuringAShow() async throws {
        let now = Date()
        let lounge = meetingRoom()
        let live = TeamRoom(title: "Fixture live", participants: [.claude], isLiveRoom: true)
        let wrong = once("Other room", roomID: lounge.id, at: now)
        let right = once("Active live room", roomID: live.id, at: now)
        let runner = FakeCLIRunner([:])
        let (fixture, persistence) = try await makeFixture(
            state: SavedState(rooms: [lounge, live], schedules: [wrong, right], liveShow: LiveShowSettings(roomID: live.id)),
            runner: runner)
        let model = fixture.model

        fixture.activity.liveActive = true
        model.automation.tick(now: now)

        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(model.automation.scheduleRuns.map(\.scheduleID), [right.id])
        XCTAssertEqual(model.automation.schedules.map(\.enabled), [true, false])
        XCTAssertTrue(model.lounge.roomEntries().isEmpty)
        let saved = try persistence.load()
        let entry = try XCTUnwrap(saved.rooms.first(where: \.isLiveRoom)?.entries.first)
        XCTAssertEqual(entry.displayName, "定時主持")
        XCTAssertEqual(entry.body, right.text)
    }

    @MainActor
    func testIdleChatHonorsFreshQuotaThenUsesBothMembersWhenSampleExpires() async throws {
        let now = Date()
        let room = TeamRoom(title: "Fixture idle", participants: [.claude, .codex])
        let quota = AccountQuota(agent: .claude, checkedAt: now,
            windows: [QuotaWindow(id: "fixture", label: "Fixture", usedPercent: 100, resetsAt: nil)])
        let runner = FakeCLIRunner([
            .claude: .init(result: .success(CLIRunResult(text: "First fixture member"))),
            .codex: .init(result: .success(CLIRunResult(text: "Second fixture member"))),
        ])
        let (model, _) = try await makeModel(
            state: SavedState(rooms: [room], autoChat: AutoChatSettings(enabled: true, roomID: room.id)),
            runner: runner, quotaReader: FakeQuotaReader(result: quota))

        model.quotas.refresh(for: .claude)
        try await waitFor { !model.quotas.refreshing.contains(.claude) }
        model.automation.tick(now: now)
        model.automation.tick(now: now.addingTimeInterval(900))
        XCTAssertNil(model.automation.autoChat.lastFiredAt)
        XCTAssertTrue(runner.requests.isEmpty)

        let later = now.addingTimeInterval(901)
        model.automation.tick(now: later)
        try await waitFor { runner.requests.count == 2 && !model.activity.roomRunning }
        XCTAssertEqual(model.automation.autoChat.lastFiredAt, later)
        XCTAssertEqual(model.automation.autoChat.firedDays.values.reduce(0, +), 1)
        XCTAssertEqual(Set(runner.requests.map(\.agent)), Set([.claude, .codex]))
        XCTAssertEqual(model.lounge.roomEntries().map(\.delivery), [.completed, .completed])
    }

    @MainActor
    func testIdleChatWaitsForTheLastExhaustedWindowThenFiresAtReset() async throws {
        let now = Date()
        let reset = now.addingTimeInterval(60)
        let quota = AccountQuota(agent: .claude, checkedAt: now, windows: [
            QuotaWindow(id: "short", label: "Short", usedPercent: 100, resetsAt: now),
            QuotaWindow(id: "long", label: "Long", usedPercent: 100, resetsAt: reset)
        ])
        let room = TeamRoom(title: "Fixture idle", participants: [.claude, .codex])
        let runner = FakeCLIRunner([
            .claude: .init(result: .success(CLIRunResult(text: "First fixture member"))),
            .codex: .init(result: .success(CLIRunResult(text: "Second fixture member")))
        ])
        let (model, store) = try await makeModel(
            state: SavedState(rooms: [room], autoChat: AutoChatSettings(enabled: true, roomID: room.id)),
            runner: runner, quotaReader: FakeQuotaReader(result: quota))
        model.quotas.refresh(for: .claude)
        try await waitFor { !model.quotas.refreshing.contains(.claude) }
        let file = store.root.appendingPathComponent("state.aesgcm")
        let before = try Data(contentsOf: file)
        model.automation.tick(now: reset.addingTimeInterval(-1))
        XCTAssertNil(model.automation.autoChat.lastFiredAt)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), before)

        model.automation.tick(now: reset)
        XCTAssertEqual(model.automation.autoChat.lastFiredAt, reset)
        try await waitFor { runner.requests.count == 2 && !model.activity.roomRunning }
        XCTAssertEqual(runner.requests.count, 2)
        XCTAssertEqual(model.lounge.roomEntries().map(\.delivery), [.completed, .completed])
        XCTAssertEqual(try store.load().autoChat.firedDays.values.reduce(0, +), 1)
    }

    @MainActor
    func testLateImageSheetCannotSendToAnotherLoungeOrDiscardItsDraft() async throws {
        let a = TeamRoom(title: "First", participants: [.codex])
        let b = TeamRoom(title: "Second", participants: [.codex])
        let runner = FakeCLIRunner([:])
        let (model, disk) = try await makeModel(state: SavedState(rooms: [a, b]), runner: runner)
        let store = model.lounge
        store.selectRoom(a.id)
        let target = store.draftGeneration
        let file = disk.root.appendingPathComponent("input.png")
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l2UAAAAASUVORK5CYII="))
        try png.write(to: file)
        let ref = try XCTUnwrap(store.imageGeneration.pickImageReference(file))
        store.selectRoom(b.id)
        store.roomDraft = "Second draft"
        XCTAssertTrue(store.canGenerateImage)
        XCTAssertFalse(store.generateImage(request: "First", references: [ref], target: target))
        XCTAssertFalse(store.generateImage(request: " ", references: [ref], target: store.draftGeneration))
        XCTAssertEqual(store.roomDraft, "Second draft")
        XCTAssertFalse(store.roomRunning)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertThrowsError(try disk.loadAttachment(id: ref.id))
        XCTAssertTrue(try disk.load().rooms.allSatisfy { $0.entries.isEmpty })
    }

    @MainActor
    func testGeneratedPictureRemainsAnEncryptedRoomAttachment() async throws {
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l2UAAAAASUVORK5CYII="
        let payload = GeneratedImagePayload(itemID: "fixture-image", base64: png, revisedPrompt: "A fixture pixel")
        let runner = FakeCLIRunner([.codex: .init(
            result: .success(CLIRunResult(text: "Fixture art", images: [payload])), waitsForRelease: true)])
        defer { runner.requests.forEach { runner.release($0.id) } }
        let room = TeamRoom(title: "Fixture image", participants: [.codex])
        let (model, persistence) = try await makeModel(state: SavedState(rooms: [room]), runner: runner)
        let bytes = try XCTUnwrap(Data(base64Encoded: png))
        let file = persistence.root.appendingPathComponent("reference.png")
        try bytes.write(to: file)
        let reference = try XCTUnwrap(model.lounge.imageGeneration.pickImageReference(file))
        XCTAssertEqual(reference.preview, bytes)
        XCTAssertThrowsError(try persistence.loadAttachment(id: reference.id))

        XCTAssertTrue(model.lounge.canGenerateImage)
        model.lounge.roomDraft = "Draw a single fixture pixel."
        XCTAssertTrue(model.lounge.generateImage(request: model.lounge.roomDraft, references: [reference]))
        XCTAssertEqual(try persistence.loadAttachment(id: reference.id), bytes)
        XCTAssertEqual(model.lounge.roomDraft, "")
        XCTAssertFalse(model.lounge.canGenerateImage)
        try await waitFor { !runner.requests.isEmpty }

        let request = try XCTUnwrap(runner.requests.first)
        XCTAssertTrue(request.options.imageGeneration)
        XCTAssertEqual(request.access, .readOnly)
        let staged = try XCTUnwrap(request.options.attachments.first)
        XCTAssertEqual(staged.attachment, reference.image.attachment)
        XCTAssertEqual(try Data(contentsOf: staged.file), bytes)
        runner.release(request.id)
        try await waitFor { !model.activity.roomRunning }

        let entries = try XCTUnwrap(try persistence.load().rooms.first?.entries)
        let entry = try XCTUnwrap(entries.last)
        let image = try XCTUnwrap(entry.images.first)
        XCTAssertEqual(entries.first?.images, [reference.image])
        XCTAssertEqual(entry.delivery, .completed)
        XCTAssertEqual(image.revisedPrompt, "A fixture pixel")
        XCTAssertEqual(model.lounge.imageGeneration.imageData(image), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.file.deletingLastPathComponent().path))
    }

    @MainActor
    func testStopAllCancelsImageAndSettlesThePlaceholderWithoutRetry() async throws {
        let runner = FakeCLIRunner([.codex: .init(
            result: .success(CLIRunResult(text: "Fixture art")), waitsForRelease: true)])
        defer { runner.requests.forEach { runner.release($0.id) } }
        let room = TeamRoom(title: "Fixture image", participants: [.codex])
        let (model, persistence) = try await makeModel(state: SavedState(rooms: [room]), runner: runner)

        model.lounge.generateImage(request: "Draw the fixture.", references: [])
        try await waitFor { runner.requests.count == 1 }
        XCTAssertEqual(model.lounge.roomEntries().last?.delivery, .inProgress)
        model.stopAll()
        model.stopAll()
        XCTAssertEqual(model.lounge.roomEntries().last?.delivery, .interrupted)
        try await waitFor { !model.activity.anythingRunning }

        XCTAssertEqual(runner.cancellations, runner.requests.map(\.id))
        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertTrue(model.lounge.canGenerateImage)
        let entry = try XCTUnwrap(try persistence.load().rooms.first?.entries.last)
        XCTAssertEqual(entry.delivery, .interrupted)
        XCTAssertTrue(entry.images.isEmpty)
    }

    @MainActor
    func testOnlyUnacceptedImageCancellationCanBeRetried() async throws {
        let runner = FakeCLIRunner([.codex: .init(
            result: .success(CLIRunResult(text: "late")), waitsForRelease: true)])
        defer { runner.requests.forEach { runner.release($0.id) } }
        let room = TeamRoom(title: "Fixture image", participants: [.codex])
        let (model, store) = try await makeModel(state: SavedState(rooms: [room]), runner: runner)
        model.lounge.generateImage(request: "One image", references: [])
        try await waitFor { runner.requests.count == 1 }
        let id = try XCTUnwrap(runner.requests.first?.id)
        runner.declineNextCancellation()
        model.stopAll()
        XCTAssertEqual(runner.cancellations, [id])
        XCTAssertEqual(model.lounge.roomEntries().last?.delivery, .interrupted)
        model.stopAll()
        model.stopAll()
        // Check the synchronous retries before waiting for teardown. If the retry
        // never reached the runner, only the test's deferred release can unblock it.
        XCTAssertEqual(runner.cancellations, [id, id])
        guard runner.cancellations.count == 2 else { return }
        try await waitFor { !model.activity.anythingRunning }
        XCTAssertEqual(runner.cancellations, [id, id])
        XCTAssertEqual(try store.load().rooms.first?.entries.filter { $0.delivery == .interrupted }.count, 1)
        XCTAssertTrue(model.lounge.canGenerateImage)
    }

    @MainActor
    func testImageStoppedBeforeLaunchDoesNotStartARequest() async throws {
        let runner = FakeCLIRunner([.codex: .init(result: .success(CLIRunResult(text: "too late")))])
        let room = TeamRoom(title: "Fixture image", participants: [.codex])
        let (model, store) = try await makeModel(state: SavedState(rooms: [room]), runner: runner)
        model.lounge.generateImage(request: "Stop before launch", references: [])
        model.stopAll()
        model.stopAll()
        try await waitFor { !model.activity.anythingRunning }
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertTrue(runner.cancellations.isEmpty)
        XCTAssertEqual(try store.load().rooms.first?.entries.last?.delivery, .interrupted)
        XCTAssertTrue(model.lounge.canGenerateImage)
    }

    @MainActor
    func testRejectedScheduleWaitsQuietlyAndRecordsTheRightReasonWhenItExpires() async throws {
        let now = Date()
        let room = meetingRoom()
        let waiting = once("No recipient", roomID: room.id, at: now)
        let missed = once("Missed", roomID: room.id, at: now.addingTimeInterval(-LocalAutomation.grace - 1))
        var saved = SavedState(rooms: [room], schedules: [waiting, missed])
        let index = try XCTUnwrap(saved.members.firstIndex { $0.agent == .claude })
        saved.members[index].enabled = false
        let runner = FakeCLIRunner([:])
        let (model, store) = try await makeModel(state: saved, runner: runner)
        model.automation.tick(now: now)
        model.status.message = "Another action"
        model.automation.tick(now: now.addingTimeInterval(15))
        XCTAssertEqual(model.status.message, "Another action")
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertEqual(model.automation.scheduleRuns.map(\.scheduleID), [missed.id])
        model.automation.tick(now: now.addingTimeInterval(LocalAutomation.grace + 1))
        let runs = try store.load().scheduleRuns
        XCTAssertEqual(runs.map(\.outcome), [.skipped, .skipped])
        XCTAssertEqual(runs.last?.scheduleID, waiting.id)
        XCTAssertTrue(runs.last?.reason.contains("房間") == true)
        XCTAssertFalse(runs.last?.reason.contains("睡眠") == true)
        XCTAssertNotEqual(runs.first?.reason, runs.last?.reason)
        XCTAssertTrue(model.lounge.roomEntries().isEmpty)
    }

    @MainActor
    func testDailyRejectionIsReportedOncePerDayAndDoesNotReplaceLaterStatus() async throws {
        let calendar = Calendar.current
        let now = try XCTUnwrap(calendar.date(bySettingHour: 11, minute: 13, second: 0, of: .now))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: now))
        let room = meetingRoom()
        let daily = ScheduledActivity(name: "Daily fixture", action: .roomMessage, text: "Message",
                                      hour: 11, minute: 13, roomID: room.id)
        var saved = SavedState(rooms: [room], schedules: [daily])
        let index = try XCTUnwrap(saved.members.firstIndex { $0.agent == .claude })
        saved.members[index].enabled = false
        let (model, _) = try await makeModel(state: saved, runner: FakeCLIRunner([:]))
        model.automation.tick(now: now)
        XCTAssertTrue(model.status.message?.contains(daily.name) == true)
        model.status.message = "Later status"
        model.automation.tick(now: now.addingTimeInterval(15))
        XCTAssertEqual(model.status.message, "Later status")
        model.automation.tick(now: tomorrow)
        XCTAssertTrue(model.status.message?.contains(daily.name) == true)
        XCTAssertTrue(model.automation.scheduleRuns.isEmpty)
        XCTAssertEqual(model.automation.schedules.first?.enabled, true)
    }

    private func once(_ name: String, roomID: UUID, at: Date) -> ScheduledActivity {
        ScheduledActivity(name: name, action: .roomMessage, text: name, hour: 0, minute: 0,
                          roomID: roomID, kind: .once, onceAt: at)
    }

    private func meetingRoom() -> TeamRoom {
        var lounge = LoungeState(style: .meeting)
        lounge.handRaise = false
        return TeamRoom(title: "Fixture lounge", participants: [.claude], lounge: lounge)
    }

    @MainActor
    private func makeModel(state: SavedState, runner: FakeCLIRunner,
                           quotaReader: any AccountQuotaReading = FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        async throws -> (WorkbenchModel, LocalStateStore) {
        let (fixture, store) = try await makeFixture(state: state, runner: runner, quotaReader: quotaReader)
        return (fixture.model, store)
    }

    @MainActor
    private func makeFixture(state: SavedState, runner: FakeCLIRunner,
                           quotaReader: any AccountQuotaReading = FakeQuotaReader(result: AccountQuota(agent: .claude, windows: [])))
        async throws -> (WorkbenchFixture, LocalStateStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-lounge-\(UUID())", isDirectory: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let persistence = try LocalStateStore(root: root, protector: TestStateProtector())
        try persistence.save(state)
        let fixture = WorkbenchFixture(store: persistence, runner: runner, quotaReader: quotaReader)
        let model = fixture.model
        try await waitFor { model.lifecycle.host.isLoaded }
        XCTAssertEqual(model.archiveStore.storage, .saved)
        return (fixture, persistence)
    }

    @MainActor
    private func waitFor(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else {
                XCTFail("The fixture did not reach the expected state.")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
