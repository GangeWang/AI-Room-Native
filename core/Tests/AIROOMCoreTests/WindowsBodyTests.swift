#if os(Windows)
import AIROOMTransport
import Foundation
import XCTest
@testable import AIROOMCore

/// One show, using only in-memory agents, a silent stage and temporary synthetic state.
@MainActor
final class WindowsBodyTests: XCTestCase {
    private final class Hub: LiveBodyLink, LiveAvatarChecking {
        let path = "unused"
        let secret = "unused"
        var floor: MemberID?
        var onSpeech: ((MemberID, String, Bool) -> Void)?
        var onToken: ((MemberID, String) -> Void)?
        var onStatus: ((MemberID, String) -> Void)?
        var allowsAvatar: ((MemberID, LiveBodyConfig) -> Bool)?
        var received = [MemberID: LiveBodyConfig]()
        func setFloor(_ member: MemberID?) { floor = member }
        func stop() {}
    }

    private func show(enabled: Bool = true, speech: Bool = false, expected: [String] = [],
                      during: @escaping @MainActor (Hub, SealedState) -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("body-scope-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let room = TeamRoom(title: "Test", participants: [.claude, .codex], isLiveRoom: true)
        let saved = try SealedState(SavedState(rooms: [room], liveStage: LiveStageSettings(speechEnabled: speech, vtsEnabled: enabled, characters: [
            .init(agent: .claude, drivesAvatar: true, vtsPort: 8102, vtsToken: "first"),
            .init(agent: .codex, drivesAvatar: false, vtsPort: 8101, vtsToken: "other")
        ])), root: folder)
        let hub = Hub()
        let services = LiveShowServices(
            runner: ScriptedRunner(), workspace: folder, temporaryFolder: folder,
            stage: { SilentStage() }, broadcast: RecordingBroadcast(),
            executor: { _ in .claude }, quotaExhausted: { _ in false }, activity: ActivityState(),
            bodyExecutable: { nil }, makeHub: { hub.received = $0; return hub },
            makeSession: { agent, _, _, _, _ in
                let session = FakeBodySession(agent: agent, hub: FakeBodyHub())
                if agent == .claude { session.onStart = { during(hub, saved) } }
                return session
            }, report: { _ in XCTFail("Unexpected report") })
        var captions: [String] = []
        let show = LiveBodyShow(state: saved, services: services, cues: .init(
            stopped: { false }, nextSpeaker: { _, _, _, _ in nil },
            spoke: { _, text in captions.append(text) }, turnEnded: { _ in XCTFail("No turns") }))
        await show.run(roomID: room.id, started: .now, config: saved.archive.liveShow, body: folder)
        XCTAssertEqual(captions, expected)
        XCTAssertEqual(Set(hub.received.keys), [.claude, .codex])
        let after = saved.archive.liveStage
        hub.onToken?(.claude, "late")
        XCTAssertEqual(saved.archive.liveStage, after, "A closed show's callback cannot update a new show.")
        withExtendedLifetime(show) {}
    }

    func testMutedRoomKeepsOneTranscriptEntryAndCaptionWhileAvatarRemainsEnabled() async throws {
        let line = "只有文字，沒有音訊。"
        try await show(expected: [line]) { hub, state in
            XCTAssertEqual(hub.received[.claude]?.speechEnabled, false)
            XCTAssertEqual(hub.received[.claude]?.port, 8102)
            XCTAssertEqual(hub.received[.codex]?.speechEnabled, false)
            hub.setFloor(.claude)
            hub.onSpeech?(.claude, line, false)
            hub.onSpeech?(.claude, line, true)
            hub.setFloor(nil)
            XCTAssertEqual(state.archive.rooms[0].entries.map(\.body), [line])
            XCTAssertEqual(state.archive.rooms[0].entries.first?.delivery, .completed)
        }
        try await show(enabled: false, speech: true) { hub, _ in
            XCTAssertEqual(hub.received[.claude]?.speechEnabled, true)
            XCTAssertEqual(hub.received[.codex]?.speechEnabled, true)
            XCTAssertEqual(hub.received[.claude]?.port, 0)
        }
    }

    func testDisabledStageNeverDelegatesAvatarAccess() async throws {
        try await show(enabled: false) { hub, state in
            for member in [MemberID.claude, .codex] {
                XCTAssertEqual(hub.received[member]?.port, 0)
                XCTAssertEqual(hub.received[member]?.token, "")
                hub.onToken?(member, "unexpected")
            }
            XCTAssertEqual(state.archive.liveStage.character(.claude).vtsToken, "first")
            XCTAssertEqual(state.archive.liveStage.character(.codex).vtsToken, "other")
            XCTAssertEqual(state.saves, 0)
        }
    }

    func testOnlyTheEnabledAvatarCanUpdateItsToken() async throws {
        try await show { hub, state in
            XCTAssertEqual(hub.received[.claude]?.token, "first")
            XCTAssertEqual(hub.received[.codex]?.token, "")
            XCTAssertEqual(hub.received[.codex]?.port, 0)
            hub.onToken?(.codex, "unexpected")
            hub.onToken?(.claude, "")
            hub.onToken?(.claude, String(repeating: "x", count: 513))
            XCTAssertEqual(state.saves, 0)
            for token in ["renewed", "again"] {
                hub.onToken?(.claude, token)
                XCTAssertEqual(state.archive.liveStage.character(.claude).vtsToken, token)
            }
            XCTAssertEqual(state.saves, 2)
        }
    }

    func testLatePermissionCannotUndoNewerChoicesOrWriteDuringAStorageFailure() async throws {
        try await show { hub, state in
            guard let config = hub.received[.claude] else { return XCTFail("No avatar") }
            let before = state.archive
            XCTAssertEqual(hub.allowsAvatar?(.claude, config), true)
            let changes: [(SealedState) -> Void] = [
                { $0.storageAvailable = false },
                { $0.archive.liveStage.vtsEnabled = false },
                { $0.archive.liveStage.updateCharacter(.claude) { $0.drivesAvatar = false } },
                { $0.archive.liveStage.updateCharacter(.claude) { $0.vtsPort += 1 } },
                { $0.archive.liveStage.updateCharacter(.claude) { $0.vtsToken = "" } },
                { $0.archive.members.removeAll { $0.agent == .claude } },
                { state in
                    if let i = state.archive.members.firstIndex(where: { $0.agent == .claude }) {
                        state.archive.members[i].enabled = false
                    }
                }
            ]
            for change in changes {
                let priorSaves = state.saves
                change(state)
                let current = state.archive.liveStage
                XCTAssertEqual(hub.allowsAvatar?(.claude, config), false)
                hub.onToken?(.claude, "stale")
                XCTAssertEqual(state.archive.liveStage, current)
                XCTAssertEqual(state.saves, priorSaves)
                state.storageAvailable = true
                state.archive = before
            }
        }
    }
}

@MainActor
final class WindowsBodyHubTests: XCTestCase {
    /// A private pipe with no real CLI or avatar connection.
    private final class Peer: @unchecked Sendable {
        let line: LineSocket
        private let lock = NSLock()
        private var messages: [LiveBodyMessage] = []
        private var ended = false
        var config: LiveBodyConfig? { lock.withLock { messages.first(where: { $0.kind == .config })?.config } }
        var granted: Bool? { lock.withLock { messages.last(where: { $0.kind == .floor })?.granted } }
        var closed: Bool { lock.withLock { ended } }

