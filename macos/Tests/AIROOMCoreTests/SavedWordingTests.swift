import Foundation
import XCTest
@testable import AIROOMCore
import AIROOMProcesses

/// `saved-wording-834d5dd.json` was written by this file on commit 834d5dd, before the sentences
/// moved into shared templates. Existing archives and dismissed reminders hold these exact words.
final class SavedWordingTests: XCTestCase {
    private func expected(_ group: String) throws -> [String: String] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/saved-wording-834d5dd.json")
        return try XCTUnwrap(JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: file))[group])
    }

    func testRunErrorsKeepTheirWording() throws {
        let errors: [(String, Error)] = [
            ("folder", NativeCLIError.invalidWorkspace("/茶 room")), ("prompt", NativeCLIError.invalidPrompt),
            ("cancelled", NativeCLIError.cancelled), ("silent", NativeCLIError.noResponse("Codex App Server")),
            ("gemini", NativeCLIError.geminiNoResponse(.zhTW)), ("gemini-en", NativeCLIError.geminiNoResponse(.english)),
            ("raw", NativeCLIError.processFailed("原始 %@ detail")), ("session", SessionUnavailable()),
            ("program", UnavailableProgramError(language: .zhTW)), ("program-named", UnavailableProgramError(name: "Next 42", language: .zhTW)),
            ("file", AttachmentError.unsupported("a.zip")), ("file-text", AttachmentError.unsupportedTextOnly("b.png")),
            ("file-large", AttachmentError.tooLarge("c.pdf")), ("image-broken", AttachmentError.unreadableImage("d.png")),
            ("image-pixels", AttachmentError.tooManyPixels("e.png")), ("file-count", AttachmentError.tooMany),
            ("file-none", AttachmentError.filesNotSupported("f.pdf")), ("pdf", PDFInputError.unreadable),
            ("pdf-locked", PDFInputError.locked), ("pdf-pages", PDFInputError.tooManyPages), ("pdf-large", PDFInputError.tooLarge),
            ("copy-link", WorkspaceError.unsafeFile("g")), ("copy-limit", WorkspaceError.exceedsLimit("h")),
            ("copy-missing", WorkspaceError.missing("i")), ("copy-conflict", WorkspaceError.conflict(["j", "k"])),
            ("copy-recovery", WorkspaceError.recoveryRequired("l")), ("copy-undo", WorkspaceError.interruptedUndoRequiresReview),
            ("copy-phase", WorkspaceError.invalidPhase), ("secret", PrivacyError.sensitivePrompt),
            ("secret-path", PrivacyError.blockedPath(".env")), ("secret-program", PrivacyError.unsafeExecutable("m")),
            ("draw-quota", ImageGenerationError.quota), ("draw-reason", ImageGenerationError.failed("policy")),
            ("draw", ImageGenerationError.failed(nil)), ("draw-empty", ImageGenerationError.empty),
            ("draw-large", ImageGenerationError.tooLarge), ("draw-broken", ImageGenerationError.malformed),
            ("draw-type", ImageGenerationError.unsupportedType), ("draw-outside", ImageGenerationError.outsideStore),
            ("plan", FlowPlanError.unreadable), ("plan-empty", FlowPlanError.empty), ("plan-member", FlowPlanError.unknownMember("n")),
            ("plan-round", FlowPlanError.unknownRound("o")), ("plan-large", FlowPlanError.tooLarge)
        ]
        try compare("errors", Dictionary(uniqueKeysWithValues: errors.map { ($0.0, $0.1.localizedDescription) }))
        #if os(macOS)
        try compare("missing-mac", Dictionary(uniqueKeysWithValues: ["claude", "dsh", "codex"].map {
            ($0, NativeCLIError.executableMissing($0).localizedDescription)
        }))
        #endif
    }

    func testProgramFailuresKeepTheirWording() throws {
        func failure(_ agent: Executor, _ line: String) -> String {
            var parser = CLIEventAccumulator(agent: agent)
            parser.consume(line: line)
            return parser.failure ?? ""
        }
        let idle = CodexAppServerRunner.timeout(now: 900, started: 0, lastHeard: 0, idle: 300)
        let long = CodexAppServerRunner.timeout(now: 3_600, started: 0, lastHeard: 3_599, idle: 300)
        try compare("programs", [
            "claude": failure(.claude, #"{"type":"result","is_error":true}"#),
            "claude-kind": failure(.claude, #"{"type":"result","is_error":true,"subtype":"error_max_turns"}"#),
            "deepseek": failure(.deepseek, #"{"type":"error"}"#),
            "deepseek-turn": failure(.deepseek, #"{"type":"status","phase":"turn_end","reason":{"kind":"aborted"}}"#),
            "antigravity": failure(.antigravity, #"{"event":"result","result":{"status":"ERROR"}}"#),
            "antigravity-unknown": failure(.antigravity, #"{"event":"result","result":{}}"#),
            "codex": failure(.codex, #"{"type":"turn.failed"}"#),
            "codex-idle": idle ?? "", "codex-long": long ?? ""
        ])
    }

    func testExitCodeAndLongLineKeepTheirWording() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wording-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        func message(_ stream: CLIStream) async -> String {
            let runner = CLIProcessRunner(executors: CLIExecutors(codex: CodexAppServerRunner(renderer: UnexpectedPDFRenderer()), stream: stream,
                                                                         zcode: ZCodeCLI(inspector: UnexpectedInspector()),
                                                                         resolve: { _, _ in root.appendingPathComponent("fixture") }))
            let settings = NativeSettings(workspacePath: root.path)
            do {
                return try await runner.runDetailed(id: UUID(), agent: .claude, prompt: "tea", settings: settings, fallbackWorkspace: root,
                                                    access: .readOnly, options: CLIRunOptions(), onUpdate: { _ in }).text
            } catch { return error.localizedDescription }
        }
        let exit = await message(CLIStream { _, _, _, _ in .init(status: 7, errors: Data("  no route\n第二行 ".utf8)) })
        let long = await message(CLIStream { _, _, _, receive in
            try receive(Data(repeating: 0x61, count: 4 * 1_024 * 1_024 + 1))
            return .init(status: 0, errors: Data())
        })
        try compare("runs", ["exit": exit, "long": long])
    }

    func testProjectRecordsKeepTheirWording() throws {
        let long = String(repeating: "長", count: 3_000)
        var round = FlowRound(key: "r", title: "第一輪 %@", goal: "g")
        round.report = " 報告\n\n範圍：x "
        let task = FlowTask(key: "t", roundKey: "r", title: "首頁「A」", member: .codex, goal: "g")
        func plan(_ scope: String, _ items: [String]) -> FlowPlan {
            FlowPlan(objective: "目標\n\n交付：y", scope: scope, deliverables: items, acceptance: items, rounds: [round, round], tasks: [task], version: 3)
        }
        func ruling(_ verdict: FlowVerdict, _ judge: MemberID?, _ note: String?) -> FlowRuling {
            FlowRuling(finding: FlowFinding(id: "f1", severity: "must", location: "a", request: "改 b"), reason: "r", verdict: verdict, judge: judge, note: note)
        }
        var cards = [
            "plan": ProjectFlowEngine.planCard(plan("範圍一", ["甲", "乙"])), "plan-short": ProjectFlowEngine.planCard(plan("", [])),
            "plan-long": ProjectFlowEngine.planCard(plan(long, [long])),
            "start-note": ProjectFlowEngine.startCard(version: 3, level: .deep, round: round, note: "先做 a\n再做 b"),
            "report": ProjectFlowEngine.roundReportCard(round),
            "accepted": ProjectFlowEngine.acceptanceCard(round, accepted: true),
            "rejected": ProjectFlowEngine.acceptanceCard(round, accepted: false, opinion: long),
            "ruling": ProjectFlowEngine.rulingCard(task, rulings: [ruling(.author, .claude, "核實過"), ruling(.review, .claude, nil)], names: [.claude: "小茶"]),
            "ruling-owner": ProjectFlowEngine.rulingCard(task, rulings: [ruling(.review, nil, "照改")]),
            "completed": ProjectFlowEngine.completionCard(long)
        ]
        for level in ReviewLevel.allCases {
            cards["start-\(level.rawValue)"] = ProjectFlowEngine.startCard(version: 1, level: level, round: round, note: "")
        }
        try compare("cards", cards)
    }

    func testNamesTheAppChoosesKeepTheirWording() throws {
        let plan = try ProjectFlowEngine.parsePlan(#"{"rounds":[{"key":"a","goal":"g"}],"tasks":[{"key":"b","round":"a","member":"codex","goal":"g"}]}"#,
                                                   members: [.claude, .codex])
        let codex = QuotaProjection.codex(["rateLimitsByLimitId": [
            "one": ["limitName": "Codex", "primary": ["usedPercent": 1, "windowDurationMins": 300], "secondary": ["usedPercent": 1, "windowDurationMins": 10080]],
            "two": ["primary": ["usedPercent": 1, "windowDurationMins": 90], "secondary": ["usedPercent": 1]]
        ]])
        let claude = QuotaProjection.claude(["rate_limits": ["limits": [
            ["kind": "session", "percent": 1], ["kind": "weekly_all", "percent": 1], ["kind": "weekly_scoped", "percent": 1],
            ["kind": "weekly_scoped", "percent": 1, "scope": ["model": ["display_name": "Opus"]]]
        ]]])
        var names = Dictionary(uniqueKeysWithValues: (codex + claude).map { ("quota-\($0.id)", $0.label) })
        names["topic"] = TopicNaming.defaultTitle
        names["room"] = TeamRoom().title
        names["round"] = try XCTUnwrap(plan.rounds.first).title
        names["task"] = try XCTUnwrap(plan.tasks.first).title
        for kind in RoundtableKind.allCases {
            names["question-\(kind.rawValue)"] = RoundtableFlow.deliberationOpening(
                RoundtableTopic(title: "t", kind: kind, material: "m", members: [.claude, .codex], lead: .claude))
        }
        try compare("names", names)
    }

    /// One room, roundtable, project and older project for every kind of reminder.
    static func remindersFixture() -> SavedState {
        func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))! }
        var state = SavedState()
        state.members = [MemberCard(agent: .claude), MemberCard(agent: .codex), MemberCard(agent: MemberID(rawValue: "B"), executor: .claude, name: "乙"),
                         MemberCard(agent: MemberID(rawValue: "ZCode"), executor: .zcode, name: "GLM 茶")]
        state.members[0].name = "小茶"
        state.members[0].memoryProposals = [MemoryEntry(id: id(1), text: "喜歡 tea"), MemoryEntry(id: id(2), text: "b")]
        var room = TeamRoom(id: id(3), title: "週會 A")
        room.lounge.questions = [LoungeQuestion(id: id(4), from: state.members[0].agent, text: "要選哪個？", entryID: id(5))]
        room.lounge.phase = .awaitingHost
        room.entries = [RoomEntry(id: id(6), speaker: .assistant, agent: .codex, displayName: "Codex", body: "x", delivery: .failed)]
        state.rooms = [room]
        func topic(_ n: Int, _ status: RoundtableStatus) -> RoundtableTopic {
            var topic = RoundtableTopic(id: id(n), title: "選題 \(n)", kind: .review, material: "m", members: [.claude, .codex], lead: .claude)
            topic.status = status
            return topic
        }
        state.roundtableTopics = [topic(10, .prepared), topic(11, .conclusion)]
        func flow(_ n: Int, _ step: FlowStep, _ change: (inout ProjectFlow) -> Void) -> ProjectFlow {
            var flow = ProjectFlow(id: id(n), title: "網站 \(n)", folder: "/tmp", members: [.claude, .codex])
            flow.step = step
            let round = FlowRound(id: id(n + 100), key: "r", title: "第一輪", goal: "g")
            let task = FlowTask(id: id(n + 200), key: "t", roundKey: "r", title: "首頁", member: .codex, goal: "g")
            flow.plan = FlowPlan(objective: "o", scope: "s", deliverables: [], acceptance: [], rounds: [round], tasks: [task])
            flow.plan!.rounds[0].status = .executing
            change(&flow)
            return flow
        }
        state.projectFlows = [
            flow(20, .plan) { _ in },
            flow(21, .acceptance) { $0.plan!.rounds[0].status = .awaitingAcceptance },
            flow(22, .executing) { $0.plan!.rounds[0].status = .pending },
            flow(23, .executing) { $0.plan!.tasks[0].status = .disputed },
            flow(24, .executing) { $0.quotaWaits = [FlowQuotaWait(id: id(400), agent: .codex, stage: "s", message: "m")] },
            flow(25, .executing) { $0.quotaWaits = [FlowQuotaWait(id: id(401), agent: .codex, stage: "s", message: "m")]; $0.quotaWaits[0].ready = true },
            flow(26, .executing) { $0.paused = true; $0.plan!.tasks[0].status = .failed }
        ]
        state.projects = [ProjectRecord(id: id(30), title: "舊案", originalFolder: "/tmp", phase: .reviewing),
                          ProjectRecord(id: id(31), title: "舊案二", originalFolder: "/tmp", phase: .failed)]
        return state
    }

    static let accounts: [Executor: OfficialCLIStatus] = [.claude: .notLoggedIn, .codex: .missingExecutable, .zcode: .unreadableSignIn]

    func testRemindersKeepTheFingerprintTheyWereIgnoredUnder() throws {
        let now = AttentionBuilder.items(state: Self.remindersFixture(), cli: Self.accounts)
        XCTAssertEqual(Set(now.map(\.kind)), [.login, .missing, .question, .decision, .unknown, .acceptance])
        try compare("reminders", Dictionary(uniqueKeysWithValues: now.map { ($0.id, $0.fingerprint) }))
    }

    private func compare(_ group: String, _ actual: [String: String], file: StaticString = #filePath, line: UInt = #line) throws {
        #if RECORD_WORDING
        let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["WORDING_OUT"]!)
        var all = (try? JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: url))) ?? [:]
        all[group] = actual
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(all).write(to: url)
        #else
        let saved = try expected(group)
        XCTAssertEqual(actual.keys.sorted(), saved.keys.sorted(), file: file, line: line)
        for (key, text) in saved { XCTAssertEqual(actual[key], text, key, file: file, line: line) }
        #endif
    }
}
