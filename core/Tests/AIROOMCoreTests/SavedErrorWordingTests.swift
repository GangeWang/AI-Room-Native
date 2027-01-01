import AIROOMGit
import AIROOMProcesses
import AIROOMTransport
import Foundation
import XCTest
@testable import AIROOMCore

/// `saved-errors-834d5dd.json` was written by this file on commit 834d5dd. Archives, command
/// room logs, exports and login windows of the Chinese interface hold these exact words.
final class SavedErrorWordingTests: XCTestCase {
    func testCommandRoomErrorsKeepTheirWording() throws {
        let many = (1...9).map { "茶/\($0)" }
        let errors: [(String, Error)] = [
            ("no-commits", CommandWorktreeError.noCommits("/a 茶")), ("outside", CommandWorktreeError.outsideWorktree("../b")),
            ("nothing", CommandWorktreeError.nothingToCommit("c")), ("dirty", CommandWorktreeError.uncommittedChanges(["d", "e、f"])),
            ("ignored-0", CommandWorktreeError.ignoredFiles([])), ("ignored-1", CommandWorktreeError.ignoredFiles([".env"])),
            ("ignored-8", CommandWorktreeError.ignoredFiles(Array(many.prefix(8)))), ("ignored-9", CommandWorktreeError.ignoredFiles(many)),
            ("link", CommandWorktreeError.worktreeLinkChanged("/g")),
            ("head", CommandWorktreeError.headMoved(expected: "0123456789ab", actual: "abc")),
            ("branch", CommandWorktreeError.branchExists("airoom/h")), ("root", CommandWorktreeError.notRepositoryRoot("/i")),
            ("withheld", CommandWorktreeError.invalidWithheldPath("j\nk")), ("staged", CommandWorktreeError.withheldPathStaged),
            ("temporary", CommandWorktreeError.temporaryCodexWorkspace("/tmp/l")), ("git", CommandWorktreeError.gitFailed("fatal: %@ m")),
            ("not-repository", CommandRoomError.notRepository("/n")), ("commander", CommandRoomError.commanderUnsupported("小茶")),
            ("tools", CommandRoomError.toolsMissing),
            ("deliver-nothing", CommandDeliveryError.nothingToDeliver), ("deliver-early", CommandDeliveryError.notStarted),
            ("deliver-changed", CommandDeliveryError.planChanged), ("deliver-busy", CommandDeliveryError.busy),
            ("git-timeout", GitRunError.timedOut(["push", "origin"])), ("git-timeout-empty", GitRunError.timedOut([])),
            ("socket-path", LineSocketError.pathTooLong("/o")), ("socket", LineSocketError.cannotListen("/p"))
        ]
        try compare("command", errors.map { ($0.0, $0.1.localizedDescription) })
    }

    func testAgentAndStorageErrorsKeepTheirWording() throws {
        let errors: [(String, Error)] = [
            ("list-timeout", AgentSessionError.serverListTimedOut(20)), ("list-failed", AgentSessionError.serverListFailed),
            ("list-invalid", AgentSessionError.serverListInvalid), ("started", AgentSessionError.alreadyStarted),
            ("keychain", StateProtectionError.keychain(-25_300)), ("ciphertext", StateProtectionError.invalidCiphertext),
            ("encryption", StateProtectionError.encryptionUnavailable),
            ("intel", ArchitectureError.intelOnly("/q")), ("architecture", ArchitectureError.unverified("/r"))
        ]
        try compare("agent", errors.map { ($0.0, $0.1.localizedDescription) })
    }