        init(_ hubPath: String) throws {
            line = try XCTUnwrap(LineSocket.connect(to: hubPath))
            Thread { [self] in
                line.readLines { data in
                    if let message = LiveBodyMessage.parse(data) {
                        self.lock.withLock { self.messages.append(message) }
                    }
                }
                lock.withLock { ended = true }
            }.start()
        }
        func send(_ event: LiveBodyMessage) { XCTAssertTrue(line.send(event.encoded())) }
    }

    private func wait(_ title: String, until condition: @MainActor () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail(title)
        throw CancellationError()
    }

    func testMutedShowWithholdsConfigAndFloorFromOlderHelper() async throws {
        let member = MemberID.claude
        var config = LiveBodyConfig(member: member.rawValue, displayName: "Test", port: 8102, token: "fixture",
                                    plugin: "offline", mouthParameter: "test", voiceIdentifier: "",
                                    speechRate: 0.5, pitch: 1, english: true)
        config.speechEnabled = false
        let hub = try LiveBodyHub(configs: [member: config])
        defer { hub.stop() }
        hub.setFloor(member)
        var notes: [String] = []
        hub.onStatus = { _, text in notes.append(text) }

        // A current helper can join and keep its floor when an old one tries to replace it.
        let current = try Peer(hub.path)
        defer { current.line.close() }
        let hello: [String: Any] = ["kind": "hello", "member": member.rawValue, "secret": hub.secret]
        func join(_ peer: Peer, capability: Bool?) throws {
            var fields = hello
            fields["supportsSpeechToggle"] = capability
            let line = try JSONSerialization.data(withJSONObject: fields)
            XCTAssertTrue(peer.line.send(line))
        }
        try join(current, capability: true)
        try await wait("The muted helper did not get the floor") { current.granted == true }
        XCTAssertEqual(current.config?.speechEnabled, false)

        for flag: Bool? in [nil, false] {
            let old = try Peer(hub.path)
            defer { old.line.close() }
            try join(old, capability: flag)
            try await wait("No response to the old helper") { old.closed || old.config != nil }
            XCTAssertTrue(old.closed)
            XCTAssertNil(old.config?.token)
            XCTAssertNil(old.config)
            XCTAssertNil(old.granted)
            XCTAssertFalse(current.closed)
        }
        XCTAssertEqual(notes.count, 2)
        XCTAssertTrue(notes.allSatisfy { $0.contains("airoom-body") && !$0.contains(hub.secret) })
        hub.setFloor(nil)
        if !current.closed {
            try await wait("The current helper was replaced") { current.granted == false }
        }
    }

