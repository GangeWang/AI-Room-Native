import Foundation
import XCTest
@testable import AIROOMCore

/// Used-up quota has to be read for the program that will really be asked, before every request. A body session
/// stays on the program it was made with; a line AI Room writes runs on the one the member page names by then.
@MainActor
final class LiveProgramQuotaTests: XCTestCase {
    private final class Readings: AccountQuotaReading, @unchecked Sendable {
        private let lock = NSLock()
        private var used: [Executor: Double]
        private let resetsAt = Date.now.addingTimeInterval(60)
        init(_ used: [Executor: Double]) { self.used = used }
        func use(_ percent: Double, of program: Executor) { lock.withLock { used[program] = percent } }
        func query(agent: Executor, settings: NativeSettings, timeout: TimeInterval) async -> AccountQuota {
            let percent = lock.withLock { used[agent] ?? 0 }
            return AccountQuota(agent: agent, windows: [
                QuotaWindow(id: "fixture", label: "Fixture", usedPercent: percent, resetsAt: resetsAt)])
        }
    }

    /// A voice that can be followed line by line. The next host's line is written while one is spoken.
    @MainActor
    private final class Voice: LiveStagePerforming {
        private var lines = 0
        var duringLine: ((_ line: Int) async throws -> Void)?
        func drivesRig(_ agent: MemberID) -> Bool { false }
        func handOver(_ agent: MemberID) {}
        func takeBack(_ agent: MemberID) {}
        func stop() {}
        func perform(_ events: [LiveEvent], stage: LiveStageSettings, language: InterfaceLanguage) async {
            lines += 1
            do { try await duringLine?(lines) } catch { XCTFail("\(error)") }
        }
        func resetAvatars() async {}
    }

    /// Two hosts with the real roster, archive and quota samples; only the agents, voice and broadcast are stand-ins.
    @MainActor
    private final class Show {
        let engine: LiveShowEngine
        let readings: Readings
        let quotas: AccountQuotas
        let runner: FakeCLIRunner
        let state: ArchiveState
        let activity = ActivityState()
        let voice = Voice()
        let members: MemberRoster
        private let root: URL
        private(set) var programs: [Executor] = []
        private(set) var speakers: [MemberID] = []
        /// Everything each host's agent was sent, in order.
        var received: [MemberID: [String]] { sessions.mapValues(\.sent) }
        private var sessions: [MemberID: FakeBodySession] = [:]
        var reports: [LiveReport] = []
        var whileStarting: (() -> Void)?
        var duringTurn: ((_ turn: Int) async -> Void)?
        var clock: Date?
        /// Hosts who choose not to speak on their turn.
        var quiet: Set<MemberID> = []

        init(second: Executor, used: [Executor: Double], maxTurns: Int = 2, bodies: Bool = true,
             speech: Bool = false, holdsFirst: Bool = false) async throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-live-quota-\(UUID())", isDirectory: true)
            readings = Readings(used)
            let line = CLIRunResult(text: "Line")
            runner = FakeCLIRunner([.claude: .init(result: .success(line), waitsForRelease: holdsFirst), .codex: .init(result: .success(line))])
            state = ArchiveState(persistence: try LocalStateStore(root: root, protector: BackupTestProtector()), runner: runner)
            var saved = SavedState(
                rooms: [TeamRoom(title: "Fixture live room", participants: [.claude, .codex], isLiveRoom: true)],
                liveShow: LiveShowSettings(topic: "Fixture topic", turnDelaySeconds: 0, maxTurns: maxTurns),
                liveStage: LiveStageSettings(speechEnabled: speech, agentBodies: bodies))
            saved.setExecutor(second, for: .codex)
            state.acceptLoadedState(saved)
            quotas = AccountQuotas(state: state, reader: readings)
            members = MemberRoster(state: state, activity: activity) { _ in XCTFail("The member page refused the change") }
            let hub = FakeBodyHub()
            weak var show: Show?
            let services = LiveBodyServices(makeHub: { _ in hub }, makeSession: { program, _, launch, _, _, _ in
                let member = MemberID(rawValue: launch.arguments[1]), session = FakeBodySession(agent: member, hub: hub)
                show?.programs.append(program)
                show?.sessions[member] = session
                if show?.quiet.contains(member) == true { session.behavior = .staySilent }
                session.onStart = { if member == .claude { show?.whileStarting?() } }
                session.onTurn = {
                    show?.speakers.append(member)
                    await show?.duringTurn?(show?.speakers.count ?? 0)
                }
                return session
            })
            engine = LiveSession.show(
                state: state, activity: activity, quotas: quotas, runner: runner, workspace: root,
                stage: { [voice] in voice }, broadcast: RecordingBroadcast(),
                bodyExecutable: { URL(fileURLWithPath: CommandLine.arguments[0]) }, bodyServices: services,
                quotaNow: { show?.clock ?? .now }, report: { show?.reports.append($0) })
            show = self
            for program in [Executor.claude, .codex] { await read(program) }
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func read(_ program: Executor) async { _ = await quotas.queryForRecovery(program, settings: state.archive.settings) }

