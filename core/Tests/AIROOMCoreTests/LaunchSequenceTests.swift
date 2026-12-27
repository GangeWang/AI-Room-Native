import Foundation
import XCTest
@testable import AIROOMCore

@MainActor
final class LaunchSequenceTests: XCTestCase {
    private enum Event: Equatable {
        case failed, room, commands, desk, timer, window, catalogs, observer, account(Executor), loaded
    }

    @MainActor
    private final class Steps: LaunchSteps {
        let state: ArchiveState
        let store: LocalStateStore
        var events: [Event] = []
        var writingAtFailure: Bool?
        var workspaceAtDesk = false
        var suspendOnDeskLoad = false

        init(_ store: LocalStateStore) {
            self.store = store
            state = ArchiveState(persistence: store, runner: CatalogRunner())
        }

        func reportLoadFailure(_ error: Error) {
            events.append(.failed)
            writingAtFailure = state.storageAvailable
        }

        func selectInitialRoom() {
            events.append(.room)
            XCTAssertEqual(state.archive.rooms.first?.entries.first?.delivery, .inProgress)
        }

        func recoverCommands() {
            events.append(.commands)
            XCTAssertEqual(state.archive.rooms.first?.entries.first?.delivery, .interrupted)
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.workspace.path))
        }

        func loadDesk() {
            events.append(.desk)
            workspaceAtDesk = FileManager.default.fileExists(atPath: store.workspace.path)
            // This change must reach disk before the timer, but only if writes are still allowed.
            state.archive.settings.userName = "desk loaded"
            if suspendOnDeskLoad { state.storageAvailable = false }
        }

        func startAutomationTimer() {
            events.append(.timer)
            XCTAssertEqual(try store.load().settings.userName, "desk loaded")
        }

        func windowOpened() { events.append(.window) }
        func refreshModelCatalogs() { events.append(.catalogs) }
        func installCallObserver() { events.append(.observer) }
        func checkAccount(for executor: Executor) { events.append(.account(executor)) }
        func didFinishLoading() { events.append(.loaded) }
    }

    private var discovery: [Event] { [.catalogs, .observer] + Executor.allCases.map(Event.account) }

    private func fixture() throws -> Steps {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try LocalStateStore(root: root, protector: BackupTestProtector())
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return Steps(store)
    }

    private func unfinished() -> SavedState {
        let reply = RoomEntry(speaker: .assistant, agent: .claude, displayName: "Claude",
                              body: "partial", delivery: .inProgress)
        return SavedState(rooms: [TeamRoom(entries: [reply])])
    }

    #if os(Windows)
    func testWindowsRestartSavesOnlyTheInterruptedDeskDelivery() throws {
        let steps = try fixture()
        var loaded = unfinished()
        let file = ChatAttachment(fileName: "題目.txt", kind: .text, mediaType: "text/plain", byteCount: 3)
        let messages = [
            ChatMessage(role: .user, body: "保留這句話", attachments: [file]),
            ChatMessage(role: .assistant, body: "原文", modelUsed: "fixture", delivery: .completed),
            ChatMessage(role: .assistant, body: "只有一半", attachments: [file], modelUsed: "fixture", delivery: .inProgress)
        ]
        let topic = Conversation(agent: .claude, messages: messages, draft: "下一步", draftAttachments: [file])
        loaded.conversations = [topic]
        var recovered = topic
        recovered.messages[2].delivery = .interrupted
        LaunchSequence.run(.success(loaded), state: steps.state, startsBackgroundWork: false, steps: steps)
        XCTAssertEqual(steps.state.archive.conversations, [recovered])
        XCTAssertEqual(try steps.store.load().conversations, [recovered])
        XCTAssertEqual(loaded.conversations, [topic])
    }
    #endif

    func testLaunchRecoversBeforeSavingAndStartingBackgroundWork() throws {
        let steps = try fixture()
        LaunchSequence.run(.success(unfinished()), state: steps.state, startsBackgroundWork: true, steps: steps)

        XCTAssertEqual(steps.events, [.room, .commands, .desk, .timer, .window] + discovery + [.loaded])
        XCTAssertTrue(steps.workspaceAtDesk)
        XCTAssertEqual(steps.state.storage, .saved)
        XCTAssertEqual(try steps.store.load().rooms.first?.entries.first?.delivery, .interrupted)
        XCTAssertEqual(try steps.store.load().rooms.first?.entries.first?.body.hasPrefix("Interrupted by app restart"), true)
    }

    func testUnreadableArchiveBlocksWritesBeforeRecoveryButKeepsAccountDiscovery() throws {
        let steps = try fixture()
        let file = steps.store.root.appendingPathComponent("state.aesgcm")
        let unreadable = Data("unreadable archive".utf8)
        try unreadable.write(to: file)
        // Start writable so the test detects a failure path that forgets to revoke access.
        steps.state.acceptLoadedState(unfinished())
        let result = Result { try steps.store.load() }
        LaunchSequence.run(result, state: steps.state, startsBackgroundWork: true, steps: steps)

        XCTAssertEqual(steps.events, [.failed, .room, .commands, .desk] + discovery + [.loaded])
        XCTAssertEqual(steps.writingAtFailure, false)
        XCTAssertEqual(steps.state.storage, .unavailable)
        XCTAssertFalse(steps.workspaceAtDesk)
        XCTAssertFalse(FileManager.default.fileExists(atPath: steps.store.workspace.path))
        XCTAssertEqual(try Data(contentsOf: file), unreadable)
    }

    func testNoBackgroundWorkStillSavesTheRecoveredDeskAndFinishes() throws {
        let steps = try fixture()
        LaunchSequence.run(.success(unfinished()), state: steps.state, startsBackgroundWork: false, steps: steps)

        XCTAssertEqual(steps.events, [.room, .commands, .desk, .loaded])
        XCTAssertTrue(steps.workspaceAtDesk)
        XCTAssertEqual(try steps.store.load().settings.userName, "desk loaded")
    }

    func testSuspensionDuringLaunchPreventsLaterWritesAndAutomation() throws {
        let steps = try fixture()
        steps.suspendOnDeskLoad = true
        LaunchSequence.run(.success(unfinished()), state: steps.state, startsBackgroundWork: true, steps: steps)

        XCTAssertEqual(steps.events, [.room, .commands, .desk] + discovery + [.loaded])
        XCTAssertTrue(steps.workspaceAtDesk)
        XCTAssertFalse(FileManager.default.fileExists(atPath: steps.store.root.appendingPathComponent("state.aesgcm").path))
    }
}
