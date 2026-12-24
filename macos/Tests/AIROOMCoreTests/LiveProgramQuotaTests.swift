import Foundation
import XCTest
@testable import AIROOMCore

/// Each host of a body show stays on the program its session was made with, while the member page can name
/// another one during the show. Used-up quota has to be read for the program that is really running.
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

    /// Two hosts with the real roster, archive and quota samples; only the agents and the broadcast are stand-ins.
    @MainActor
    private final class Show {
        let engine: LiveShowEngine
        let readings: Readings
        let quotas: AccountQuotas
        let runner: FakeCLIRunner
        let state: ArchiveState
        let activity = ActivityState()
        private let members: MemberRoster
        private let root: URL
        private(set) var programs: [Executor] = []
        private(set) var speakers: [MemberID] = []
        var reports: [LiveReport] = []
        var whileStarting: (() -> Void)?
        var duringTurn: ((_ turn: Int) async -> Void)?
        var clock: Date?

        init(second: Executor, used: [Executor: Double], maxTurns: Int = 2, bodies: Bool = true) async throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-live-quota-\(UUID())", isDirectory: true)
            readings = Readings(used)
            let line = CLIRunResult(text: "Line")
            runner = FakeCLIRunner([.claude: .init(result: .success(line), waitsForRelease: true), .codex: .init(result: .success(line))])
            state = ArchiveState(persistence: try LocalStateStore(root: root, protector: BackupTestProtector()), runner: runner)
            var saved = SavedState(
                rooms: [TeamRoom(title: "Fixture live room", participants: [.claude, .codex], isLiveRoom: true)],
                liveShow: LiveShowSettings(topic: "Fixture topic", turnDelaySeconds: 0, maxTurns: maxTurns),
                liveStage: LiveStageSettings(agentBodies: bodies))
            saved.setExecutor(second, for: .codex)
            state.acceptLoadedState(saved)
            quotas = AccountQuotas(state: state, reader: readings)
            members = MemberRoster(state: state, activity: activity) { _ in XCTFail("The member page refused the change") }
            let hub = FakeBodyHub()
            weak var show: Show?
            let services = LiveBodyServices(makeHub: { _ in hub }, makeSession: { program, _, launch, _, _, _ in
                let member = MemberID(rawValue: launch.arguments[1]), session = FakeBodySession(agent: member, hub: hub)
                show?.programs.append(program)
                session.onStart = { if member == .claude { show?.whileStarting?() } }
                session.onTurn = {
                    show?.speakers.append(member)
                    await show?.duringTurn?(show?.speakers.count ?? 0)
                }
                return session
            })
            engine = LiveSession.show(
                state: state, activity: activity, quotas: quotas, runner: runner, workspace: root,
                stage: { SilentStage() }, broadcast: RecordingBroadcast(),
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

        /// Whose quota ended the show, if that is what ended it.
        var usedUp: MemberID? {
            guard reports.count == 1, case .quotaExhausted(let member)? = reports.first else {
                XCTAssertTrue(reports.isEmpty, "\(reports)")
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

    /// Lines AI Room writes run on the program the member's card names by then, so that one is asked.
    func testAWrittenLineIsJudgedByTheProgramTheMemberNamesNow() async throws {
        for (program, other) in [(Executor.claude, Executor.codex), (.codex, .claude)] {
            let show = try await Show(second: program, used: [.claude: 10, .codex: 100], bodies: false)
            show.engine.start()
            for _ in 0..<500 where show.runner.requests.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
            show.switchSecond(to: other)
            show.runner.release(try XCTUnwrap(show.runner.requests.first).id)
            try await show.finish()
            XCTAssertTrue(show.programs.isEmpty)
            XCTAssertEqual(show.runner.requests.map(\.agent), other == .codex ? [.claude] : [.claude, .codex], "To \(other)")
            XCTAssertEqual(show.usedUp, other == .codex ? .codex : nil, "To \(other)")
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