    func testCommandReportsKeepTheirWording() throws {
        var pairs: [(String, String)] = []
        for english in [false, true] {
            let replies = CommandRoomReplies(english: english) { $0.rawValue }, key = english ? "en-" : "zh-"
            for status in [CommandTaskStatus.queued, .running, .waitingQuota, .done, .failed, .cancelled, .interrupted] {
                pairs.append((key + status.rawValue, replies.status(status)))
            }
            for reason in [CommandRiskReason.deletesFile, .largeRemoval, .sensitivePath, .remote, .outsideWorktree, .budgetExhausted] {
                pairs.append((key + reason.rawValue, replies.reason(reason)))
            }
            var task = CommandTask(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!, member: .codex, instruction: "i")
            task.status = .failed
            pairs.append((key + "report-empty", replies.detail(task)))
            task.result = "  a\n結果：b " + String(repeating: "長", count: 3_000)
            task.commits = ["0123456789", "abc"]; task.unclaimedChanges = ["a、b", "c, d"]
            pairs.append((key + "report", replies.detail(task, uncommitted: ["e", "f"])))
            var outcome = CommandDeliveryOutcome(branch: "airoom/g", head: "0123456789", at: Date(timeIntervalSince1970: 0))
            pairs.append((key + "delivery-short", replies.delivery(outcome)))
            outcome.pushed = true; outcome.retired = true; outcome.compareURL = "https://h"; outcome.problems = ["p", "q"]
            pairs.append((key + "delivery", replies.delivery(outcome)))
            outcome.pullRequestURL = "https://i"
            pairs.append((key + "delivery-pr", replies.delivery(outcome)))
            pairs.append((key + "ignored", CommandRoomReplies.ignoredWorktreeNotice((1...9).map { "\($0)" }, english: english)))
        }
        try compare("reports", pairs)
    }

    /// These are private to the engine on 834d5dd, so the `log` group was matched against that
    /// commit's string literals instead. A changed word would hide the lines of older archives.
    func testCommandLogLinesKeepTheirWording() throws {
        try compare("log", CommandLogText.allCases.flatMap { line in
            [false, true].map { english in
                ("\(line)-\(english ? "en" : "zh")", line.text((0..<line.detailCount).map { "<\($0)>" }, english: english))
            }
        })
    }

    private func recycleExamples(_ issue: Int) throws -> [String: String] { try logExamples("recycle-log-\(issue)") }

    private func logExamples(_ name: String) throws -> [String: String] {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        let url = directory.appendingPathComponent("\(name).json")
        return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
    }

