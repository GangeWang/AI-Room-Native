@testable import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

@MainActor
final class HostWordsTests: SampleTestCase {
    /// Everything the made-up owner typed. Any other Chinese in an English window is ours.
    private static let typed = ["柑橘", "首頁改版", "整理發版清單", "先跑測試", "都過了", "喜歡先看到結論", "喜歡短句", "做事俐落。",
                                "先弄懂，再動手", "茶歇室", "橘色還是墨綠色？", "泡茶", "老搭檔", "寫到一半", "先看數字"]

    private static func studio(_ language: InterfaceLanguage) -> SavedState {
        var state = empty()
        state.settings.language = language
        state.members[0].persona = "做事俐落。"
        state.members[0].motto = "先弄懂，再動手"
        state.members[0].memories = [MemoryEntry(text: "喜歡短句", source: .manual)]
        state.members[0].memoryProposals = [MemoryEntry(text: "喜歡先看到結論", source: .proposed)]
        state.members[0].quirks = ["先看數字"]
        state.members[0].routine = Dictionary(uniqueKeysWithValues: RoutinePeriod.allCases.map { ($0.rawValue, "泡茶") })
        state.members[0].relations = [MemberRelation(agent: .codex, text: "老搭檔")]
        var room = TeamRoom(title: "茶歇室")
        room.lounge.questions = [LoungeQuestion(from: .claude, text: "橘色還是墨綠色？", entryID: id(1))]
        state.rooms = [room]
        var topic = Conversation(agent: .claude, title: "整理發版清單")
        topic.messages = [ChatMessage(role: .user, body: "先跑測試"), ChatMessage(role: .assistant, body: "都過了")]
        topic.draft = "寫到一半"
        var untouched = Conversation(agent: .claude, title: TopicNaming.defaultTitle)
        untouched.archived = true
        topic.messages.append(ChatMessage(role: .assistant, body: "\(ArchiveText.deskRunning.text(in: .zhTW))", delivery: .inProgress))
        topic.messages.append(ChatMessage(role: .assistant, body: "\(ArchiveText.deskFailed.text(in: .zhTW)): timeout", delivery: .failed))
        state.conversations = [topic, untouched]
        state.projects = [ProjectRecord(id: id(4), title: "首頁改版", originalFolder: "C:/export", phase: .reviewing)]
        state.projectFlows = [ProjectFlow(title: "首頁改版", folder: "C:/site", members: [.claude, .codex])]
        return state
    }

    func testAnEnglishWindowHoldsNoChineseButTheOwners() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-english-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try HostBench.store(root).save(Self.studio(.english))
        let client = HostClientDouble(), output = HostOutput { try client.take($0) }
        var host: WorkstationHost!
        let session = HostSession(output: output, version: "test") { _, outlets in
            let windows = [QuotaWindow(id: "five", label: "5 小時", usedPercent: 40, resetsAt: nil),
                           QuotaWindow(id: "week", label: "每週", usedPercent: 10, resetsAt: nil)]
            host = try HostBench.workstation(root, outlets: outlets, quotaReader: MadeUpQuotas { AccountQuota(agent: $0, windows: windows) })
            return host
        }
        func call(_ id: Int, _ name: String, _ with: [String: Any]) throws {
            _ = session.receive(try JSONSerialization.data(withJSONObject: ["id": id, "call": name, "with": with]))
        }
        try call(1, "start", ["protocol": 1, "root": root.path])
        try await wait { host.isLoaded }
        for executor in Set(host.archive.members.map(\.executor)) { host.cliAccounts.check(executor, settings: host.archive.settings) }
        try await wait { host.cliAccounts.statuses.values.allSatisfy { $0 != .checking } }
        try call(20, "quotas.refreshAll", [:])
        try await wait { host.quotas.refreshing.isEmpty }
        try call(21, "settings.backUp", [:])
        let pages = [("shell", ""), ("attention", ""), ("home", ""), ("quotas", ""), ("settings", ""), ("members", ""), ("desk", MemberID.claude.rawValue)]
        for (number, page) in pages.enumerated() { try call(number + 2, "open", ["view": page.0, "key": page.1]) }
        try await wait { pages.allSatisfy { !client.views($0.0).isEmpty } }

        var found: Set<String> = []
        func look(_ value: Any, at place: String) {
            if let text = value as? String {
                let rest = Self.typed.reduce(text) { $0.replacingOccurrences(of: $1, with: "") }
                if rest.range(of: "\\p{Han}", options: .regularExpression) != nil { found.insert("\(place): \(text)") }
            } else if let list = value as? [Any] {
                for item in list { look(item, at: place) }
            } else if let object = value as? [String: Any] {
                for (name, item) in object { look(item, at: place + "." + name) }
            }
        }
        for (view, _) in pages {
            for line in client.views(view) {
                look(line["set"] ?? [:], at: view)
                look(line["lists"] ?? [:], at: view)
            }
        }
        XCTAssertGreaterThan(client.views("desk").count + client.views("home").count, 1)
        XCTAssertEqual(found.sorted(), [])
        client.leave()
    }

    func testEveryReportHasWordsThatDoNotNameAMac() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-words-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = URL(fileURLWithPath: "C:/copy"), failure = LocalBackupError.externalBackupTooLarge(maximumMiB: 64)
        for language in [InterfaceLanguage.zhTW, .english] {
            try HostBench.store(root).save(Self.studio(language))
            let host = try HostBench.workstation(root)
            try await wait { host.isLoaded }
            let words = HostWords(host)
            let reports: [WorkstationReport] = [
                .loadFailed(failure), .saveFailed(failure, language), .desk(.stopNotAccepted),
                .desk(.recovery(DeskRecoveryResult(outcome: .cleanupIncomplete, language: language))),
                .backup(.restored(.portable, previousLanguage: language, paused: true)), .backup(.restored(.backup, previousLanguage: language, paused: false)),
                .backup(.restoreFailed(failure, previousLanguage: language)), .member(.busy(.claude)), .room(.failure(failure)),
                .project(.movingCopiesFailed(failure)), .legacyProject(.approvalRequired), .live(.topicRequired)
            ]
            for report in reports {
                let text = try XCTUnwrap(words.notice(report)?.text, "\(report)")
                XCTAssertNil(text.range(of: "Mac|Trash|垃圾桶|Terminal|終端機|Keychain|\\.app\\b", options: .regularExpression), text)
            }
            for program in [Executor.claude, .codex, .antigravity] {
                for text in [words.connection(program), words.setupNote(program)] + [OfficialCLIStatus.notLoggedIn, .notConfirmed, .missingExecutable].map({ words.signIn($0, program) }) {
                    XCTAssertNil(text.range(of: "Terminal|終端機|\\.app\\b|~/\\.local", options: .regularExpression), text)
                }
            }
            XCTAssertNil(words.notice(.roomProgress(nil)))
            XCTAssertNil(words.notice(.project(nil)))
        }
    }
}