        func switchSecond(to program: Executor) {
            members.setExecutor(program, for: .codex)
            XCTAssertEqual(state.archive.executor(of: .codex), program)
        }

        func run() async throws {
            (programs, speakers, reports) = ([], [], [])
            engine.start()
            try await finish()
        }

        func finish() async throws {
            for _ in 0..<500 where activity.liveActive { try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertFalse(activity.liveActive, "Timed out waiting.")
        }

        func waitForRequests(_ count: Int) async throws {
            for _ in 0..<500 where runner.requests.count < count { try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertEqual(runner.requests.count, count)
        }

        /// Who was asked for a line that answers `text`.
        func asked(about text: String) -> [MemberID] { runner.requests.filter { $0.prompt.contains(text) }.map(\.agent) }

        /// Whose quota ended the show, if that is what ended it.
        var usedUp: MemberID? {
            let others = reports.filter { if case .interjectionAccepted = $0 { false } else { true } }
            guard others.count == 1, case .quotaExhausted(let member)? = others.first else {
                XCTAssertTrue(others.isEmpty, "\(others)")
                return nil
            }
            return member
        }
    }

    func testEachHostIsJudgedByTheProgramItsSessionRunsOn() async throws {
        enum Change { case none, whileStarting, duringTurn }
        for (program, other) in [(Executor.claude, Executor.codex), (.codex, .claude)] {
            for change in [Change.none, .whileStarting, .duringTurn] {
                let show = try await Show(second: program, used: [.claude: 10, .codex: 100])
                switch change {
                case .none: break
                case .whileStarting: show.whileStarting = { show.switchSecond(to: other) }
                case .duringTurn: show.duringTurn = { if $0 == 1 { show.switchSecond(to: other) } }
                }
                try await show.run()
                XCTAssertEqual(show.programs, [.claude, program], "\(program) \(change)")
                XCTAssertEqual(show.speakers, program == .codex ? [.claude] : [.claude, .codex], "\(program) \(change)")
                XCTAssertEqual(show.usedUp, program == .codex ? .codex : nil, "\(program) \(change)")

                // The next show opens with whatever the member page says now.
                (show.whileStarting, show.duringTurn) = (nil, nil)
                let next = change == .none ? program : other
                try await show.run()
                XCTAssertEqual(show.programs, [.claude, next], "Next show after \(program) \(change)")
                XCTAssertEqual(show.usedUp, next == .codex ? .codex : nil, "Next show after \(program) \(change)")
            }
        }
    }

    func testAReadingTakenDuringTheShowCounts() async throws {
        let show = try await Show(second: .claude, used: [.claude: 10, .codex: 10], maxTurns: 6)
        show.whileStarting = { show.switchSecond(to: .codex) }
        show.duringTurn = {
            guard $0 == 1 else { return }
            show.readings.use(100, of: .claude)
            await show.read(.claude)
        }
        try await show.run()
        XCTAssertEqual(show.speakers, [.claude])
        XCTAssertEqual(show.usedUp, .codex, "The second host still runs on Claude Code")
    }

    func testAResetDuringTheShowCounts() async throws {
        let show = try await Show(second: .codex, used: [.claude: 10, .codex: 100])
        show.duringTurn = { if $0 == 1 { show.clock = .now.addingTimeInterval(61) } }
        try await show.run()
        XCTAssertEqual(show.speakers, [.claude, .codex])
        XCTAssertNil(show.usedUp)
    }

    /// The briefing, what others say and an interjection are requests too.
    func testAHostWithNoRoomIsSentNothingUntilItsAccountRecovers() async throws {
        func show(used: Double, recovers: Bool, firstIsQuiet: Bool = false) async throws -> Show {
            let show = try await Show(second: .codex, used: [.claude: 10, .codex: used])
            if firstIsQuiet { show.quiet = [.claude] }
            show.duringTurn = {
                guard $0 == 1 else { return }
                XCTAssertTrue(show.engine.interject("Fixture cut-in"))
                XCTAssertTrue(show.engine.enqueueAudience("Fixture question", name: ""))
                XCTAssertEqual(show.received[.codex]?.isEmpty, used == 100)
                if recovers { show.clock = .now.addingTimeInterval(61) }
            }
            try await show.run()
            return show
        }
        let usedUp = try await show(used: 100, recovers: false)
        XCTAssertEqual(usedUp.received[.codex], [])
        XCTAssertEqual(usedUp.usedUp, .codex)
        XCTAssertEqual(usedUp.speakers, [.claude])

        // Once there is room again it hears all of it, in order, just as a host that never ran out.
        for quiet in [false, true] {
            let recovered = try await show(used: 100, recovers: true, firstIsQuiet: quiet)
            let control = try await show(used: 10, recovers: false, firstIsQuiet: quiet)
            XCTAssertEqual(recovered.received, control.received, "First host quiet: \(quiet)")
            XCTAssertEqual(control.received[.codex]?.count, quiet ? 4 : 5, "Briefing, two messages, the first host's line and its turn")
            XCTAssertNil(recovered.usedUp)
            XCTAssertEqual(recovered.speakers, [.claude, .codex])
        }
    }

    func testAHostCatchesUpEachTimeItsAccountRecovers() async throws {
        let show = try await Show(second: .codex, used: [.claude: 10, .codex: 100])
        show.quiet = [.claude]
        func reading(_ percent: Double) async {
            show.readings.use(percent, of: .codex)
            await show.read(.codex)
        }
        show.duringTurn = {
            guard $0 == 1 else { return }
            XCTAssertTrue(show.engine.interject("Fixture A"))
            XCTAssertEqual(show.received[.codex], [])
            await reading(20)
            XCTAssertTrue(show.engine.interject("Fixture B"))
            XCTAssertEqual(show.received[.codex]?.count, 3, "Briefing, A and B")
            await reading(100)
            XCTAssertTrue(show.engine.enqueueAudience("Fixture C", name: ""))
            XCTAssertEqual(show.received[.codex]?.count, 3)
            await reading(30)
        }
        try await show.run()
        let sent = try XCTUnwrap(show.received[.codex])
        XCTAssertEqual(sent.map { text in ["A", "B", "C"].filter { text.contains("Fixture \($0)") } }, [[], ["A"], ["B"], ["C"], []])
        XCTAssertEqual(sent.last, LiveBodyPrompt.yourTurn(english: false))
        XCTAssertNil(show.usedUp)
    }

    func testAHeldMessageWaitsForTheProgramTheSessionRunsOn() async throws {
        let show = try await Show(second: .codex, used: [.claude: 10, .codex: 100])
        show.duringTurn = {
            guard $0 == 1 else { return }
            show.switchSecond(to: .claude)
            XCTAssertTrue(show.engine.interject("Fixture cut-in"))
            XCTAssertEqual(show.received[.codex], [], "Its session still runs on Codex")
            show.readings.use(10, of: .codex)
            await show.read(.codex)
        }
        try await show.run()
        XCTAssertEqual(show.received[.codex]?.map { $0.contains("Fixture cut-in") }, [false, true, false, false])
        XCTAssertNil(show.usedUp)
    }

    /// Messages a used-up host never heard end with their show. The next one only knows them from the room's history.
    func testTheNextShowIsNotSentWhatTheLastOneHeldBack() async throws {
        for stopsByHand in [false, true] {
            let show = try await Show(second: .codex, used: [.claude: 10, .codex: 100])
            show.duringTurn = {
                guard $0 == 1 else { return }
                XCTAssertTrue(show.engine.interject("Fixture cut-in"))
                if stopsByHand { show.engine.stop() }
            }
            try await show.run()
            XCTAssertEqual(show.received[.codex], [])
            show.duringTurn = nil
            show.readings.use(10, of: .codex)
            await show.read(.codex)
            try await show.run()
            XCTAssertEqual(show.received[.codex]?.map { $0.contains("Fixture cut-in") }, [true, false, false], "By hand: \(stopsByHand)")
            XCTAssertEqual(show.speakers, [.claude, .codex])
            XCTAssertNil(show.usedUp)
        }
    }

    func testTheNextShowIsNotSentWhatArrivedDuringTheLastTurn() async throws {
        let show = try await Show(second: .codex, used: [.claude: 10, .codex: 10])
        show.duringTurn = {
            guard $0 == 2 else { return }
            show.readings.use(100, of: .claude)
            await show.read(.claude)
            XCTAssertTrue(show.engine.enqueueAudience("Fixture question", name: ""))
        }
        try await show.run()
        XCTAssertEqual(show.speakers, [.claude, .codex])
        XCTAssertEqual(show.received[.claude]?.contains { $0.contains("Fixture question") }, false)
        show.duringTurn = nil
        show.readings.use(10, of: .claude)
        await show.read(.claude)
        try await show.run()
        XCTAssertEqual(show.received[.claude]?.map { $0.contains("Fixture question") }, [true, false, false])
    }

    /// Lines AI Room writes run on the program the member's card names by then, so that one is asked.
    func testAWrittenLineIsJudgedByTheProgramTheMemberNamesNow() async throws {
        for (program, other) in [(Executor.claude, Executor.codex), (.codex, .claude)] {
            let show = try await Show(second: program, used: [.claude: 10, .codex: 100], bodies: false, holdsFirst: true)
            show.engine.start()
            try await show.waitForRequests(1)
            show.switchSecond(to: other)
            show.runner.release(try XCTUnwrap(show.runner.requests.first).id)
            try await show.finish()
            XCTAssertTrue(show.programs.isEmpty)
            XCTAssertEqual(show.runner.requests.map(\.agent), other == .codex ? [.claude] : [.claude, .codex], "To \(other)")
            XCTAssertEqual(show.usedUp, other == .codex ? .codex : nil, "To \(other)")
        }
    }

    /// The next line is written ahead and dropped when the host cuts in. Its account is asked again before the rewrite.
    func testAnInterjectionIsOnlyAnsweredByAnAccountWithRoom() async throws {
        enum Change { case none, switched, refreshed }
        for change in [Change.none, .switched, .refreshed] {
            let show = try await Show(second: .claude, used: [.claude: 10, .codex: 100], bodies: false, speech: true)
            show.voice.duringLine = { line in
                guard line == 1 else { return }
                try await show.waitForRequests(2)
                switch change {
                case .none: break
                case .switched: show.switchSecond(to: .codex)
                case .refreshed:
                    show.readings.use(100, of: .claude)
                    await show.read(.claude)
                }
                XCTAssertTrue(show.engine.interject("Fixture cut-in"))
            }
            try await show.run()
            XCTAssertEqual(show.asked(about: "Fixture cut-in"), change == .none ? [.codex] : [], "\(change)")
            XCTAssertEqual(show.engine.turns, change == .none ? 2 : 1, "\(change)")
            XCTAssertEqual(show.usedUp, change == .none ? nil : .codex, "\(change)")
        }
    }

    func testAnInterjectionIsNotAnsweredByAHostSwitchedOffMeanwhile() async throws {
        let show = try await Show(second: .claude, used: [:], bodies: false, speech: true)
        show.voice.duringLine = { line in
            guard line == 1 else { return }
            try await show.waitForRequests(2)
            var card = try XCTUnwrap(show.state.archive.members.first { $0.agent == .codex })
            card.enabled = false
            show.members.updateMember(card)
            XCTAssertTrue(show.engine.interject("Fixture cut-in"))
        }
        try await show.run()
        XCTAssertEqual(show.asked(about: "Fixture cut-in"), [.claude])
        XCTAssertEqual(show.engine.turns, 2)
        XCTAssertNil(show.usedUp)
    }

    func testAUsedUpAccountEndsTheShowOnceItsTurnComes() async throws {
        let show = try await Show(second: .codex, used: [.claude: 10, .codex: 100], bodies: false, speech: true)
        show.voice.duringLine = { _ in XCTAssertTrue(show.reports.isEmpty, "The first host is still speaking") }
        try await show.run()
        XCTAssertEqual(show.usedUp, .codex)
        XCTAssertEqual(show.runner.requests.map(\.agent), [.claude])

        // An account that recovers while the first host speaks is asked after all.
        let recovering = try await Show(second: .codex, used: [.claude: 10, .codex: 100], bodies: false, speech: true)
        recovering.voice.duringLine = { if $0 == 1 { recovering.clock = .now.addingTimeInterval(61) } }
        try await recovering.run()
        XCTAssertNil(recovering.usedUp)
        XCTAssertEqual(recovering.runner.requests.map(\.agent), [.claude, .codex])
    }

    /// A line already asked for is spoken: that request is spent.
    func testALineWrittenAheadIsStillSpokenAfterASwitch() async throws {
        let show = try await Show(second: .claude, used: [.claude: 10, .codex: 100], bodies: false, speech: true)
        show.voice.duringLine = {
            guard $0 == 1 else { return }
            try await show.waitForRequests(2)
            show.switchSecond(to: .codex)
        }
        try await show.run()
        XCTAssertEqual(show.runner.requests.map(\.agent), [.claude, .codex])
        XCTAssertEqual(show.engine.turns, 2)
        XCTAssertNil(show.usedUp)
    }

    /// Every twelfth turn Codex sums up the talk so far.
    func testTheSummaryIsNotAskedOfAUsedUpAccount() async throws {
        for (used, summaries) in [(10.0, 1), (100, 0)] {
            let show = try await Show(second: .codex, used: [.claude: 10, .codex: used], maxTurns: 13, bodies: false)
            var card = try XCTUnwrap(show.state.archive.members.first { $0.agent == .codex })
            card.enabled = false
            show.members.updateMember(card)
            try await show.run()
            XCTAssertEqual(show.engine.turns, 13)
            XCTAssertEqual(show.runner.requests.filter { $0.agent == .codex }.count, summaries, "\(used)% used")
            XCTAssertEqual(show.state.archive.liveShow.summary, summaries == 0 ? "" : "Line")
            XCTAssertNil(show.usedUp, "The hosts have room")
        }
    }

    /// A host that builds `LiveShowServices` itself can only answer for a member.
    func testAnAnswerForTheMemberStillEndsABodyShow() async throws {
        let hub = FakeBodyHub(), activity = ActivityState()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-live-quota-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var reports: [LiveReport] = []
        let engine = LiveShowEngine(state: try SealedState(SavedState(
            rooms: [TeamRoom(title: "Fixture live room", participants: [.claude, .codex], isLiveRoom: true)],
            liveShow: LiveShowSettings(topic: "Fixture topic", turnDelaySeconds: 0, maxTurns: 4),
            liveStage: LiveStageSettings(agentBodies: true)), root: root), services: LiveShowServices(
                runner: ScriptedRunner(), workspace: root, stage: { SilentStage() }, broadcast: RecordingBroadcast(),
                executor: { _ in .claude }, quotaExhausted: { $0 == .codex },
                activity: activity, bodyExecutable: { URL(fileURLWithPath: CommandLine.arguments[0]) },
                makeHub: { _ in hub }, makeSession: { member, _, _, _, _ in FakeBodySession(agent: member, hub: hub) },
                report: { reports.append($0) }))
        engine.start()
        for _ in 0..<500 where activity.liveActive { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(engine.turns, 1)
        XCTAssertEqual(reports.count, 1)
        guard case .quotaExhausted(.codex)? = reports.first else { return XCTFail("\(reports)") }
    }
}