    /// A platform change must not redirect the owner of an existing log to
    /// another bin. Exercise both readers even on a host writing only one.
    func testRecycleLogsRetainTheirDestinationAndRetryMeaningInBothLanguages() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/saved-errors-834d5dd.json")
        let baseline = try JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: url))
        var historical = try XCTUnwrap(baseline["log"])
        historical.merge(try recycleExamples(471)) { original, _ in original }
        let current = try recycleExamples(501)
        let changes: [CommandLogText] = [.retired, .retireFailed, .recycledGitData, .recycleLongPath, .recycleBusy,
                                         .recycleDenied, .recycleName, .recycleUnavailable, .recycleUnconfirmed, .restoreWorktree]
        let notRetryNotices: Set<CommandLogText> = [.retired, .retireFailed, .recycledGitData]
        XCTAssertEqual(current.count, changes.count * 2)
        let path = #"E:\to Trash\垃圾桶\資源回收筒\AI Room Trash\茶🍵 %@"#
        for line in changes + [.moveWorktree] {
            for app in [false, true] {
                if app && line == .moveWorktree { continue } // Legacy instruction, not an app-bin move.
                let examples = app ? current : historical
                for english in [false, true] {
                    let key = "\(line)-\(english ? "en" : "zh")"
                    let other = "\(line)-\(english ? "zh" : "en")"
                    let saved = try XCTUnwrap(examples[key]).replacingOccurrences(of: "<0>", with: path)
                    let translated = try XCTUnwrap(examples[other]).replacingOccurrences(of: "<0>", with: path)
                    let match = try XCTUnwrap(CommandLogText.read(saved), key)
                    XCTAssertEqual(match.line, line)
                    XCTAssertEqual(match.english, english)
                    XCTAssertEqual(match.usingAppTrash, app)
                    XCTAssertEqual(match.details, Array(repeating: path, count: line.detailCount))
                    XCTAssertEqual(line.text(match.details, english: english, usingAppTrash: match.usingAppTrash), saved)
                    XCTAssertEqual(line.text(match.details, english: !english, usingAppTrash: match.usingAppTrash), translated)
                    XCTAssertEqual(CommandLogText.isRecycleNotice(saved), !notRetryNotices.contains(line))
                }
            }
        }
    }

    @MainActor func testInterruptedWorkKeepsItsWording() throws {
        func interrupted(_ reason: String) -> (String, String) {
            var room = TeamRoom(title: "a")
            room.entries = [RoomEntry(speaker: .assistant, agent: .codex, displayName: "Codex", body: "…", delivery: .inProgress)]
            var state = SavedState()
            state.projects = [ProjectRecord(title: "b", originalFolder: "/b", phase: .executing)]
            state.rooms = [room]
            TeamRoom.interruptUnfinishedReplies(in: &state.rooms, reason: reason)
            LegacyProjectEngine.recoverInterruptedRuns(in: &state, reason: reason)
            return (state.rooms[0].entries[0].body, state.projects[0].report)
        }
        var restored = SavedState()
        restored.rooms = [TeamRoom(title: "a")]
        restored.rooms[0].entries = [RoomEntry(speaker: .assistant, agent: .codex, displayName: "Codex", body: "…", delivery: .inProgress)]
        _ = StateRecovery.prepareRestored(&restored)
        let relaunch = interrupted("Interrupted by app restart"), other = interrupted("%@ 斷電；a")
        try compare("interrupted", [("restored", restored.rooms[0].entries[0].body), ("room", relaunch.0), ("project", relaunch.1),
                                    ("room-other", other.0), ("project-other", other.1)])
    }

    func testChineseExportKeepsItsWording() throws {
        let at = Date(timeIntervalSince1970: 1_760_000_000)
        var room = TeamRoom(title: "週末 A")
        room.carriedSummary = "上次聊到海邊"
        room.entries = [
            RoomEntry(speaker: .user, displayName: "你", body: "去哪玩？"),
            RoomEntry(speaker: .assistant, agent: .claude, displayName: "克勞蒂亞", body: "👍", isReaction: true),
            RoomEntry(speaker: .assistant, agent: .codex, displayName: "GPT娘", body: "結論：去海邊", isMinutes: true),
            RoomEntry(speaker: .assistant, agent: .codex, displayName: "GPT娘", body: "半句", delivery: .interrupted),
            RoomEntry(speaker: .system, displayName: "AIROOM", body: "你已停止討論。")
        ]
        for index in room.entries.indices { room.entries[index].createdAt = at }
        // The clock follows the computer's own format.
        let clock = at.formatted(date: .omitted, time: .shortened)
        let exported = LoungeEngine.markdown(room: room, exportedAt: at).replacingOccurrences(of: clock, with: "<time>")
        try compare("export", [("room", exported)])
    }

    #if os(macOS)
    func testChineseLoginWindowKeepsItsWording() throws {
        try compare("login", Executor.allCases.filter { $0 != .unavailable }.map {
            ($0.rawValue, LoginScript.contents(agent: $0, executable: URL(fileURLWithPath: "/bin/it's")))
        })
    }
    #endif

    private func compare(_ group: String, _ pairs: [(String, String)], file: StaticString = #filePath, line: UInt = #line) throws {
        let actual = Dictionary(uniqueKeysWithValues: pairs)
        #if RECORD_WORDING
        let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["WORDING_OUT"]!)
        var all = (try? JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: url))) ?? [:]
        all[group] = actual
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(all).write(to: url)
        #else
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/saved-errors-834d5dd.json")
        let baseline = try JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: url))
        var saved = try XCTUnwrap(baseline[group])
        // Keep the original baseline untouched. New saved lines must also
        // compare exactly, and cannot replace any historical key.
        if group == "log" {
            let notices = try recycleExamples(471)
            XCTAssertTrue(Set(saved.keys).isDisjoint(with: notices.keys))
            saved.merge(notices) { original, _ in original }
            saved.merge(try logExamples("unclear-log-514")) { original, _ in original }
        }
        #if os(Windows)
        // The original fixtures remain immutable and are replayed above.
        // New Windows reports change only the standalone retirement line.
        if group == "log" {
            let app = try recycleExamples(501)
            XCTAssertTrue(Set(app.keys).isSubset(of: saved.keys))
            saved.merge(app) { _, current in current }
        } else if group == "reports" {
            let app = try recycleExamples(501)
            for language in ["en", "zh"] {
                let key = "retired-" + language
                let original = try XCTUnwrap(baseline["log"]?[key])
                let replacement = try XCTUnwrap(app[key])
                for suffix in ["-delivery", "-delivery-pr"] {
                    let name = language + suffix
                    let lines = try XCTUnwrap(saved[name]).components(separatedBy: "\n")
                    XCTAssertEqual(lines.filter { $0 == original }.count, 1)
                    saved[name] = lines.map { $0 == original ? replacement : $0 }.joined(separator: "\n")
                }
            }
        }
        #endif
        XCTAssertEqual(actual.keys.sorted(), saved.keys.sorted(), file: file, line: line)
        for (key, text) in saved { XCTAssertEqual(actual[key], text, key, file: file, line: line) }
        #endif
    }
}
