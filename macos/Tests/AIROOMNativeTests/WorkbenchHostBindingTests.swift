import AppKit
import Combine
import Foundation
import XCTest
import AIROOMCore
@testable import AIROOMNative
import AIROOMWording

@MainActor
final class WorkbenchHostBindingTests: XCTestCase {
    private func loaded(runner: FakeCLIRunner = FakeCLIRunner([:])) async throws -> (WorkbenchModel, LocalStateStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStateStore(root: root, protector: TestStateProtector())
        let rooms = [TeamRoom(title: "Stage", participants: [.claude], isLiveRoom: true),
                     TeamRoom(title: "Lounge A", participants: [.claude]),
                     TeamRoom(title: "Lounge B", participants: [.codex])]
        try store.save(SavedState(rooms: rooms))
        let model = WorkbenchModel(store: store, startsBackgroundWork: false, runner: runner)
        let deadline = ContinuousClock.now + .seconds(5)
        while !model.lifecycle.host.isLoaded {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(model.archiveStore.storage, .saved)
        XCTAssertEqual(model.lounge.activeRoom?.id, rooms[1].id)
        return (model, store)
    }

    func testStoresUseHostInstancesAndTheLiveComposer() async throws {
        let (model, _) = try await loaded()
        let host = model.lifecycle.host
        XCTAssertTrue(host.isLoaded)
        XCTAssertTrue(host.live === model.live.session.engine)
        XCTAssertTrue(host.commands === model.commandRoom.hub)
        XCTAssertTrue(host.quotas === model.quotas.accounts)
        XCTAssertTrue(host.loungeSession === model.lounge.session)
        XCTAssertTrue(host.projectSession === model.projectFlow.session)
        XCTAssertTrue(host.modelCatalogs === model.modelCatalogs.service)
        XCTAssertTrue(host.cliAccounts === model.cliAccounts.service)
        model.desk.chatDrafts[.claude] = "unsaved"
        XCTAssertEqual(host.draft(for: .claude), "unsaved")
        host.setDraft("from host", for: .codex)
        XCTAssertEqual(model.desk.chatDrafts[.codex], "from host")
    }

    func testAutomationTracksTheVisibleLoungeAndNotifiesBeforeSelection() async throws {
        let (model, store) = try await loaded()
        let rooms = model.lounge.loungeRooms
        let first = try XCTUnwrap(rooms.first?.id)
        let last = try XCTUnwrap(rooms.last?.id)
        XCTAssertNotEqual(first, last)
        var observed: [UUID?] = []
        let subscription = model.lounge.objectWillChange.sink { observed.append(model.lounge.activeRoom?.id) }
        model.lounge.selectRoom(last)
        XCTAssertEqual(observed.first ?? nil, first)
        XCTAssertEqual(model.lifecycle.host.selectedRoomID, last)
        model.automation.configureDailyOpening(enabled: true)
        XCTAssertEqual(try store.load().dailyOpening.roomID, last)

        model.lifecycle.host.selectRoom(first)
        XCTAssertEqual(model.lounge.activeRoom?.id, first)
        model.lounge.createRoom(carryOver: false)
        let new = try XCTUnwrap(model.lounge.activeRoom?.id)
        XCTAssertFalse(rooms.contains { $0.id == new })
        model.automation.configureDailyOpening(enabled: true)
        XCTAssertEqual(try store.load().dailyOpening.roomID, new)
        withExtendedLifetime(subscription) {}
    }

    func testRestoreDropsCachedMemberImageEvenWhenAttachmentIDIsUnchanged() async throws {
        func png(width: Int) throws -> Data {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 2,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            for x in 0..<width {
                for y in 0..<2 { bitmap.setColor(.red, atX: x, y: y) }
            }
            return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        }

        let (model, store) = try await loaded()
        let images = model.archiveStore.memberImages
        var member = try XCTUnwrap(model.archiveStore.card(.claude))
        let first = try png(width: 3)
        let replacement = try png(width: 7)
        let attachment = ChatAttachment(fileName: "avatar.png", kind: .image, mediaType: "image/png",
                                        byteCount: first.count)
        try store.storeAttachment(first, id: attachment.id)
        member.avatar = attachment
        member.name = "Saved card"
        model.updateMember(member)
        let backup = try store.backup()
        let cached = try XCTUnwrap(images.avatarSource(.claude))
        XCTAssertTrue(cached.isUploadedAvatar)
        XCTAssertEqual(cached.image.representations.first?.pixelsWide, 3)

        member.name = "Current card"
        model.updateMember(member)
        // Backups contain metadata. Replace only the encrypted bytes in this disposable store.
        try store.storeAttachment(replacement, id: attachment.id)
        XCTAssertTrue(images.avatarSource(.claude)?.image === cached.image)
        XCTAssertEqual(model.archiveStore.card(.claude)?.name, "Current card")

        model.restore(from: backup)
        XCTAssertEqual(model.archiveStore.card(.claude)?.name, "Saved card")
        XCTAssertEqual(model.archiveStore.card(.claude)?.avatar?.id, attachment.id)
        let restored = try XCTUnwrap(images.avatarSource(.claude))
        XCTAssertTrue(restored.isUploadedAvatar)
        XCTAssertFalse(restored.image === cached.image)
        XCTAssertEqual(restored.image.representations.first?.pixelsWide, 7)
        XCTAssertTrue(images.avatarSource(.claude)?.image === restored.image)
    }

    func testHostRestoreResetsMacEditorsBeforeDeskPublishesRestoredDrafts() async throws {
        let (model, store) = try await loaded()
        let original = model.lounge.activeRoom?.id
        let backup = try store.backup()
        let other = try XCTUnwrap(model.lounge.loungeRooms.last?.id)
        model.lounge.selectRoom(other)
        model.lounge.roomDraft = "old topic"
        model.lounge.roomTarget = .claude
        model.lounge.answeringQuestionID = UUID()
        model.roundtable.selectedRoundtableID = UUID()
        model.projectFlow.selectedFlowID = UUID()
        let generation = model.lounge.draftGeneration
        let oldTarget = model.desk.inputTarget(for: .claude)
        model.desk.chatDrafts[.claude] = "old input"
        var seenDuringReload = false
        let token = model.desk.objectWillChange.sink {
            if model.desk.inputTarget(for: .claude) != oldTarget && model.desk.chatDrafts[.claude] == "old input" {
                seenDuringReload = true
                XCTAssertEqual(model.lounge.activeRoom?.id, original)
                XCTAssertEqual(model.lounge.roomDraft, "")
                XCTAssertNil(model.projectFlow.selectedFlowID)
                XCTAssertNil(model.roundtable.selectedRoundtableID)
            }
        }
        model.lifecycle.host.restore(from: .backup(backup))
        XCTAssertTrue(seenDuringReload)
        XCTAssertEqual(model.lounge.draftGeneration, generation + 1)
        XCTAssertNil(model.lounge.roomTarget)
        XCTAssertNil(model.lounge.answeringQuestionID)
        XCTAssertEqual(model.desk.chatDrafts[.claude] ?? "", "")
        XCTAssertEqual(model.desk.inputTarget(for: .claude).generation, oldTarget.generation + 1)
        XCTAssertEqual(model.lifecycle.host.selectedRoomID, original)
        withExtendedLifetime(token) {}
    }

    func testPresentationOpensUpgradedProjectAndClearsBothProgressIndicators() async throws {
        let (model, _) = try await loaded()
        let callbacks = model.lifecycle.host.outlets
        let id = UUID()
        callbacks.selectProject(id)
        XCTAssertEqual(model.projectFlow.selectedFlowID, id)
        callbacks.report(.projectProgress(.stage(.planning(lead: "A"))))
        XCTAssertEqual(model.projectFlow.flowActivity, ProjectPresentation(language: .zhTW).progress(.stage(.planning(lead: "A"))))
        callbacks.report(.roomProgress(.compressingContext))
        XCTAssertEqual(model.lounge.loungeActivity, "正在壓縮上下文……")
        model.preferences.setLanguage(.english)
        XCTAssertEqual(model.lounge.loungeActivity, "Compressing context…")
        XCTAssertEqual(model.projectFlow.flowActivity, "A is drafting the plan…")
        callbacks.report(.roomProgress(nil))
        callbacks.report(.projectProgress(nil))
        XCTAssertNil(model.lounge.loungeActivity)
        XCTAssertNil(model.projectFlow.flowActivity)
        for language in [InterfaceLanguage.zhTW, .english] {
            model.preferences.setLanguage(language)
            callbacks.report(.room(.rejected(.unreadableReference)))
            XCTAssertEqual(model.status.message, RoomPresentation(language: language).text(.rejected(.unreadableReference)))
            callbacks.report(.project(nil))
            XCTAssertNil(model.status.message)
        }
        callbacks.report(.live(.missingBody))
        XCTAssertEqual(model.status.message, "Could not find airoom-body. AI Room will control the avatar.")
    }

    func testReportsAndNotificationsKeepTheirOriginalDestinations() {
        let status = WorkbenchStatus()
        let archive = ArchiveStore(persistence: nil, runner: FakeCLIRunner([:]), status: status)
        var titles: [String] = []
        var bodies: [String] = []
        let callbacks = WorkbenchPresentation(archive, status: status, notify: {
            titles.append($0)
            bodies.append($1)
        }).outlets
        callbacks.notify(.desk(.reply(member: "Tea", text: "123")))
        callbacks.notify(.room(.question(member: "A"), "456"))
        callbacks.notify(.project(.completed(project: "789")))
        XCTAssertEqual(titles, ["Tea 回覆了", "A 問你", "專案完成"])
        XCTAssertEqual(bodies, ["123", "456", "789"])
        XCTAssertNil(status.message)
        callbacks.report(.room(.reminder(name: "Tea", text: "123")))
        XCTAssertEqual(status.message, "排程提醒 · Tea：123")
        XCTAssertEqual(bodies.count, 3)
        archive.state.archive.settings.language = .english
        callbacks.notify(.desk(.reply(member: "Tea", text: "原文 1")))
        callbacks.notify(.room(.question(member: "A"), "原文 2"))
        callbacks.notify(.project(.completed(project: "原文 3")))
        XCTAssertEqual(Array(titles.suffix(3)), ["Tea replied", "A has a question", "Project complete"])
        XCTAssertEqual(Array(bodies.suffix(3)), ["原文 1", "原文 2", "原文 3"])
        callbacks.report(.room(.reminder(name: "Tea", text: "原文 4")))
        XCTAssertEqual(status.message, "Reminder · Tea: 原文 4")
    }

    /// An added member's ID is a random code, and a built-in one keeps its ID after being renamed.
    func testLiveReportsCallMembersByTheNameOnTheirCard() throws {
        let status = WorkbenchStatus()
        let archive = ArchiveStore(persistence: nil, runner: FakeCLIRunner([:]), status: status)
        let callbacks = WorkbenchPresentation(archive, status: status, notify: { _, _ in }).outlets
        let added = MemberID(rawValue: "m-3fa2b1")
        archive.state.archive.addMember(MemberCard(agent: added, executor: .codex, name: "小茶"))
        let codex = try XCTUnwrap(archive.state.archive.members.firstIndex { $0.agent == .codex })
        archive.state.archive.members[codex].name = "阿寇"
        for (member, name) in [(added, "小茶"), (.codex, "阿寇"), (.claude, "Claude Code")] {
            archive.state.archive.settings.language = .zhTW
            callbacks.report(.live(.quotaExhausted(member)))
            XCTAssertEqual(status.message, "\(name) 的官方額度已用盡，直播已暫停。")
            callbacks.report(.live(.replyFailed(member)))
            XCTAssertEqual(status.message, "直播已停止，因為 \(name) 的回覆沒有成功完成。請檢查帳號及連線。")
            archive.state.archive.settings.language = .english
            callbacks.report(.live(.quotaExhausted(member)))
            XCTAssertEqual(status.message, "Show paused. \(name) ran out of quota.")
            callbacks.report(.live(.replyFailed(member)))
            XCTAssertEqual(status.message, "Show stopped because \(name) did not finish replying. Check the account and connection.")
        }
    }

    func testKeepingTheRunnerAndCallbacksDoesNotKeepTheWindowOrHostAlive() async throws {
        let runner = FakeCLIRunner([:])
        weak var weakModel: WorkbenchModel?
        weak var weakHost: WorkstationHost?
        let callbacks: WorkstationOutlets
        do {
            let (model, _) = try await loaded(runner: runner)
            weakModel = model
            weakHost = model.lifecycle.host
            callbacks = model.lifecycle.host.outlets
        }
        await Task.yield()
        XCTAssertNil(weakModel)
        XCTAssertNil(weakHost)
        callbacks.report(.roomProgress(nil))
        callbacks.selectProject(UUID())
        withExtendedLifetime(runner) {}
    }
}