    func testOlderHelperCanJoinWhenSpeechIsEnabled() async throws {
        let member = MemberID.claude
        var config = LiveBodyConfig(member: member.rawValue, displayName: "Test", port: 0, token: "",
                                    plugin: "offline", mouthParameter: "test", voiceIdentifier: "",
                                    speechRate: 0.5, pitch: 1, english: true)
        config.speechEnabled = true
        let hub = try LiveBodyHub(configs: [member: config])
        defer { hub.stop() }
        let peer = try Peer(hub.path)
        defer { peer.line.close() }
        peer.send(.init(kind: .hello, member: member.rawValue, secret: hub.secret))
        try await wait("No reply to the old helper") { peer.granted != nil || peer.closed }
        XCTAssertEqual(peer.config, config)
        XCTAssertEqual(peer.granted, false)
    }

    func testARejectedBodyRenewalLeavesThePreviousConfigurationForReconnect() async throws {
        let member = MemberID.claude
        let config = LiveBodyConfig(member: member.rawValue, displayName: "Fixture", port: 8102, token: "kept",
                                    plugin: "fixture", mouthParameter: "test", voiceIdentifier: "",
                                    speechRate: 0.5, pitch: 1, english: true)
        let hub = try LiveBodyHub(configs: [member: config])
        defer { hub.stop() }
        // The owner's save failed. The previous grant is the only confirmed one.
        hub.allowsAvatar = { _, candidate in candidate.token == "kept" }
        var callbacks = 0
        hub.onToken = { _, _ in callbacks += 1 }
        let hello = LiveBodyMessage(kind: .hello, member: member.rawValue, secret: hub.secret)
        let first = try Peer(hub.path)
        defer { first.line.close() }
        first.send(hello)
        try await wait("No original configuration") { first.config != nil }
        XCTAssertEqual(first.config?.token, "kept")
        first.send(.init(kind: .token, token: "not-committed"))
        try await wait("No callback") { callbacks == 1 }
        let restarted = try Peer(hub.path)
        defer { restarted.line.close() }
        restarted.send(hello)
        try await wait("No configuration after a failed save") { restarted.config != nil }
        XCTAssertEqual(restarted.config?.token, "kept")
        XCTAssertEqual(restarted.config?.port, 8102)
    }

    func testRestartedBodyGetsOnlyItsCurrentCredential() async throws {
        let member = MemberID.claude
        let config = LiveBodyConfig(member: member.rawValue, displayName: "Test", port: 8102, token: "old",
                                    plugin: "fixture", mouthParameter: "test", voiceIdentifier: "",
                                    speechRate: 0.5, pitch: 1, english: true)
        let hub = try LiveBodyHub(configs: [member: config])
        defer { hub.stop() }
        var received: [String] = [], notes: [String] = []
        hub.onToken = { _, token in received.append(token) }
        hub.onStatus = { _, note in notes.append(note) }
        let hello = LiveBodyMessage(kind: .hello, member: member.rawValue, secret: hub.secret)

        let first = try Peer(hub.path)
        defer { first.line.close() }
        first.send(hello)
        try await wait("No first configuration") { first.config != nil }
        XCTAssertEqual(first.config?.token, "old")
        first.send(.init(kind: .token, token: "fresh"))
        try await wait("No issued token") { !received.isEmpty }

        let second = try Peer(hub.path)
        defer { second.line.close() }
        second.send(hello)
        try await wait("No second configuration") { second.config != nil }
        XCTAssertEqual(second.config?.token, "fresh")

        hub.allowsAvatar = { _, _ in false }
        let last = try Peer(hub.path)
        defer { last.line.close() }
        last.send(hello)
        try await wait("No voice-only configuration") { last.config != nil }
        XCTAssertEqual(last.config?.token, "")
        XCTAssertEqual(last.config?.port, 0)
        // Re-enabling later must not promote the existing voice-only connection.
        hub.allowsAvatar = { _, _ in true }
        last.send(.init(kind: .token, token: "ignored"))
        last.send(.init(kind: .status, text: "seen"))
        try await wait("Missing status") { notes == ["seen"] }
        XCTAssertEqual(received, ["fresh"])
    }
}
#endif
